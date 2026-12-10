import Foundation
import GRDB
import Core

/// Позиция и «прослушано» подкаста (план 26). Отдельно от `LibraryTrack`: запись позиции раз в 10 с будит только
/// наблюдение подкастов, а не всю библиотеку.
public struct PodcastState: Equatable, Sendable {
    public var trackID: String
    /// Где продолжить, с; nil — с начала.
    public var resumeSeconds: Double?
    /// Когда записана позиция: «Продолжить» — самый свежий незаконченный.
    public var resumeAt: Date?
    public var played: Bool

    public init(trackID: String, resumeSeconds: Double?, resumeAt: Date?, played: Bool) {
        self.trackID = trackID
        self.resumeSeconds = resumeSeconds
        self.resumeAt = resumeAt
        self.played = played
    }
}

/// План 26: вид записи (музыка / подкаст), продолжение и «прослушано».
extension LibraryStore {
    /// «Перевести в подкасты» / «Вернуть в музыку»: выбор пользователя, липкий — авто-правило его больше не трогает.
    public func setKind(trackID: String, _ kind: TrackKind) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE track SET kind = ?, kind_manual = 1 WHERE id = ?",
                           arguments: [kind.rawValue, trackID])
            guard db.changesCount > 0 else { throw LibraryError.trackNotFound(trackID) }
        }
    }

    /// Вид по авто-правилу: ручной выбор не трогается. true — вид изменился.
    @discardableResult
    public func applyAutoKind(trackID: String, _ kind: TrackKind) throws -> Bool {
        try db.write { db in
            try db.execute(sql: "UPDATE track SET kind = ? WHERE id = ? AND kind_manual = 0 AND kind != ?",
                           arguments: [kind.rawValue, trackID, kind.rawValue])
            return db.changesCount > 0
        }
    }

    /// Вид трека; нет такого — nil.
    public func trackKind(id: String) throws -> TrackKind? {
        try db.read { db in
            try String.fetchOne(db, sql: "SELECT kind FROM track WHERE id = ?", arguments: [id]).map { Self.kind($0) }
        }
    }

    /// Где продолжить. Слушает дальше — значит, снова не «прослушано».
    public func savePodcastPosition(trackID: String, seconds: Double, at date: Date = .now) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE track SET resume_seconds = ?, resume_at = ?, played = 0 WHERE id = ?",
                           arguments: [max(0, seconds), date.timeIntervalSince1970, trackID])
        }
    }

    /// «Отметить прослушанным» (и доиграл до конца) / «непрослушанным»: позиция снимается — дальше с начала.
    public func setPlayed(trackID: String, _ played: Bool, at date: Date = .now) throws {
        try db.write { db in
            try db.execute(sql: """
                UPDATE track SET played = ?, resume_seconds = NULL, resume_at = ? WHERE id = ?
                """, arguments: [played ? 1 : 0, date.timeIntervalSince1970, trackID])
            guard db.changesCount > 0 else { throw LibraryError.trackNotFound(trackID) }
        }
    }

    /// Состояние подкастов библиотеки по id трека.
    public func podcastStates() throws -> [String: PodcastState] {
        try db.read { db in try Self.fetchPodcastStates(db) }
    }

    /// Поток состояний подкастов: сразу текущее, потом после каждой транзакции, которая его меняет.
    public func observePodcastStates() -> AsyncThrowingStream<[String: PodcastState], Error> {
        let db = self.db
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let observation = ValueObservation.tracking { db in try LibraryStore.fetchPodcastStates(db) }
                    for try await states in observation.values(in: db) {
                        continuation.yield(states)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func fetchPodcastStates(_ db: Database) throws -> [String: PodcastState] {
        var states: [String: PodcastState] = [:]
        for row in try Row.fetchAll(db, sql: """
            SELECT id, resume_seconds, resume_at, played FROM track WHERE kind = 'podcast'
            """) {
            let id: String = row["id"]
            let at: Double? = row["resume_at"]
            states[id] = PodcastState(trackID: id, resumeSeconds: row["resume_seconds"],
                                      resumeAt: at.map(Date.init(timeIntervalSince1970:)),
                                      played: (row["played"] as Int?) == 1)
        }
        return states
    }
}
