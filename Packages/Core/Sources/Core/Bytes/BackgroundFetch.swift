import Foundation
import Synchronization

/// Кусок фоновой загрузки (план 05b): всё, чтобы принять его файл и после перезапуска приложения. Лежит JSON-ом
/// в `taskDescription` задачи — система хранит его вместе с задачей.
public struct BackgroundTicket: Codable, Sendable, Equatable {
    public var key: ByteKey
    public var lower: Int64
    public var upper: Int64
    /// clen файла: другой — кусок не от этой записи.
    public var length: Int64
    public var url: URL
    public var expires: Date?
    public var durationSeconds: Double?
    /// «youtube:<id>» — строка очереди, чью запись докачивает кусок.
    public var candidateID: String
    /// Сколько раз ссылку обновляли после 403/410 (один раз на кусок).
    public var refreshes = 0
    /// Сколько раз кусок повторяли после временного сбоя.
    public var retries = 0

    public var range: Range<Int64> { lower..<upper }

    public init(key: ByteKey, range: Range<Int64>, link: ByteLink, durationSeconds: Double?, candidateID: String) {
        self.key = key
        lower = range.lowerBound
        upper = range.upperBound
        length = link.contentLength
        url = link.url
        expires = link.expires
        self.durationSeconds = durationSeconds
        self.candidateID = candidateID
    }

    public var encoded: String {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    public static func decode(_ text: String?) -> BackgroundTicket? {
        guard let data = text?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(BackgroundTicket.self, from: data)
    }

    /// Range-запрос куска: без cookie, без кэша; User-Agent — системный (googlevideo, решение плана 19).
    var request: URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpShouldHandleCookies = false
        request.setValue("bytes=\(lower)-\(upper - 1)", forHTTPHeaderField: "Range")
        return request
    }
}

/// Почему кусок не докачался в фоне. Задача очереди при этом остаётся в базе: на переднем плане её возьмёт
/// обычный путь с новым resolve.
public enum BackgroundFailure: Error, Equatable, Sendable {
    /// 403/410, а свежую ссылку получить не вышло (или и она истекла).
    case linkExpired
    /// Сеть и временные ответы (429, 5xx) — повторы кончились.
    case network
    /// Другой ответ сервера.
    case http(Int)
    /// Не 206, чужой Content-Range, не тот размер.
    case badResponse
    /// Не записалось в хранилище.
    case disk
}

/// Что делать с кончившимся куском.
public enum BackgroundVerdict: Equatable, Sendable {
    /// Байты в записи; complete — запись целиком.
    case ingested(candidateID: String, key: ByteKey, complete: Bool)
    /// Ссылка истекла: обновить и поставить заново.
    case refresh(BackgroundTicket)
    /// Временный сбой: поставить заново.
    case retry(BackgroundTicket)
    case failed(candidateID: String, BackgroundFailure)
    /// Отменён или без описания — ничего.
    case ignored
}

/// Сессия, которая качает куски: ставит задачу и перечисляет идущие (их `taskDescription`).
public protocol BackgroundTransport: Sendable {
    func start(_ request: URLRequest, description: String)
    func running() async -> [String]
    /// Отменить задачи с этими описаниями («Остановить»).
    func cancel(_ descriptions: Set<String>)
}

/// Что видно на экране: чьи куски у системы и что не докачалось.
public struct BackgroundSnapshot: Equatable, Sendable {
    /// candidateID, у которых есть куски в пути.
    public var inFlight: Set<String> = []
    public var failures: [String: BackgroundFailure] = [:]

    public init(inFlight: Set<String> = [], failures: [String: BackgroundFailure] = [:]) {
        self.inFlight = inFlight
        self.failures = failures
    }
}

/// Фоновая докачка записей хранилища (план 05b). Байты качает системная фоновая сессия кусками ≤ 4 МБ, готовый
/// файл переливается в ту же запись `ByteStore` — хранилище остаётся единственным источником байтов. Ссылка
/// истекла (403/410) — один `refresh` на кусок; временный сбой — до двух повторов.
public final class BackgroundFetcher: Sendable {
    /// Фоновая сессия байтов (у BGProcessingTask загрузок своё имя — «plastinka.downloads»).
    public static let identifier = "plastinka.downloads.bytes"
    /// Владелец закрепления в хранилище: отданное в фон LRU не трогает до итога сохранения.
    public static let pinOwner = "background-downloads"
    static let maxRetries = 2
    static let maxRefreshes = 1

