import Foundation
import Synchronization

/// Общее хранилище байтов потоков (план 19): файл на (видео, itag) в Caches/Streams и рядом — JSON скачанных кусков.
/// Плеер, радио, поиск и сохранение — клиенты одной записи (`ByteEntry`); запись на ключ одна.
public final class ByteStore: Sendable {
    /// Форматы потока на своём движке и для сохранения: Opus/WebM, 251 лучше 250 (решение 10).
    public static let opusItags = ["251", "250"]
    /// Первый кусок: голова WebM, Cues и ≈ 4 с звука (решение 1).
    public static let headBytes: Int64 = 64 * 1_024
    public static let defaultCapacity: Int64 = 2 * 1_024 * 1_024 * 1_024

    public let directory: URL
    let capacity: Int64
    let transport: ByteTransport
    let pause: @Sendable (Duration) async throws -> Void
    let now: @Sendable () -> Date
    private let state = Mutex(State())

    private struct SidecarMeta {
        var key: ByteKey
        var bytes: Int64
        var lastUsed: Date
    }

    private struct State {
        var entries: [ByteKey: ByteEntry] = [:]
        /// Закреплённые videoId по владельцу (окно радио): LRU их не трогает.
        var pins: [String: Set<String>] = [:]
        /// Кэш прочитанных с диска JSON-сайдкарoв (для неактивных записей: `trim` не парсит сотни файлов повторно).
        var sidecars: [String: SidecarMeta] = [:]
    }

