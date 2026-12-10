import Darwin
import Foundation
import Synchronization

/// Запись хранилища: файл (с дырами; размер — clen) и скачанные куски. Клиенты открывают её с приоритетом, точкой
/// интереса и пределом; качает одна петля — следующую дыру для самого важного клиента (решения 6–9 плана 19).
/// Байты пишутся по мере прихода: оборванный запрос (перефокус, отмена, сбой) ничего не теряет.
public final class ByteEntry: Sendable {
    /// Лестница кусков: первый маленький (быстрый первый звук), подряд — крупнее; после перефокуса плеера — снова
    /// с 64 КБ (гейт S19), у сохранения и наперёд — со 192 КБ.
    public static let ladder: [Int64] = [64 * 1_024, 192 * 1_024, 1_024 * 1_024, 4 * 1_024 * 1_024]
    /// Паузы перед повторами временных сбоев (три повтора).
    static let backoff: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2)]
    /// Ссылка считается истёкшей за минуту до expire.
    static let expiryMargin: TimeInterval = 60

    public let key: ByteKey
    public let fileURL: URL
    let sidecarURL: URL
    private let transport: ByteTransport
    private let pause: @Sendable (Duration) async throws -> Void
    private let now: @Sendable () -> Date
    private let idle: @Sendable () -> Void
    private let state: Mutex<State>

    struct Client {
        var priority: BytePriority
        var focus: Int64
        var limit: Int64?
        let order: Int
    }

    struct Waiter {
        let range: Range<Int64>
        let continuation: CheckedContinuation<Void, Error>
        let progress: (@Sendable (Int64, Int64) -> Void)?
    }

    struct State {
        var length: Int64?
        var ranges = ByteRanges()
        var durationSeconds: Double?
        var lastUsed: Date
        var link: ByteLink?
        var refresh: ByteRefresh?
        var clients: [UUID: Client] = [:]
        var order = 0
        var waiters: [UUID: Waiter] = [:]
        var loop: Task<Void, Never>?
        var request: Task<Void, Error>?
        var requestRange: Range<Int64>?
        var failure: ByteFetchError?
        var fd: Int32 = -1
        /// Идёт переливка файла фоновой сессии: LRU запись не трогает (файл и fd нужны).
        var ingesting = 0
    }

    init(key: ByteKey, directory: URL, transport: @escaping ByteTransport,
         pause: @escaping @Sendable (Duration) async throws -> Void, now: @escaping @Sendable () -> Date,
         idle: @escaping @Sendable () -> Void) {
        self.key = key
        fileURL = directory.appending(path: "\(key.baseName).webm")
        sidecarURL = Self.sidecarURL(key, in: directory)
        self.transport = transport
        self.pause = pause
        self.now = now
        self.idle = idle
        var s = State(lastUsed: now())
        if FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)),
           let data = try? Data(contentsOf: sidecarURL),
           let car = try? JSONDecoder().decode(ByteSidecar.self, from: data), car.key == key {
            s.length = car.length
            s.ranges = car.ranges
            s.durationSeconds = car.durationSeconds
            s.lastUsed = car.lastUsed
        }
        state = Mutex(s)
    }

    deinit {
        let fd = state.withLock { $0.fd }
        if fd >= 0 { Darwin.close(fd) }
    }

    static func sidecarURL(_ key: ByteKey, in directory: URL) -> URL {
        directory.appending(path: "\(key.baseName).json")
    }

    // MARK: - Что есть

    public var length: Int64? { state.withLock { $0.length } }
    public var durationSeconds: Double? { state.withLock { $0.durationSeconds } }
    public var ranges: ByteRanges { state.withLock { $0.ranges } }
    public var failure: ByteFetchError? { state.withLock { $0.failure } }
    /// Когда запись последний раз открывали (LRU хранилища и предзагрузки).
    public var lastUsed: Date { state.withLock { $0.lastUsed } }
    public var isComplete: Bool { state.withLock { s in s.length.map { s.ranges.isComplete(length: $0) } ?? false } }
    /// Ни клиентов, ни петли (тесты, LRU).
    public var isIdle: Bool { state.withLock { $0.clients.isEmpty && $0.loop == nil } }
    public func contiguous(from offset: Int64) -> Int64 { state.withLock { $0.ranges.contiguous(from: offset) } }
    public func contains(_ range: Range<Int64>) -> Bool { state.withLock { $0.ranges.contains(range) } }

    /// Ссылка записи, если она ещё жива: сохранение берёт её без resolve.
    func liveSource(at date: Date) -> ByteSource? {
        state.withLock { s in
            guard let link = s.link, !Self.isExpired(link, at: date) else { return nil }
            return ByteSource(key: key, link: link, durationSeconds: s.durationSeconds)
        }
    }

    /// Байты [offset, offset + count) — только скачанные подряд: дальше дыры не читает (вернёт меньше).
    public func read(at offset: Int64, count: Int) -> [UInt8] {
        let (n, fd) = state.withLock { s -> (Int, Int32) in
            let n = Int(min(Int64(count), s.ranges.contiguous(from: offset)))
            return (n, n > 0 ? Self.openFile(&s, fileURL) : -1)
        }
        guard n > 0, fd >= 0 else { return [] }
        return [UInt8](unsafeUninitializedCapacity: n) { buffer, initialized in
            initialized = max(0, pread(fd, buffer.baseAddress, n, off_t(offset)))
        }
    }

    /// Байты, которые уже есть (тесты, перенос): записать как скачанные. length — полный размер файла.
    public func ingest(_ data: Data, at offset: Int64, length: Int64) throws {
        state.withLock { s in if s.length == nil { s.length = length } }
        try write(data, at: offset)
        persist()
    }

    // MARK: - Фон (план 05b)

    /// Принять ссылку без клиента (фоновая сессия ставит куски сама): длина, срок и длительность — записи, JSON
    /// рядом с файлом. Другой clen — прежние байты не годятся (как у `open`).
    public func prepare(_ source: ByteSource) {
        state.withLock { Self.adopt(source, &$0) }
        persist()
    }

    /// Чего не хватает до целой записи — кусками не больше `max`; `busy` (уже в пути у фоновой сессии) не в счёт.
    /// Длины нет (ссылки не было) — пусто.
    public func missingPieces(max: Int64 = ByteEntry.ladder[ByteEntry.ladder.count - 1],
                              excluding busy: [Range<Int64>] = []) -> [Range<Int64>] {
        let (length, ranges) = state.withLock { ($0.length, $0.ranges) }
        guard let length, max > 0 else { return [] }
        var taken = ranges
        for r in busy { taken.insert(r) }
        var pieces: [Range<Int64>] = []
        var from: Int64 = 0
        while let gap = taken.gap(from: from, end: length) {
            var lower = gap.lowerBound
            while lower < gap.upperBound {
                let upper = min(gap.upperBound, lower + max)
                pieces.append(lower..<upper)
                lower = upper
            }
            from = gap.upperBound
        }
        return pieces
    }

    /// Файл куска от фоновой сессии — в запись: тот же `write`, что у петли (куски, ждущие `.save` идут дальше),
    /// и JSON. Файл ровно на `range`, clen записи тот же — иначе `badRange`, ничего не пишется.
    public func ingest(file: URL, range: Range<Int64>, length: Int64) throws {
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.size]
                    as? NSNumber)?.int64Value
        guard size == range.upperBound - range.lowerBound, range.upperBound <= length, !range.isEmpty else {
            throw ByteFetchError.badRange
        }
        let known = state.withLock { s -> Int64? in
            if s.length == nil { s.length = length }
            s.ingesting += 1
            return s.length
        }
        defer { state.withLock { $0.ingesting -= 1 } }
        guard known == length else { throw ByteFetchError.badRange }
        guard let handle = try? FileHandle(forReadingFrom: file) else { throw ByteFetchError.disk }
        defer { try? handle.close() }
        var offset = range.lowerBound
        while offset < range.upperBound {
            let want = Int(min(Self.ingestPiece, range.upperBound - offset))
            guard let piece = try? handle.read(upToCount: want), !piece.isEmpty else { throw ByteFetchError.disk }
            try write(piece, at: offset)
            offset += Int64(piece.count)
        }
        state.withLock { $0.lastUsed = now() }
        persist()
    }

    /// Переливка файла фона — по 1 МБ: память не растёт с размером куска.
    static let ingestPiece: Int64 = 1_024 * 1_024

    // MARK: - Клиенты

    /// Открыть клиента. source — ссылка (nil — запись уже целиком или ссылку даст refresh); focus — откуда нужны
    /// байты; limit — дальше для этого клиента не качать (первый кусок поиска). Закрыть — `ByteHandle.close()`.
    public func open(_ source: ByteSource?, priority: BytePriority, focus: Int64 = 0, limit: Int64? = nil,
                     refresh: ByteRefresh? = nil) -> ByteHandle {
        let id = UUID()
        state.withLock { s in
            if let source { Self.adopt(source, &s) }
            if let refresh { s.refresh = refresh }
            s.clients[id] = Client(priority: priority, focus: focus, limit: limit, order: s.order)
            s.order += 1
            s.failure = nil
            s.lastUsed = now()
            cancelIfOffTarget(&s)
            startLoop(&s)
        }
        persist()                                   // lastUsed — для LRU и у целиком скачанных
        return ByteHandle(entry: self, id: id)
    }

    /// Байты с offset нужны клиенту сейчас (перемотка): запрос не туда — оборвать, петля пойдёт с offset.
    func focus(_ id: UUID, at offset: Int64) {
        state.withLock { s in
            guard s.clients[id] != nil else { return }
            s.clients[id]?.focus = offset
            s.failure = nil
            s.lastUsed = now()
            cancelIfOffTarget(&s)
            startLoop(&s)
        }
    }

    /// Клиент ушёл. Последний — запрос обрывается (скачанное остаётся), петля кончается.
    func release(_ id: UUID) {
        state.withLock { s in
            guard s.clients.removeValue(forKey: id) != nil else { return }
            if s.clients.isEmpty { s.request?.cancel() }
        }
    }

    /// Дождаться байт range (или ошибки записи). progress — (скачано, длина): сразу и на каждой порции.
    public func wait(for range: Range<Int64>, progress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let (immediate, count, length) = state.withLock { s -> (Result<Void, Error>?, Int64, Int64) in
                    let count = s.ranges.count
                    let length = s.length ?? 0
                    if s.ranges.contains(range) { return (.success(()), count, length) }
                    if let failure = s.failure { return (.failure(failure), count, length) }
                    if Task.isCancelled { return (.failure(CancellationError()), count, length) }
                    s.waiters[id] = Waiter(range: range, continuation: continuation, progress: progress)
                    return (nil, count, length)
                }
                progress?(count, length)
                if let immediate { continuation.resume(with: immediate) }
            }
        } onCancel: {
            let waiter = state.withLock { $0.waiters.removeValue(forKey: id) }
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Вся запись (сохранение, радио). Длины нет — ссылки не было: noLink.
    public func waitComplete(progress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws {
        guard let length else { throw ByteFetchError.noLink }
        try await wait(for: 0..<length, progress: progress)
    }

    /// Вытеснение (LRU): только без клиентов и петли. Файл и JSON — с диска.
    func evictIfIdle() -> Bool {
        let ok = state.withLock { s -> Bool in
            guard s.clients.isEmpty, s.loop == nil, s.ingesting == 0 else { return false }
            if s.fd >= 0 {
                Darwin.close(s.fd)
                s.fd = -1
            }
            s.ranges = ByteRanges()
            s.length = nil
            return true
        }
        if ok {
            try? FileManager.default.removeItem(at: fileURL)
            try? FileManager.default.removeItem(at: sidecarURL)
        }
        return ok
    }

    // MARK: - Петля

    private struct Job {
        let range: Range<Int64>
        let race: Bool
    }

    private func startLoop(_ s: inout State) {
        guard s.loop == nil, !s.clients.isEmpty, s.failure == nil else { return }
        s.loop = Task { [self] in await run() }
    }

    /// Клиенты: важнее и раньше открытые — первыми.
    private static func ordered(_ s: State) -> [Client] {
        s.clients.values.sorted { ($0.priority, $1.order) > ($1.priority, $0.order) }
    }

    /// Текущий запрос не покрывает следующую дыру самого важного клиента — оборвать (полученное останется).
    private func cancelIfOffTarget(_ s: inout State) {
        guard let current = s.requestRange, let length = s.length, let top = Self.ordered(s).first else { return }
        let end = min(top.limit ?? length, length)
        guard let gap = s.ranges.gap(from: min(top.focus, end), end: end) else { return }
        if !current.contains(gap.lowerBound) { s.request?.cancel() }
    }

    private func run() async {
        var step = 0
        var lastEnd: Int64 = -1
        var attempts = 0
        var refreshed = false
        while let job = next(after: lastEnd, step: &step) {
            do {
                let link = try await validLink()
                try await perform(job, link: link)
                lastEnd = job.range.upperBound
                attempts = 0
            } catch {
                lastEnd = -1
                if Self.isCancellation(error) { continue }      // перефокус или клиенты ушли: план заново
                if case ByteFetchError.http(let code) = error, code == 403 || code == 410, !refreshed,
                   let refresh = state.withLock({ $0.refresh }) {
                    refreshed = true
                    if let fresh = try? await refresh() {
                        state.withLock { Self.adopt(ByteSource(key: key, link: fresh, durationSeconds: nil), &$0) }
                        continue
                    }
                }
                attempts += 1
                if attempts <= Self.backoff.count, Self.isTransient(error) {
                    try? await pause(Self.backoff[attempts - 1])
                    continue
                }
                fail(Self.fetchError(error))
                break
            }
        }
        persist()
        idle()
    }

    /// Следующий кусок: дыра после точки самого важного клиента (нет — с начала, до его предела). Нечего — петля
    /// кончилась: loop = nil под тем же замком, новый open запустит новую.
    private func next(after lastEnd: Int64, step: inout Int) -> Job? {
        state.withLock { s in
            guard let length = s.length, s.failure == nil else {
                s.loop = nil
                return nil
            }
            for client in Self.ordered(s) {
                let end = min(client.limit ?? length, length)
                guard let gap = s.ranges.gap(from: min(client.focus, end), end: end) ?? s.ranges.gap(from: 0, end: end)
                else { continue }
                // Гейт S19 (перемотка 0,61 с > 0,5 с): для плеера новый заход (старт, перемотка) — снова 64 КБ и гонка
                // с зеркалом, как у первого куска; сохранению и наперёд — со 192 КБ, без гонки.
                let jump = gap.lowerBound != lastEnd
                let first = s.ranges.count == 0 && gap.lowerBound == 0
                if !jump {
                    step = min(step + 1, Self.ladder.count - 1)
                } else {
                    step = first || client.priority == .playback ? 0 : 1
                }
                let race = jump && (first || client.priority == .playback) && !(s.link?.mirrors.isEmpty ?? true)
                return Job(range: gap.lowerBound..<min(gap.upperBound, gap.lowerBound + Self.ladder[step]), race: race)
            }
            s.loop = nil
            return nil
        }
    }

    /// Запрос — отдельной задачей: перефокус и уход клиентов обрывают её, не трогая петлю.
    private func perform(_ job: Job, link: ByteLink) async throws {
        let task = Task { try await self.fetch(job.range, link: link, race: job.race) }
        state.withLock {
            $0.request = task
            $0.requestRange = job.range
        }
        defer {
            state.withLock {
                $0.request = nil
                $0.requestRange = nil
            }
            persist()
        }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func fetch(_ range: Range<Int64>, link: ByteLink, race: Bool) async throws {
        let urls = race ? [link.url] + link.mirrors.prefix(1) : [link.url]
        let body = try await firstBody(urls, range: range, length: link.contentLength)
        var offset = range.lowerBound
        for try await piece in body {
            try Task.checkCancellation()
            let n = Int(min(Int64(piece.count), range.upperBound - offset))
            guard n > 0 else { break }
            try write(piece.prefix(n), at: offset)
            offset += Int64(n)
        }
        try Task.checkCancellation()                     // тело кончилось из-за отмены — это не сбой сети
        guard offset == range.upperBound else { throw ByteFetchError.network(-1) }   // обрыв тела — повтор с места
    }

    /// Гонка хостов первого куска: тело того, кто первым ответил 206; остальные отменяются (решение 7).
    private func firstBody(_ urls: [URL], range: Range<Int64>, length: Int64) async throws
        -> AsyncThrowingStream<Data, Error> {
        guard urls.count > 1 else { return try await body(urls[0], range: range, length: length) }
        return try await withThrowingTaskGroup(of: AsyncThrowingStream<Data, Error>.self) { group in
            for url in urls { group.addTask { try await self.body(url, range: range, length: length) } }
            var last: Error = ByteFetchError.noLink
            while let result = await group.nextResult() {
                switch result {
                case .success(let stream):
                    group.cancelAll()
                    return stream
                case .failure(let error):
                    last = error
                }
            }
            throw last
        }
    }

    /// Range-запрос без cookie; ответ обязан быть 206 с нашим началом и clen (решение 8).
    private func body(_ url: URL, range: Range<Int64>, length: Int64) async throws -> AsyncThrowingStream<Data, Error> {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpShouldHandleCookies = false
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        let (stream, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else { throw ByteFetchError.badRange }
        guard http.statusCode == 206 else { throw ByteFetchError.http(http.statusCode) }
        if let header = http.value(forHTTPHeaderField: "Content-Range"),
           !Self.contentRange(header, matches: range, length: length) {
            throw ByteFetchError.badRange
        }
        return stream
    }

    /// «bytes a-b/total»: a — начало запроса, total — clen (или «*»).
    static func contentRange(_ header: String, matches range: Range<Int64>, length: Int64) -> Bool {
        let parts = header.replacingOccurrences(of: "bytes ", with: "").split(separator: "/")
        guard parts.count == 2, let start = parts[0].split(separator: "-").first.flatMap({ Int64($0) }) else {
            return false
        }
        return start == range.lowerBound && (parts[1] == "*" || Int64(parts[1]) == length)
    }

    /// Порция пришла: на диск (pwrite вне замка), в куски; ждущие, чьи байты есть, — вперёд.
    private func write(_ data: Data, at offset: Int64) throws {
        let fd = state.withLock { s in Self.openFile(&s, fileURL) }
        guard fd >= 0 else { throw ByteFetchError.disk }
        let written = data.withUnsafeBytes { pwrite(fd, $0.baseAddress, data.count, off_t(offset)) }
        guard written == data.count else { throw ByteFetchError.disk }
        received(offset..<offset + Int64(data.count))
    }

    private func received(_ range: Range<Int64>) {
        let (ready, watchers, count, length) = state.withLock {
            s -> ([Waiter], [@Sendable (Int64, Int64) -> Void], Int64, Int64) in
            s.ranges.insert(range)
            var ready: [Waiter] = []
            for (id, waiter) in s.waiters where s.ranges.contains(waiter.range) {
                ready.append(waiter)
                s.waiters[id] = nil
            }
            return (ready, s.waiters.values.compactMap(\.progress), s.ranges.count, s.length ?? 0)
        }
        for waiter in ready {
            waiter.progress?(count, length)
            waiter.continuation.resume()
        }
        for progress in watchers { progress(count, length) }
    }

    private func fail(_ error: ByteFetchError) {
        let waiters = state.withLock { s -> [Waiter] in
            s.failure = error
            s.loop = nil
            defer { s.waiters = [:] }
            return Array(s.waiters.values)
        }
        for waiter in waiters { waiter.continuation.resume(throwing: error) }
    }

    private func validLink() async throws -> ByteLink {
        let (link, refresh) = state.withLock { ($0.link, $0.refresh) }
        if let link, !Self.isExpired(link, at: now()) { return link }
        guard let refresh else {
            if let link { return link }            // срок вышел, обновить нечем: пробуем как есть, 403 скажет
            throw ByteFetchError.noLink
        }
        let fresh = try await refresh()
        state.withLock { Self.adopt(ByteSource(key: key, link: fresh, durationSeconds: nil), &$0) }
        return fresh
    }

    /// JSON рядом с файлом: после каждого запроса и в конце петли (атомарно).
    func persist() {
        let car = state.withLock { s -> ByteSidecar? in
            guard let length = s.length else { return nil }
            return ByteSidecar(key: key, length: length, ranges: s.ranges, durationSeconds: s.durationSeconds,
                               lastUsed: s.lastUsed)
        }
        guard let car, let data = try? JSONEncoder().encode(car) else { return }
        try? data.write(to: sidecarURL, options: .atomic)
    }

    private static func adopt(_ source: ByteSource, _ s: inout State) {
        if let length = s.length, length != source.link.contentLength {
            // Тот же ключ, другой файл (YouTube перекодировал): прежние байты не годятся.
            s.ranges = ByteRanges()
            if s.fd >= 0 { ftruncate(s.fd, 0) }
        }
        s.length = source.link.contentLength
        s.link = source.link
        if let duration = source.durationSeconds { s.durationSeconds = duration }
    }

    private static func openFile(_ s: inout State, _ url: URL) -> Int32 {
        if s.fd < 0 { s.fd = Darwin.open(url.path(percentEncoded: false), O_RDWR | O_CREAT, 0o644) }
        return s.fd
    }

    static func isExpired(_ link: ByteLink, at date: Date) -> Bool {
        link.expires.map { date.timeIntervalSince($0) > -expiryMargin } ?? false
    }

    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    static func isTransient(_ error: Error) -> Bool {
        if case ByteFetchError.http(let code) = error { return code == 429 || code >= 500 }
        if case ByteFetchError.network = error { return true }
        guard let code = (error as? URLError)?.code else { return false }
        let transient: [URLError.Code] = [.timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
                                          .dnsLookupFailed, .notConnectedToInternet, .dataNotAllowed,
                                          .secureConnectionFailed]
        return transient.contains(code)
    }

    static func fetchError(_ error: Error) -> ByteFetchError {
        if let e = error as? ByteFetchError { return e }
        if let e = error as? URLError { return .network(e.code.rawValue) }
        return .network(-1)
    }
}

/// Клиент записи: держит её байты нужными. Закрыть, когда не нужен (deinit закроет сам).
public final class ByteHandle: Sendable {
    public let entry: ByteEntry
    let id: UUID

    init(entry: ByteEntry, id: UUID) {
        self.entry = entry
        self.id = id
    }

    public func focus(at offset: Int64) { entry.focus(id, at: offset) }
    public func close() { entry.release(id) }

    deinit { entry.release(id) }
}
