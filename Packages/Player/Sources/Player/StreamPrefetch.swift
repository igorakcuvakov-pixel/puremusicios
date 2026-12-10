import Core
import Foundation
import Observation

/// Полосы предзагрузки — по тому, как скоро трек увидят или включат (решение пользователя 2026-12-08).
/// Порядок работы — порядок полос; внутри полосы — как дал экран (сверху вниз, первые места первыми).
public enum PrefetchLane: Int, CaseIterable, Comparable, Sendable {
    /// Открытая сейчас страница (исполнитель, альбом, «Плейлист дня»): переход переставляет её вперёд.
    case focus
    /// Следующие потоки очереди.
    case queue
    /// Главная над сгибом: «Плейлист дня» сверху, «Недавнее».
    case home
    /// «Популярное» самых слушаемых исполнителей.
    case artists
    /// Остальное того же рода: альбомы «Новых релизов».
    case rest

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Сеть и устройство глазами предзагрузки (приложение собирает из NWPathMonitor, режима энергосбережения, фазы
/// сцены, загрузок пользователя и старта воспроизведения).
public struct PrefetchConditions: Equatable, Sendable {
    public enum Network: Equatable, Sendable {
        case offline
        /// Сотовая, точка доступа или «Экономия данных»: только ссылки, без файлов.
        case metered
        /// Wi‑Fi (или кабель) без «Экономии данных».
        case unmetered
    }

    public var network: Network
    /// Режим энергосбережения — пауза целиком.
    public var lowPower: Bool
    /// Приложение на экране: в фоне (и при игре с экрана блокировки) предзагрузка стоит.
    public var active: Bool
    /// Пользователь что-то качает сам или стартует воспроизведение — не мешать.
    public var busy: Bool
    /// Байты нужны: потоки играет свой движок («Новый движок»); без него поток играет AVPlayer по ссылке.
    public var keepsBytes: Bool

    public init(network: Network = .offline, lowPower: Bool = false, active: Bool = false, busy: Bool = false,
                keepsBytes: Bool = true) {
        self.network = network
        self.lowPower = lowPower
        self.active = active
        self.busy = busy
        self.keepsBytes = keepsBytes
    }

    /// Ссылки заранее: любая сеть, приложение на экране, без энергосбережения, никто не занят.
    public var allowsResolve: Bool { active && !lowPower && !busy && network != .offline }
    /// Файлы заранее: ещё и безлимитная сеть, и свой движок.
    public var allowsBytes: Bool { allowsResolve && keepsBytes && network == .unmetered }
}

/// Ссылки для предзагрузки — тем же лёгким путём, что потом возьмёт тап (кэш ссылок источника).
public struct PrefetchLinks {
    /// Добыть ссылку заранее (только лёгкий путь, без тяжёлых фолбэков) и вернуть её; nil — не вышло.
    public var resolve: @MainActor (StreamRequest) async -> StreamLink?
    /// Свежая ссылка из кэша — без сети; nil — нет или протухла.
    public var cached: @MainActor (StreamRequest) -> StreamLink?
    /// Ссылка не сработала (403): забыть, следующий `resolve` добудет новую.
    public var forget: @MainActor (StreamRequest) -> Void

    public init(resolve: @escaping @MainActor (StreamRequest) async -> StreamLink?,
                cached: @escaping @MainActor (StreamRequest) -> StreamLink? = { _ in nil },
                forget: @escaping @MainActor (StreamRequest) -> Void = { _ in }) {
        self.resolve = resolve
        self.cached = cached
        self.forget = forget
    }
}

/// Предзагрузка потоков (план 19 → решение 2026-12-08): то, что пользователь скорее всего включит следующим, заранее
/// получает ссылку, а на Wi‑Fi — и файл Opus целиком в общем хранилище байтов (`ByteStore`, Caches/Streams, не
/// библиотека). Тап по такому треку играет сразу с диска; ♥ и «Сохранить» берут те же байты (`DownloadQueue+Bytes`).
///
/// - Порядок — полосы `PrefetchLane`; повтор потока в двух полосах — по более важной. Обновление полосы (переход
///   на страницу, сдвиг очереди) переставляет работу сразу; идущая закачка менее важного обрывается (скачанное
///   остаётся).
/// - Работа строго по одному (`PrefetchPacer`: пауза между запросами, предел в час), фоновым приоритетом.
/// - Скачанное предзагрузкой — не больше `budget` (1 ГБ): самое давнее и уже не нужное вытесняется; нужное важнее
///   не вытесняется ради менее важного. Список скачанного — файл рядом (`ledgerURL`), переживает перезапуск.
/// - Ссылка живёт до expire − длительность − 5 мин (как кэш ссылок YouTube): протухла — добывается заново, если трек
///   всё ещё в плане и файла нет.
/// - Сбой — пауза `retryAfter` для этого трека: офлайн петля не крутится.
@MainActor @Observable
public final class StreamPrefetch {
    public static let windowSize = 12
    /// 1 ГБ (решение пользователя: «место не важно, лишь бы до гигабайта»).
    public static let defaultBudget: Int64 = 1_000_000_000
    /// Без файлов (сотовая сеть) ссылки добываются только первым стольким трекам плана.
    public static let resolveAhead = 8
    /// Дальше этого места в плане предзагрузка не смотрит.
    static let horizon = 60
    public static let retryAfter: TimeInterval = 600
    public static let pinOwner = "prefetch"
    /// Сколько раз повторить удаление забытого (`forget`), пока его запись занята: по полсекунды — 10 с.
    static let discardRetries = 20
    /// Запас ссылки сверх длины песни (как `StreamLinkCache.margin`).
    static let linkMargin: TimeInterval = 300

    /// Байт, скачанных предзагрузкой и лежащих на диске («Предзагрузка: N МБ»).
    public private(set) var usedBytes: Int64 = 0

    /// Сеть и устройство: приложение присваивает при каждом изменении — работа пересматривается сразу.
    @ObservationIgnored public var conditions: PrefetchConditions {
        didSet { if conditions != oldValue { poke() } }
    }

    let store: ByteStore
    let links: PrefetchLinks
    public let pacer: PrefetchPacer
    let budget: Int64
    private let ledgerURL: URL?
    @ObservationIgnored private let ledgerQueue = DispatchQueue(label: "plastinka.prefetch.ledger", qos: .background)
    /// Фоновая сеть YouTube молчит (пауза после бот-проверки): ничего нового не начинается.
    private let held: @MainActor () -> Bool
    private let now: @Sendable () -> Date
    /// Сон таймера простоя (тесты подменяют, чтобы будил только `poke`).
    private let idleSleep: @Sendable (Duration) async throws -> Void

    @ObservationIgnored private var lanes: [PrefetchLane: [StreamRequest]] = [:]
    /// Скачанное предзагрузкой: videoId → когда.
    @ObservationIgnored private var ledger: [String: Date] = [:]
    /// Сколько байт у записей списка на диске (по `ByteStore.footprint`).
    @ObservationIgnored private var sizes: [String: Int64] = [:]
    /// Ссылка добыта и свежа до этой даты (по id строки).
    @ObservationIgnored private var resolvedUntil: [String: Date] = [:]
    /// Файла Opus нет (не наш формат) — качать нечего.
    @ObservationIgnored private var noBytes: Set<String> = []
    /// Файл лежит целиком (проверено).
    @ObservationIgnored private var ready: Set<String> = []
    @ObservationIgnored private var failedAt: [String: Date] = [:]
    /// Строки, которые больше не предзагружаются в этом запуске (`forget`): их ключ теперь ведёт к файлу библиотеки.
    @ObservationIgnored private var retired: Set<String> = []
    /// Гигабайт занят нужным важнее: с этого id и дальше файлы не качаются, пока план не сменится.
    @ObservationIgnored private var budgetStop: String?
    @ObservationIgnored private var current: (id: String, bytes: Bool, task: Task<Void, Never>)?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var wakeup: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// Журнал работы для тестов: «resolve:<id>», «bytes:<id>», «evict:<videoId>».
    @ObservationIgnored private(set) var log: [String] = []

    public init(store: ByteStore, links: PrefetchLinks, pacer: PrefetchPacer = PrefetchPacer(),
                budget: Int64 = StreamPrefetch.defaultBudget, ledgerURL: URL? = nil,
                conditions: PrefetchConditions = PrefetchConditions(),
                held: @escaping @MainActor () -> Bool = { false },
                now: @escaping @Sendable () -> Date = { Date() },
                idleSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.store = store
        self.links = links
        self.pacer = pacer
        self.budget = budget
        self.ledgerURL = ledgerURL
        self.conditions = conditions
        self.held = held
        self.now = now
        self.idleSleep = idleSleep
        if let ledgerURL, let data = try? Data(contentsOf: ledgerURL),
           let saved = try? JSONDecoder().decode([String: Date].self, from: data) {
            ledger = saved
        }
        worker = Task(priority: .background) { [weak self] in await self?.run() }
        Task(priority: .background) { [weak self] in await self?.measure() }
    }

    /// Остановить работу (тесты; приложение живёт с одной предзагрузкой до конца).
    public func stop() {
        worker?.cancel()
        worker = nil
        timer?.cancel()
        current?.task.cancel()
        poke()
        ledgerQueue.sync {}
    }

    // MARK: - План

    /// Потоки очереди после текущего, по порядку, не больше count (полоса `queue`).
    public static func window(queue: [QueueEntry], after index: Int?, count: Int = windowSize) -> [StreamRequest] {
        let start = (index ?? -1) + 1
        guard start < queue.count else { return [] }
        var out: [StreamRequest] = []
        for entry in queue[start...] {
            guard case .stream(let request) = entry.content else { continue }
            out.append(request)
            if out.count == count { break }
        }
        return out
    }

    /// Полоса сменилась (экран, очередь, переход): план пересчитан, работа пересмотрена сразу.
    public func update(_ lane: PrefetchLane, _ requests: [StreamRequest]) {
        guard lanes[lane] ?? [] != requests else { return }
        lanes[lane] = requests
        failedAt = failedAt.filter { id, _ in plan.contains { $0.id == id } }
        budgetStop = nil
        store.pin(Set(plan.compactMap(\.youtubeVideoID)), owner: Self.pinOwner)
        poke()
    }

    /// Порядок работы: полосы по важности, без повторов; только YouTube (у него есть кэш ссылок и Opus).
    public var plan: [StreamRequest] {
        var seen = Set<String>()
        var out: [StreamRequest] = []
        for lane in PrefetchLane.allCases {
            for request in lanes[lane] ?? [] where request.youtubeVideoID != nil && !retired.contains(request.id)
                && seen.insert(request.id).inserted {
                out.append(request)
                if out.count == Self.horizon { return out }
            }
        }
        return out
    }

    /// Что качается или добывается сейчас (тесты).
    var active: String? { current?.id }

    // MARK: - «Очистить»

    /// «Очистить» в «Качестве и памяти»: всё скачанное предзагрузкой, что сейчас не играет и не сохраняется, —
    /// с диска. Возвращает, сколько байт освободилось. Дальше предзагрузка снова набирает по своим правилам.
    @discardableResult
    public func clear() -> Int64 {
        if let current, current.bytes { current.task.cancel() }
        var freed: Int64 = 0
        for videoID in ledger.keys.sorted() where store.remove(videoID: videoID) {
            freed += sizes[videoID] ?? 0
            ledger[videoID] = nil
            sizes[videoID] = nil
        }
        ready = []
        budgetStop = nil
        saveLedger()
        usedBytes = sizes.values.reduce(0, +)
        return freed
    }

    // MARK: - Замена звука

    /// Звук трека библиотеки заменили другим источником («Скачать из другого источника…»): прежний ключ (ids) теперь
    /// псевдоним нового, его строки играют файл библиотеки, а заготовленное под него — старая версия записи. Строки
    /// уходят из плана до конца запуска (полоса могла собраться до смены псевдонимов), ссылки и пометки забываются,
    /// идущая работа над ними обрывается, скачанное предзагрузкой — с диска (что сейчас играет или сохраняется,
    /// хранилище не отдаёт — оно уйдёт обычным вытеснением). Не YouTube — предзагрузке нечего забывать.
    public func forget(_ ids: Set<String>) {
        let ids = ids.filter { Self.videoID($0) != nil }
        guard !ids.isEmpty else { return }
        retired.formUnion(ids)
        if let current, ids.contains(current.id) { current.task.cancel() }
        for id in ids {
            resolvedUntil[id] = nil
            failedAt[id] = nil
            noBytes.remove(id)
            ready.remove(id)
            if budgetStop == id { budgetStop = nil }
            if let videoID = Self.videoID(id) { discard(videoID) }
        }
        store.pin(Set(plan.compactMap(\.youtubeVideoID)), owner: Self.pinOwner)
        poke()
    }

    /// Скачанное предзагрузкой под videoId — с диска и из списка. Занято (оборванная закачка ещё отпускает запись,
    /// трек играет или сохраняется) — ещё раз через полсекунды, недолго (`discardRetries`); не вышло — уйдёт обычным
    /// вытеснением: строки нет в плане, она вытесняется первой.
    private func discard(_ videoID: String, attempt: Int = 0) {
        guard ledger[videoID] != nil else { return }
        guard store.remove(videoID: videoID) else {
            guard attempt < Self.discardRetries else { return }
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                self?.discard(videoID, attempt: attempt + 1)
            }
            return
        }
        log.append("forget:\(videoID)")
        ledger[videoID] = nil
        sizes[videoID] = nil
        saveLedger()
        usedBytes = sizes.values.reduce(0, +)
    }

    /// videoId из «youtube:<id>»; другой источник — nil.
    private static func videoID(_ id: String) -> String? {
        id.hasPrefix("youtube:") && id.count > "youtube:".count ? String(id.dropFirst("youtube:".count)) : nil
    }

    // MARK: - Работа

    private enum Job {
        case resolve(StreamRequest)
        case bytes(StreamRequest)

        var request: StreamRequest {
            switch self {
            case .resolve(let r), .bytes(let r): r
            }
        }

        var isBytes: Bool { if case .bytes = self { true } else { false } }
        var cost: Int { isBytes ? 2 : 1 }
    }

    /// Разбудить работу: условия, план или время сменились. Идущая закачка, которой теперь не место (нельзя файлы,
    /// ушла из плана, впереди появилось важнее), обрывается.
    public func poke() {
        if let current, current.bytes {
            let index = plan.firstIndex { $0.id == current.id }
            var drop = !conditions.allowsBytes || held() || index == nil
            if !drop, let index, let next = nextJob().job, let other = plan.firstIndex(where: { $0.id == next.request.id }),
               other < index {
                drop = true
            }
            if drop { current.task.cancel() }
        }
        let waiting = wakeup
        wakeup = nil
        waiting?.resume()
    }

    private func run() async {
        while !Task.isCancelled {
            let (job, wake) = nextJob()
            guard let job else {
                await idle(until: wake)
                continue
            }
            if let slot = pacer.nextSlot(cost: job.cost), slot > now() {
                await idle(until: slot)
                continue
            }
            let task = Task(priority: .background) { await self.perform(job) }
            current = (job.request.id, job.isBytes, task)
            await task.value
            current = nil
        }
    }

    /// Следующее дело и когда проснуться, если дела нет.
    private func nextJob() -> (job: Job?, wake: Date?) {
        let c = conditions
        guard c.allowsResolve else { return (nil, nil) }
        let date = now()
        if held() { return (nil, date.addingTimeInterval(60)) }
        var wake: Date?
        func later(_ at: Date) { wake = min(wake ?? at, at) }
        for (index, request) in plan.enumerated() {
            let id = request.id
            if let failed = failedAt[id] {
                let retry = failed.addingTimeInterval(Self.retryAfter)
                if date < retry {
                    later(retry)
                    continue
                }
                failedAt[id] = nil
            }
            if isReady(request) { continue }
            if c.allowsBytes, !noBytes.contains(id) {
                if budgetStop == id { break }
                return (.bytes(request), nil)
            }
            // Только ссылки: ближним, пока свежи.
            guard index < Self.resolveAhead else { break }
            if let until = resolvedUntil[id], date < until {
                later(until)
                continue
            }
            return (.resolve(request), nil)
        }
        return (nil, wake)
    }

    /// Файл лежит целиком — ни ссылка, ни байты не нужны.
    private func isReady(_ request: StreamRequest) -> Bool {
        if ready.contains(request.id) { return true }
        guard let videoID = request.youtubeVideoID, store.complete(videoID: videoID) != nil else { return false }
        ready.insert(request.id)
        return true
    }

    private func perform(_ job: Job) async {
        switch job {
        case .resolve(let request):
            do {
                _ = try await pacer.run { await self.resolve(request) }
            } catch {
                // Отмена ожидания очереди: ничего не начато.
            }
        case .bytes(let request):
            await fetch(request)
        }
    }

    /// Ссылка (из кэша или лёгким путём) и её срок. Без ссылки — сбой с паузой.
    private func resolve(_ request: StreamRequest) async -> StreamLink? {
        log.append("resolve:\(request.id)")
        guard let link = await links.resolve(request) else {
            if !Task.isCancelled { failedAt[request.id] = now() }
            return nil
        }
        note(link, for: request)
        return link
    }

    private func note(_ link: StreamLink, for request: StreamRequest) {
        if link.bytes == nil { noBytes.insert(request.id) }
        let expires = link.bytes?.link.expires ?? now().addingTimeInterval(Self.linkMargin * 2)
        let song = link.durationSeconds ?? request.durationSeconds ?? 0
        resolvedUntil[request.id] = expires.addingTimeInterval(-song - Self.linkMargin)
    }

    /// Файл целиком: ссылка (кэш — без сети), место в гигабайте, запись хранилища клиентом `.prefetch`.
    private func fetch(_ request: StreamRequest) async {
        guard let videoID = request.youtubeVideoID else { return }
        do {
            let outcome: Bool? = try await pacer.run(cost: 2) {
                let link: StreamLink
                if let fresh = links.cached(request) {
                    note(fresh, for: request)
                    link = fresh
                } else {
                    guard let found = await resolve(request) else { return false }
                    link = found
                }
                try Task.checkCancellation()
                guard let source = link.bytes else { return false }       // не Opus: тап сыграет AVPlayer'ом
                guard makeRoom(for: source.link.contentLength, before: request) else {
                    budgetStop = request.id
                    return false
                }
                log.append("bytes:\(request.id)")
                let entry = store.entry(source.key)
                let handle = entry.open(source, priority: .prefetch)
                defer { handle.close() }
                ledger[videoID] = now()
                saveLedger()
                try await entry.waitComplete()
                return true
            }
            guard outcome == true else { return }
            ready.insert(request.id)
            await remeasure(videoID)
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                if retired.contains(request.id) {
                    discard(videoID)                  // строку забыли (`forget`): её байты — старая версия
                    return
                }
                await remeasure(videoID)              // оборвали: скачанное лежит и считается
                return
            }
            if case ByteFetchError.http(let code) = error, code == 403 || code == 410 { links.forget(request) }
            failedAt[request.id] = now()
            await remeasure(videoID)
        }
    }

