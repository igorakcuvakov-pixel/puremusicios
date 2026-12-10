import Core
import Foundation
import Synchronization

/// Сессия плеера для перезапуска приложения: очередь, текущий, исходный порядок перемешанного, режимы, позиция.
/// Лежит файлом в Application Support (`StoragePaths.playerSessionURL`), не в базе. Трек библиотеки — только id: при
/// восстановлении берётся свежий из библиотеки (удалённый выпадает); поток — то, что показать, ссылки в нём нет —
/// она добывается заново, когда поток заиграет.
public struct PlayerSession: Codable, Sendable, Equatable {
    /// Формат файла. Другой (старый) — файл не читается и удаляется.
    public static let currentVersion = 1
    /// Сколько элементов очереди сохраняется вокруг текущего.
    public static let entryLimit = 500
    /// Из них до текущего (сыгранные — «Назад»).
    public static let entriesBefore = 100

    public enum Item: Codable, Sendable, Equatable {
        case track(id: String)
        case stream(request: StreamRequest)
    }

    /// Элемент очереди: место (как у `QueueEntry.slot`) и что на нём.
    public struct Entry: Codable, Sendable, Equatable {
        public var slot: UUID
        public var item: Item

        public init(slot: UUID, item: Item) {
            self.slot = slot
            self.item = item
        }

        init(_ entry: QueueEntry) {
            switch entry.content {
            case .track(let track): self.init(slot: entry.slot, item: .track(id: track.id))
            case .stream(let request): self.init(slot: entry.slot, item: .stream(request: request))
            }
        }
    }

    public var version: Int
    /// Очередь в порядке игры.
    public var entries: [Entry]
    public var currentIndex: Int
    /// Перемешано: исходный порядок — места `entries`. nil — не перемешано.
    public var originalOrder: [UUID]?
    public var isShuffled: Bool
    public var repeatMode: RepeatMode
    /// Секунда текущего.
    public var position: Double
    public var savedAt: Date

    public init(version: Int = PlayerSession.currentVersion, entries: [Entry], currentIndex: Int,
                originalOrder: [UUID]? = nil, isShuffled: Bool = false, repeatMode: RepeatMode = .off,
                position: Double, savedAt: Date) {
        self.version = version
        self.entries = entries
        self.currentIndex = currentIndex
        self.originalOrder = originalOrder
        self.isShuffled = isShuffled
        self.repeatMode = repeatMode
        self.position = position
        self.savedAt = savedAt
    }

    /// Файл этого формата и цел: текущий внутри очереди, позиция — число.
    public var isValid: Bool {
        version == Self.currentVersion && entries.indices.contains(currentIndex) && position.isFinite
    }

    /// Какие индексы очереди из count сохранить вокруг current: не больше `entryLimit`, до текущего — не больше
    /// `entriesBefore`, если после него хватает.
    static func window(count: Int, around current: Int) -> Range<Int> {
        guard count > entryLimit else { return 0..<count }
        let start = max(0, min(current - entriesBefore, count - entryLimit))
        return start..<(start + entryLimit)
    }
}

extension StoragePaths {
    /// Application Support/player-session.json — сессия плеера для перезапуска (`PlayerSession`).
    public var playerSessionURL: URL { applicationSupport.appending(path: "player-session.json") }
}

/// Файл сессии: запись целиком и атомарно (временный файл → замена), чтение без падений. Нет файла — nil молча;
/// битый, чужой или старого формата — удаляется, строка в журнал отладки, nil.
public struct PlayerSessionFile: Sendable {
    public let url: URL
    private let log: @Sendable (String) -> Void

    public init(url: URL, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.url = url
        self.log = log
    }