    public typealias Refresh = @Sendable (_ candidateID: String, _ key: ByteKey) async throws -> ByteSource

    let store: ByteStore
    let transport: any BackgroundTransport
    let refresh: Refresh
    let now: @Sendable () -> Date
    private let state = Mutex(State())

    private struct State {
        /// Описание задачи → кусок.
        var inFlight: [String: BackgroundTicket] = [:]
        /// Описания кончившихся задач: `restore` не вернёт их «в путь», даже если опоздал к их итогу.
        var finished: Set<String> = []
        /// Запись докачана, сохранение ещё не кончилось: candidateID → videoID (закреплено).
        var awaiting: [String: String] = [:]
        var failures: [String: BackgroundFailure] = [:]
        /// «Остановить»: повторы и обновления ссылки этих строк (all — всех) не ставят кусков до новой отдачи.
        var halted: Set<String> = []
        var haltedAll = false
        /// Вердикты, которые ещё доводятся (обновление ссылки, повтор): completion handler событий ждёт их.
        var following = 0
        /// Одно обновление ссылки на строку за раз: куски с 403 ждут общее.
        var refreshing: [String: Task<ByteSource?, Never>] = [:]
        var onChange: (@Sendable () -> Void)?
        var onComplete: (@Sendable (String) -> Void)?
    }

    public init(store: ByteStore, transport: any BackgroundTransport, refresh: @escaping Refresh,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.transport = transport
        self.refresh = refresh
        self.now = now
    }

    /// Экран: что-то поменялось (кусок ушёл, пришёл, сбой).
    public func onChange(_ handler: @escaping @Sendable () -> Void) { state.withLock { $0.onChange = handler } }
    /// Запись candidateID докачана целиком: пора упаковывать.
    public func onComplete(_ handler: @escaping @Sendable (String) -> Void) { state.withLock { $0.onComplete = handler } }

    public var snapshot: BackgroundSnapshot {
        state.withLock { BackgroundSnapshot(inFlight: Set($0.inFlight.values.map(\.candidateID)), failures: $0.failures) }
    }

    /// Запуск приложения: куски, которые система качает с прошлого раза, — снова «в пути» (по их описаниям).
    public func restore() async {
        let running = await transport.running()
        state.withLock { s in
            for text in running where !s.finished.contains(text) {
                guard let ticket = BackgroundTicket.decode(text) else { continue }
                s.inFlight[text] = ticket
            }
        }
        pinNow()
        changed()
    }

    /// Ссылка строки — в её запись без кусков (на переднем плане, заранее): отдача в фоне потом мгновенна, а
    /// сохранение берёт ту же ссылку без resolve (`ByteStore.live`).
    public func remember(_ source: ByteSource) {
        store.entry(source.key).prepare(source)
    }

    /// Отдать запись в фон: недостающие куски (кроме тех, что уже в пути) — задачами сессии. Ссылка при постановке
    /// истекает — сначала свежая. Возвращает, сколько кусков поставлено; запись уже целиком — 0 и `onComplete`.
    @discardableResult
    public func enqueue(_ source: ByteSource, candidateID: String) async -> Int {
        state.withLock { s in
            s.halted.remove(candidateID)
            s.haltedAll = false
        }
        var source = source
        if ByteEntry.isExpired(source.link, at: now()) {
            guard let fresh = await freshSource(candidateID, source.key) else {
                fail(candidateID, .linkExpired)
                return 0
            }
            source = fresh
        }
        return place(source, candidateID: candidateID, refreshes: 0)
    }

