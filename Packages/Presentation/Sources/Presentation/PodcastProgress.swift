import Foundation
import Library

/// План 26: продолжение подкаста — что и когда записать по снимкам плеера. Позиция — каждые 10 с игры, на паузе,
/// при смене трека и уходе в фон (`flush`); доиграл (до конца ≤ 30 с) — «прослушано», позиция снимается.
/// Меньше 5 с от начала — не пишется (тапнул и передумал). Чистая логика: пишет `PodcastWriter`.
public struct PodcastProgress: Sendable {
    /// Плеер в один момент: подкаст, который сейчас текущий (nil — музыка, поток или ничего), позиция, длина,
    /// играет ли.
    public struct Snapshot: Equatable, Sendable {
        public var trackID: String?
        public var elapsed: Double
        public var duration: Double?
        public var isPlaying: Bool

        public init(trackID: String?, elapsed: Double, duration: Double?, isPlaying: Bool) {
            self.trackID = trackID
            self.elapsed = elapsed
            self.duration = duration
            self.isPlaying = isPlaying
        }
    }

    public enum Write: Equatable, Sendable {
        case position(trackID: String, seconds: Double)
        case played(trackID: String)
    }

    public static let saveInterval = 10.0
    public static let finishWindow = 30.0
    public static let minimumSeconds = 5.0

    private struct Tracked: Sendable {
        var id: String
        var elapsed: Double
        var duration: Double?
        var saved: Double?
        var wasPlaying = false
        var finished = false

        var nearEnd: Bool {
            guard let duration, duration > 0 else { return false }
            return elapsed >= duration - PodcastProgress.finishWindow
        }
    }

    private var current: Tracked?

    public init() {}

    public mutating func observe(_ snapshot: Snapshot) -> [Write] {
        var writes: [Write] = []
        if let old = current, old.id != snapshot.trackID {
            writes += settle(old)
            current = nil
        }
        guard let id = snapshot.trackID else { return writes }
        var tracked = current ?? Tracked(id: id, elapsed: snapshot.elapsed, duration: snapshot.duration)
        tracked.elapsed = snapshot.elapsed
        tracked.duration = snapshot.duration ?? tracked.duration
        if tracked.nearEnd {
            if !tracked.finished {
                writes.append(.played(trackID: id))
                tracked.finished = true
                tracked.saved = nil
            }
        } else {
            tracked.finished = false                 // перемотал назад или слушает заново
            let moved = tracked.saved.map { abs(snapshot.elapsed - $0) } ?? .infinity
            let due = snapshot.isPlaying ? moved >= Self.saveInterval : (tracked.wasPlaying && moved > 0.5)
            if due, snapshot.elapsed >= Self.minimumSeconds {
                writes.append(.position(trackID: id, seconds: snapshot.elapsed))
                tracked.saved = snapshot.elapsed
            }
        }
        tracked.wasPlaying = snapshot.isPlaying
        current = tracked
        return writes
    }

    /// Уход в фон или выход: дописать, где остановились.
    public mutating func flush() -> [Write] {
        guard var tracked = current else { return [] }
        let writes = settle(tracked)
        for write in writes {
            switch write {
            case .position(_, let seconds): tracked.saved = seconds
            case .played:
                tracked.finished = true
                tracked.saved = nil
            }
        }
        current = tracked
        return writes
    }

    /// Последнее слово о подкасте, который перестал быть текущим (или перед фоном).
    private func settle(_ tracked: Tracked) -> [Write] {
        if tracked.finished { return [] }
        if tracked.nearEnd { return [.played(trackID: tracked.id)] }
        guard tracked.elapsed >= Self.minimumSeconds else { return [] }
        if let saved = tracked.saved, abs(saved - tracked.elapsed) <= 0.5 { return [] }
        return [.position(trackID: tracked.id, seconds: tracked.elapsed)]
    }
}

/// Пишет продолжение подкастов по порядку и вне главного потока (как `JournalWriter`). Сбой — в лог отладки.
public final class PodcastWriter: Sendable {
    private let continuation: AsyncStream<PodcastProgress.Write>.Continuation

    public init(store: LibraryStore, now: @escaping @Sendable () -> Date = { Date() },
                log: @escaping @Sendable (String) -> Void) {
        let (stream, continuation) = AsyncStream.makeStream(of: PodcastProgress.Write.self)
        self.continuation = continuation
        Task.detached(priority: .utility) {
            for await write in stream {
                do {
                    switch write {
                    case .position(let id, let seconds): try store.savePodcastPosition(trackID: id, seconds: seconds,
                                                                                       at: now())
                    case .played(let id): try store.setPlayed(trackID: id, true, at: now())
                    }
                } catch {
                    log("podcast \(write) failed: \(String(reflecting: error))")
                }
            }
        }
    }

    public func send(_ writes: [PodcastProgress.Write]) {
        for write in writes { continuation.yield(write) }
    }

    deinit {
        continuation.finish()
    }
}