    /// isCurrent — проверка формата после разбора (`PlayerSession.isValid`): нет — как битый.
    public func load<Payload: Decodable>(_ type: Payload.Type, isCurrent: (Payload) -> Bool = { _ in true })
        -> Payload? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            if (error as? CocoaError)?.code != .fileReadNoSuchFile {
                log("player session: не читается \(url.lastPathComponent): \(error)")
            }
            return nil
        }
        do {
            let payload = try Self.decoder.decode(Payload.self, from: data)
            guard isCurrent(payload) else {
                discard("старый формат или неверные данные")
                return nil
            }
            return payload
        } catch {
            discard("битый файл: \(error)")
            return nil
        }
    }

    public func save<Payload: Encodable>(_ payload: Payload) throws {
        let data = try Self.encoder.encode(payload)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    public func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    private func discard(_ reason: String) {
        remove()
        log("player session: \(reason) — файл удалён, плеер начинает пустым")
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// Пишет сессию вне главного потока, по порядку: кодирование и диск — на своей очереди. Несколько снимков, пока
/// запись занята, — пишется только последний. nil — сессии больше нет: файл удаляется.
public final class PlayerSessionWriter<Payload: Encodable & Sendable>: Sendable {
    private enum Pending: Sendable {
        case none
        case write(Payload)
        case remove
    }

    private struct State: Sendable {
        var pending: Pending = .none
        var scheduled = false
    }

    private let file: PlayerSessionFile
    private let log: @Sendable (String) -> Void
    private let queue = DispatchQueue(label: "plastinka.player-session", qos: .utility)
    private let state = Mutex(State())

    public init(file: PlayerSessionFile, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.file = file
        self.log = log
    }

    public func send(_ payload: Payload?) {
        let schedule = state.withLock { state -> Bool in
            state.pending = payload.map { .write($0) } ?? .remove
            defer { state.scheduled = true }
            return !state.scheduled
        }
        guard schedule else { return }
        queue.async { [self] in drain() }
    }

    /// Дождаться записи всего отправленного (выход из приложения: после него процесса уже не будет).
    public func wait() {
        queue.sync {}
    }

    private func drain() {
        let next = state.withLock { state -> Pending in
            defer {
                state.pending = .none
                state.scheduled = false
            }
            return state.pending
        }
        switch next {
        case .none:
            break
        case .write(let payload):
            do {
                try file.save(payload)
            } catch {
                log("player session: не записалась: \(error)")
            }
        case .remove:
            file.remove()
        }
    }
}

/// Когда писать снимок сессии: сразу — сменились текущий, очередь, игра/пауза, режимы, была перемотка; пока играет —
/// не чаще раза в `interval` (позиция). На паузе без перемен — ничего.
public struct PlayerSessionSchedule: Sendable {
    /// Всё, что пишется сразу (`PlayerEngine.sessionMark`).
    public struct Mark: Equatable, Sendable {
        public var current: UUID?
        public var count: Int
        public var last: UUID?
        public var stream: String?
        public var isPlaying: Bool
        public var isShuffled: Bool
        public var repeatMode: RepeatMode
        public var seeks: Int
        /// Сколько раз у трека очереди заменили звук («Скачать из другого источника…»): позиция могла стать 0:00.
        public var swaps: Int

        public init(current: UUID?, count: Int, last: UUID?, stream: String?, isPlaying: Bool, isShuffled: Bool,
                    repeatMode: RepeatMode, seeks: Int, swaps: Int = 0) {
            self.current = current
            self.count = count
            self.last = last
            self.stream = stream
            self.isPlaying = isPlaying
            self.isShuffled = isShuffled
            self.repeatMode = repeatMode
            self.seeks = seeks
            self.swaps = swaps
        }
    }

    public let interval: Duration
    private var last: Mark?
    private var savedAt: ContinuousClock.Instant?

    public init(interval: Duration = .seconds(5)) {
        self.interval = interval
    }

    /// Пора ли писать снимок с этой меткой сейчас. Да — запоминается как записанный.
    public mutating func isDue(_ mark: Mark, at now: ContinuousClock.Instant) -> Bool {
        let changed = mark != last
        let stale = mark.isPlaying && savedAt.map { now - $0 >= interval } ?? true
        guard changed || stale else { return false }
        last = mark
        savedAt = now
        return true
    }
}