    public init(directory: URL, capacity: Int64 = ByteStore.defaultCapacity,
                transport: @escaping ByteTransport = ByteStore.urlSession,
                pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.capacity = capacity
        self.transport = transport
        self.pause = pause
        self.now = now
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Хранилище приложения: Caches/Streams.
    public convenience init(paths: StoragePaths) {
        self.init(directory: paths.streamsDir)
    }

    /// Запись ключа (одна на ключ); скачанное в прошлые запуски подхватывается из JSON рядом с файлом.
    public func entry(_ key: ByteKey) -> ByteEntry {
        state.withLock { s in
            if let entry = s.entries[key] { return entry }
            s.sidecars.removeValue(forKey: "\(key.baseName).json")
            let entry = ByteEntry(key: key, directory: directory, transport: transport, pause: pause, now: now,
                                  idle: { [weak self] in self?.trim() })
            s.entries[key] = entry
            return entry
        }
    }

    /// Запись видео, скачанная целиком (251, иначе 250): играть и сохранять без сети. Ищет и на диске.
    public func complete(videoID: String) -> ByteEntry? {
        for itag in Self.opusItags {
            let key = ByteKey(videoID: videoID, itag: itag)
            if let known = state.withLock({ $0.entries[key] }) {
                if known.isComplete { return known }
                continue
            }
            let sidecar = ByteEntry.sidecarURL(key, in: directory).path(percentEncoded: false)
            guard FileManager.default.fileExists(atPath: sidecar) else { continue }
            let loaded = entry(key)
            if loaded.isComplete { return loaded }
        }
        return nil
    }

    /// Живая ссылка видео у записи этой сессии (плеер, радио, поиск): сохранение берёт её без resolve.
    public func live(videoID: String) -> ByteSource? {
        let date = now()
        let entries = state.withLock { s in Self.opusItags.compactMap { s.entries[ByteKey(videoID: videoID, itag: $0)] } }
        return entries.lazy.compactMap { $0.liveSource(at: date) }.first
    }

    /// Сколько байт видео лежит на диске (оба формата) и когда его последний раз открывали; nil — ничего нет.
    /// Новых записей не заводит: незнакомое видео читается из JSON рядом с файлом (предзагрузка считает свой гигабайт).
    public func footprint(videoID: String) -> (bytes: Int64, lastUsed: Date)? {
        var bytes: Int64 = 0
        var lastUsed: Date?
        let decoder = JSONDecoder()
        for itag in Self.opusItags {
            let key = ByteKey(videoID: videoID, itag: itag)
            let name = "\(key.baseName).json"
            let knownOrCached = state.withLock { s -> (ByteEntry?, SidecarMeta?) in
                (s.entries[key], s.sidecars[name])
            }
            if let known = knownOrCached.0 {
                let count = known.ranges.count
                guard count > 0 else { continue }
                bytes += count
                lastUsed = max(lastUsed ?? .distantPast, known.lastUsed)
                continue
            }
            if let cached = knownOrCached.1 {
                guard cached.bytes > 0 else { continue }
                bytes += cached.bytes
                lastUsed = max(lastUsed ?? .distantPast, cached.lastUsed)
                continue
            }
            guard let data = try? Data(contentsOf: ByteEntry.sidecarURL(key, in: directory)),
                  let car = try? decoder.decode(ByteSidecar.self, from: data) else { continue }
            let meta = SidecarMeta(key: car.key, bytes: car.ranges.count, lastUsed: car.lastUsed)
            state.withLock { s in if s.entries[key] == nil { s.sidecars[name] = meta } }
            guard meta.bytes > 0 else { continue }
            bytes += meta.bytes
            lastUsed = max(lastUsed ?? .distantPast, meta.lastUsed)
        }
        return lastUsed.map { (bytes, $0) }
    }

    /// Убрать видео с диска (оба формата), если его сейчас никто не читает и не качает: LRU и «Очистить»
    /// предзагрузки. true — на диске от него ничего не осталось; false — запись занята (играет, сохраняется).
    @discardableResult
    public func remove(videoID: String) -> Bool {
        var removed = true
        for itag in Self.opusItags {
            let key = ByteKey(videoID: videoID, itag: itag)
            if let known = state.withLock({ $0.entries[key] }) {
                if known.evictIfIdle() {
                    state.withLock {
                        _ = $0.entries.removeValue(forKey: key)
                        $0.sidecars.removeValue(forKey: "\(key.baseName).json")
                    }
                } else {
                    removed = false
                }
                continue
            }
            state.withLock { _ = $0.sidecars.removeValue(forKey: "\(key.baseName).json") }
            try? FileManager.default.removeItem(at: directory.appending(path: "\(key.baseName).webm"))
            try? FileManager.default.removeItem(at: ByteEntry.sidecarURL(key, in: directory))
        }
        return removed
    }

    /// Закрепить videoId владельца (заменяет его прежний набор; пустой — снять).
    public func pin(_ videoIDs: Set<String>, owner: String) {
        state.withLock { $0.pins[owner] = videoIDs.isEmpty ? nil : videoIDs }
    }

    /// Сверх ёмкости — удалить самые давние (lastUsed), кроме закреплённых и открытых (решение 13). Целиком
    /// и недокачанные — одинаково. Зовётся, когда петля записи кончилась.
    public func trim() {
        let (pinned, entries, cachedSidecars) = state.withLock { s in
            (s.pins.values.reduce(into: Set<String>()) { $0.formUnion($1) }, s.entries, s.sidecars)
        }
        let entriesBySidecar = Dictionary(uniqueKeysWithValues: entries.map { ("\($0.key.baseName).json", $0.value) })
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        let present = Set(names.filter { $0.hasSuffix(".json") })
        var items: [(name: String, meta: SidecarMeta)] = []
        items.reserveCapacity(present.count)
        var newlyCached: [String: SidecarMeta] = [:]
        let decoder = JSONDecoder()
        for name in present {
            if let entry = entriesBySidecar[name] {
                items.append((name, SidecarMeta(key: entry.key, bytes: entry.ranges.count, lastUsed: entry.lastUsed)))
            } else if let cached = cachedSidecars[name] {
                items.append((name, cached))
            } else if let data = try? Data(contentsOf: directory.appending(path: name)),
                      let car = try? decoder.decode(ByteSidecar.self, from: data) {
                let meta = SidecarMeta(key: car.key, bytes: car.ranges.count, lastUsed: car.lastUsed)
                items.append((name, meta))
                newlyCached[name] = meta
            }
        }
        var evictedNames: [String] = []
        var total = items.reduce(Int64(0)) { $0 + $1.meta.bytes }
        for item in items.sorted(by: { $0.meta.lastUsed < $1.meta.lastUsed }) where total > capacity {
            let car = item.meta
            guard !pinned.contains(car.key.videoID) else { continue }
            if let entry = entries[car.key] {
                guard entry.evictIfIdle() else { continue }
                state.withLock { _ = $0.entries.removeValue(forKey: car.key) }
            } else {
                try? FileManager.default.removeItem(at: directory.appending(path: "\(car.key.baseName).webm"))
                try? FileManager.default.removeItem(at: ByteEntry.sidecarURL(car.key, in: directory))
            }
            evictedNames.append(item.name)
            total -= car.bytes
        }
        state.withLock { s in
            for (name, meta) in newlyCached where s.entries[meta.key] == nil { s.sidecars[name] = meta }
            for name in s.sidecars.keys where !present.contains(name) { s.sidecars.removeValue(forKey: name) }
            for name in evictedNames { s.sidecars.removeValue(forKey: name) }
        }
    }

    /// Рабочий транспорт: эфемерная сессия без cookie и кэша, чанки Data напрямую из `URLSessionDataDelegate`
    /// (без побайтового цикла `AsyncBytes`). Перестали читать — запрос отменяется.
    public static let urlSession: ByteTransport = { request in
        try await chunkedSession.stream(request)
    }

    static let chunkedSession: ChunkedURLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return ChunkedURLSession(configuration: config)
    }()
}