    /// Недостающие куски записи — в путь. Подсчёт и резерв под одним замком: параллельная отдача той же записи
    /// не поставит те же куски дважды.
    @discardableResult
    private func place(_ source: ByteSource, candidateID: String, refreshes: Int) -> Int {
        let entry = store.entry(source.key)
        entry.prepare(source)
        if entry.isComplete {
            completed(candidateID, videoID: source.key.videoID)
            return 0
        }
        let tickets = state.withLock { s -> [(String, BackgroundTicket)] in
            s.failures[candidateID] = nil
            let busy = s.inFlight.values.filter { $0.key == source.key && $0.length == source.link.contentLength }
            let tickets = entry.missingPieces(excluding: busy.map(\.range)).map { piece in
                var ticket = BackgroundTicket(key: source.key, range: piece, link: source.link,
                                              durationSeconds: source.durationSeconds, candidateID: candidateID)
                ticket.refreshes = refreshes
                return (ticket.encoded, ticket)
            }
            for (description, ticket) in tickets { s.inFlight[description] = ticket }
            return tickets
        }
        pinNow()
        for (description, ticket) in tickets { transport.start(ticket.request, description: description) }
        changed()
        return tickets.count
    }

    /// «Остановить»: куски этих строк (nil — все) отменяются, «в фоне» и причины снимаются. Скачанное остаётся.
    /// Повторы и обновления ссылки, которые уже доводятся, кусков не поставят — до новой отдачи строки.
    public func cancel(candidateIDs: Set<String>?) {
        let descriptions = state.withLock { s -> Set<String> in
            let taken = s.inFlight.filter { candidateIDs?.contains($0.value.candidateID) ?? true }
            for key in taken.keys { s.inFlight[key] = nil }
            if let candidateIDs {
                for id in candidateIDs { s.failures[id] = nil }
                s.halted.formUnion(candidateIDs)
            } else {
                s.failures = [:]
                s.haltedAll = true
            }
            return Set(taken.keys)
        }
        if !descriptions.isEmpty { transport.cancel(descriptions) }
        pinNow()
        changed()
    }

    /// Сохранение candidateID кончилось (скачан, упал, остановлен) или докачанная запись никому не нужна:
    /// закрепление и причина снимаются.
    public func release(candidateID: String) {
        state.withLock { s in
            s.awaiting[candidateID] = nil
            s.failures[candidateID] = nil
        }
        pinNow()
        changed()
    }

    // MARK: - Итоги задач (делегат сессии)

    /// Файл задачи готов (`didFinishDownloadingTo`) — синхронно, пока файл на месте: 206 с нашим Content-Range —
    /// в запись; 403/410 — обновить ссылку; 429/5xx — повтор; прочее — сбой. Кусок остаётся «в пути» (и запись
    /// закреплена), пока его байты переливаются.
    public func accept(description: String?, status: Int, contentRange: String?, file: URL) -> BackgroundVerdict {
        guard let description, let ticket = ticket(description) else { return .ignored }
        defer { finish(description) }
        switch status {
        case 206:
            if let contentRange, !ByteEntry.contentRange(contentRange, matches: ticket.range, length: ticket.length) {
                return .failed(candidateID: ticket.candidateID, .badResponse)
            }
            let entry = store.entry(ticket.key)
            do {
                try entry.ingest(file: file, range: ticket.range, length: ticket.length)
            } catch let error as ByteFetchError {
                return .failed(candidateID: ticket.candidateID, error == .disk ? .disk : .badResponse)
            } catch {
                return .failed(candidateID: ticket.candidateID, .disk)
            }
            return .ingested(candidateID: ticket.candidateID, key: ticket.key, complete: entry.isComplete)
        case 403, 410:
            return .refresh(ticket)
        case 200..<300:
            return .failed(candidateID: ticket.candidateID, .badResponse)      // не 206: весь файл или не то
        case 429, 500...:
            return ticket.retries < Self.maxRetries ? .retry(ticket) : .failed(candidateID: ticket.candidateID, .network)
        default:
            return .failed(candidateID: ticket.candidateID, .http(status))
        }
    }