    /// Освободить место под size байт для request: сперва давнее, которого нет в плане, потом — менее важное из плана.
    /// Нужное важнее request не трогается. false — не влезает.
    private func makeRoom(for size: Int64, before request: StreamRequest) -> Bool {
        guard let videoID = request.youtubeVideoID else { return false }
        var used = sizes.filter { $0.key != videoID }.values.reduce(0, +)
        if used + size <= budget { return true }
        let order = plan.compactMap(\.youtubeVideoID)
        let position = order.firstIndex(of: videoID) ?? order.count
        let wanted = Set(order[..<position])
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let eligible = ledger.keys.filter { $0 != videoID && !wanted.contains($0) }
        var lastUsed: [String: Date] = [:]
        for id in eligible where rank[id] == nil {
            lastUsed[id] = store.footprint(videoID: id)?.lastUsed ?? .distantPast
        }
        let candidates = eligible.sorted { a, b in
            switch (rank[a], rank[b]) {
            case (nil, nil): return (lastUsed[a] ?? .distantPast) < (lastUsed[b] ?? .distantPast)
            case (nil, _): return true                // нет в плане — первым
            case (_, nil): return false
            case (let x?, let y?): return x > y       // из плана — с самого неважного
            }
        }
        for candidate in candidates where used + size > budget {
            guard store.remove(videoID: candidate) else { continue }
            log.append("evict:\(candidate)")
            used -= sizes[candidate] ?? 0
            ledger[candidate] = nil
            sizes[candidate] = nil
            ready = ready.filter { $0 != "youtube:\(candidate)" }
        }
        saveLedger()
        usedBytes = sizes.values.reduce(0, +)
        return used + size <= budget
    }