/// Потоковая загрузка по готовым чанкам `Data` из `URLSessionDataDelegate` вместо побайтового `URLSession.bytes(for:)`.
public final class ChunkedURLSession: Sendable {
    private let session: URLSession
    private let delegate: Delegate

    public init(configuration: URLSessionConfiguration) {
        let delegate = Delegate()
        self.delegate = delegate
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    public func stream(_ request: URLRequest) async throws -> (AsyncThrowingStream<Data, Error>, URLResponse) {
        let task = session.dataTask(with: request)
        let id = task.taskIdentifier
        let delegate = self.delegate
        var streamContinuation: AsyncThrowingStream<Data, Error>.Continuation!
        let body = AsyncThrowingStream<Data, Error> { continuation in
            streamContinuation = continuation
            continuation.onTermination = { _ in
                delegate.cancel(id: id, beforeRegister: false)
                task.cancel()
            }
        }
        let response: URLResponse = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { responseContinuation in
                delegate.register(id: id, response: responseContinuation, body: streamContinuation)
                task.resume()
            }
        } onCancel: {
            delegate.cancel(id: id, beforeRegister: true)
            task.cancel()
        }
        return (body, response)
    }

    private final class Delegate: NSObject, URLSessionDataDelegate, Sendable {
        private struct Entry {
            var response: CheckedContinuation<URLResponse, Error>?
            var body: AsyncThrowingStream<Data, Error>.Continuation?
            var cancelled = false
        }

        private let tasks = Mutex<[Int: Entry]>([:])

        func register(id: Int, response: CheckedContinuation<URLResponse, Error>,
                      body: AsyncThrowingStream<Data, Error>.Continuation) {
            let alreadyCancelled = tasks.withLock { map -> Bool in
                if map[id]?.cancelled == true {
                    map.removeValue(forKey: id)
                    return true
                }
                map[id] = Entry(response: response, body: body, cancelled: false)
                return false
            }
            if alreadyCancelled {
                response.resume(throwing: CancellationError())
                body.finish(throwing: CancellationError())
            }
        }

        func cancel(id: Int, beforeRegister: Bool) {
            let pending = tasks.withLock { map -> Entry? in
                if let existing = map.removeValue(forKey: id) {
                    return existing
                }
                if beforeRegister {
                    map[id] = Entry(response: nil, body: nil, cancelled: true)
                }
                return nil
            }
            pending?.response?.resume(throwing: CancellationError())
            pending?.body?.finish(throwing: CancellationError())
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            let cont = tasks.withLock { map -> CheckedContinuation<URLResponse, Error>? in
                guard var entry = map[dataTask.taskIdentifier] else { return nil }
                let r = entry.response
                entry.response = nil
                map[dataTask.taskIdentifier] = entry
                return r
            }
            guard let cont else {
                completionHandler(.cancel)
                return
            }
            cont.resume(returning: response)
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !data.isEmpty else { return }
            let body = tasks.withLock { $0[dataTask.taskIdentifier]?.body }
            body?.yield(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let entry = tasks.withLock { $0.removeValue(forKey: task.taskIdentifier) }
            guard let entry else { return }
            if let response = entry.response {
                let err = error ?? URLError(.unknown)
                response.resume(throwing: err)
                entry.body?.finish(throwing: err)
            } else if let error {
                entry.body?.finish(throwing: error)
            } else {
                entry.body?.finish()
            }
        }
    }
}