    /// Задача кончилась ошибкой (`didCompleteWithError`): отмена — ничего; сеть — повтор, пока есть попытки.
    public func failed(description: String?, error: Error) -> BackgroundVerdict {
        guard let description, let ticket = ticket(description) else { return .ignored }
        finish(description)
        if (error as? URLError)?.code == .cancelled { return .ignored }
        return ticket.retries < Self.maxRetries ? .retry(ticket) : .failed(candidateID: ticket.candidateID, .network)
    }

    /// Делегат: довести вердикт отдельной задачей; `settle` дождётся её.
    public func followLater(_ verdict: BackgroundVerdict) {
        guard verdict != .ignored else { return }
        state.withLock { $0.following += 1 }
        Task {
            await follow(verdict)
            state.withLock { $0.following -= 1 }
        }
    }

    /// Дождаться вердиктов, которые ещё доводятся (до `timeout`): потом можно отдавать системе completion handler.
    public func settle(timeout: Duration = .seconds(20)) async {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while state.withLock({ $0.following > 0 }), clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Довести вердикт: запись целиком — `onComplete`; обновить ссылку и поставить заново; повторить; записать сбой.
    /// Строку остановили — ни обновления, ни повтора.
    public func follow(_ verdict: BackgroundVerdict) async {
        switch verdict {
        case .ignored:
            break
        case .ingested(let candidateID, let key, let complete):
            if complete { completed(candidateID, videoID: key.videoID) }
        case .refresh(let ticket):
            guard !isHalted(ticket.candidateID) else { break }
            guard ticket.refreshes < Self.maxRefreshes,
                  let fresh = await freshSource(ticket.candidateID, ticket.key) else {
                fail(ticket.candidateID, .linkExpired)
                return
            }
            guard !isHalted(ticket.candidateID) else { break }
            if fresh.link.contentLength != ticket.length || fresh.key != ticket.key {
                place(fresh, candidateID: ticket.candidateID, refreshes: ticket.refreshes + 1)   // другой файл — заново
                return
            }
            store.entry(fresh.key).prepare(fresh)
            var next = BackgroundTicket(key: fresh.key, range: ticket.range, link: fresh.link,
                                        durationSeconds: fresh.durationSeconds ?? ticket.durationSeconds,
                                        candidateID: ticket.candidateID)
            next.refreshes = ticket.refreshes + 1
            next.retries = ticket.retries
            start(next)
        case .retry(let ticket):
            guard !isHalted(ticket.candidateID) else { break }
            var next = ticket
            next.retries += 1
            if let expires = next.expires,
               ByteEntry.isExpired(ByteLink(url: next.url, contentLength: next.length, expires: expires), at: now()) {
                await follow(.refresh(next))
                return
            }
            start(next)
        case .failed(let candidateID, let failure):
            fail(candidateID, failure)
        }
        changed()
    }

    // MARK: - Внутри

    private func start(_ ticket: BackgroundTicket) {
        let description = ticket.encoded
        state.withLock { $0.inFlight[description] = ticket }
        pinNow()
        transport.start(ticket.request, description: description)
    }

    /// Кусок по описанию: из «в пути» или (задача прошлого запуска) из самого описания.
    private func ticket(_ description: String) -> BackgroundTicket? {
        state.withLock { $0.inFlight[description] } ?? BackgroundTicket.decode(description)
    }

    private func finish(_ description: String) {
        state.withLock { s in
            s.inFlight[description] = nil
            s.finished.insert(description)
        }
        pinNow()
    }

    private func isHalted(_ candidateID: String) -> Bool {
        state.withLock { $0.haltedAll || $0.halted.contains(candidateID) }
    }

    /// Свежая ссылка строки: одна на строку за раз — куски, получившие 403 вместе, ждут общую.
    private func freshSource(_ candidateID: String, _ key: ByteKey) async -> ByteSource? {
        let task = state.withLock { s -> Task<ByteSource?, Never> in
            if let running = s.refreshing[candidateID] { return running }
            let refresh = self.refresh
            let task = Task<ByteSource?, Never> { try? await refresh(candidateID, key) }
            s.refreshing[candidateID] = task
            return task
        }
        let fresh = await task.value
        state.withLock { s in
            if s.refreshing[candidateID] == task { s.refreshing[candidateID] = nil }
        }
        return fresh
    }

    private func completed(_ candidateID: String, videoID: String) {
        let handler = state.withLock { s -> (@Sendable (String) -> Void)? in
            s.awaiting[candidateID] = videoID
            s.failures[candidateID] = nil
            return s.onComplete
        }
        pinNow()
        changed()
        handler?(candidateID)
    }

    private func fail(_ candidateID: String, _ failure: BackgroundFailure) {
        state.withLock { $0.failures[candidateID] = failure }
        pinNow()
        changed()
    }

    /// Закреплены: куски в пути и докачанные записи, ждущие упаковки.
    private func pinNow() {
        let ids = state.withLock { s in Set(s.inFlight.values.map(\.key.videoID)).union(s.awaiting.values) }
        store.pin(ids, owner: Self.pinOwner)
    }

    private func changed() {
        state.withLock { $0.onChange }?()
    }
}

/// Рабочая фоновая сессия: `URLSessionConfiguration.background`, без cookie и кэша. Делегат отдаёт итоги
/// задач `BackgroundFetcher` (файл — синхронно, до возврата из делегата). Все события доставлены —
/// `onEventsFinished` (приложение зовёт системный completion handler).
public final class BackgroundURLSession: NSObject, URLSessionDownloadDelegate, BackgroundTransport, Sendable {
    let identifier: String
    private let state = Mutex<Wiring>(Wiring())