    private func idle(until date: Date?) async {
        timer?.cancel()
        timer = nil
        if let date {
            let delay = max(0, date.timeIntervalSince(now()))
            let sleep = idleSleep
            timer = Task { [weak self] in
                guard (try? await sleep(.milliseconds(Int((delay * 1_000).rounded(.up))))) != nil else { return }
                self?.poke()
            }
        }
        guard !Task.isCancelled else { return }
        await withCheckedContinuation { wakeup = $0 }
    }

    // MARK: - Учёт

    /// Размеры записей списка с диска (вне главного потока); пропавших (вытеснил общий LRU) — из списка.
    private func measure() async {
        let store = self.store
        let ids = Array(ledger.keys)
        let found = await Task.detached(priority: .background) { () -> [String: Int64] in
            var out: [String: Int64] = [:]
            for id in ids { if let print = store.footprint(videoID: id) { out[id] = print.bytes } }
            return out
        }.value
        for id in ids where found[id] == nil && current?.id != "youtube:\(id)" { ledger[id] = nil }
        for (id, bytes) in found where ledger[id] != nil { sizes[id] = bytes }
        saveLedger()
        usedBytes = sizes.values.reduce(0, +)
    }

    private func remeasure(_ videoID: String) async {
        guard ledger[videoID] != nil else { return }
        let store = self.store
        let bytes = await Task.detached(priority: .background) { store.footprint(videoID: videoID)?.bytes }.value
        if let bytes {
            sizes[videoID] = bytes
        } else {
            ledger[videoID] = nil
            sizes[videoID] = nil
            saveLedger()
        }
        usedBytes = sizes.values.reduce(0, +)
    }

    /// Перечитать занятое с диска («Качество и память» при показе: общий LRU мог что-то вытеснить).
    public func refreshUsage() async {
        await measure()
    }

    private func saveLedger() {
        guard let ledgerURL else { return }
        let snapshot = ledger
        ledgerQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: ledgerURL, options: .atomic)
        }
    }
}