    private struct Wiring {
        var session: URLSession?
        var fetcher: BackgroundFetcher?
        var onEventsFinished: (@Sendable () -> Void)?
        /// События кончились раньше, чем приложение успело подписаться.
        var eventsPending = false
    }

    public init(identifier: String = BackgroundFetcher.identifier) {
        self.identifier = identifier
        super.init()
    }

    /// Кто принимает итоги задач. Сессия создаётся только теперь: события прошлого запуска не придут раньше, чем
    /// их есть кому принять.
    public func attach(_ fetcher: BackgroundFetcher) {
        let ready = state.withLock { s -> Bool in
            s.fetcher = fetcher
            return s.session != nil
        }
        guard !ready else { return }
        let config = URLSessionConfiguration.background(withIdentifier: identifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        state.withLock { $0.session = session }
    }

    /// Подписка на «все события доставлены»; они уже кончились — сразу.
    public func onEventsFinished(_ handler: @escaping @Sendable () -> Void) {
        let pending = state.withLock { s -> Bool in
            s.onEventsFinished = handler
            defer { s.eventsPending = false }
            return s.eventsPending
        }
        if pending { handler() }
    }

    public func start(_ request: URLRequest, description: String) {
        guard let session = state.withLock({ $0.session }) else { return }
        let task = session.downloadTask(with: request)
        task.taskDescription = description
        task.resume()
    }

    public func cancel(_ descriptions: Set<String>) {
        guard let session = state.withLock({ $0.session }) else { return }
        session.getAllTasks { tasks in
            for task in tasks where descriptions.contains(task.taskDescription ?? "") { task.cancel() }
        }
    }

    public func running() async -> [String] {
        guard let session = state.withLock({ $0.session }) else { return [] }
        return await session.allTasks.compactMap { task in
            task.state == .running || task.state == .suspended ? task.taskDescription : nil
        }
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                           didFinishDownloadingTo location: URL) {
        guard let fetcher = state.withLock({ $0.fetcher }) else { return }
        let http = downloadTask.response as? HTTPURLResponse
        let verdict = fetcher.accept(description: downloadTask.taskDescription, status: http?.statusCode ?? 0,
                                     contentRange: http?.value(forHTTPHeaderField: "Content-Range"), file: location)
        fetcher.followLater(verdict)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let fetcher = state.withLock({ $0.fetcher }) else { return }
        fetcher.followLater(fetcher.failed(description: task.taskDescription, error: error))
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let handler = state.withLock { s -> (@Sendable () -> Void)? in
            if s.onEventsFinished == nil { s.eventsPending = true }
            return s.onEventsFinished
        }
        handler?()
    }
}
