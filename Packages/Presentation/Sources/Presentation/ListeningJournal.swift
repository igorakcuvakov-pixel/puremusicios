import Foundation
import Library

/// Что звучит, глазами журнала: одно место очереди (или поток прослушки) — одно прослушивание.
public struct JournalItem: Equatable, Sendable {
    /// Место в очереди (slot) или id потока прослушки: тот же трек, поставленный дважды, — два прослушивания.
    public var instance: String
    public var trackID: String?
    public var streamID: String?
    public var title: String
    public var artist: String?
    public var album: String?
    public var artworkURL: URL?
    public var durationSeconds: Double?
    public var source: PlaySource
    /// План 12: переход по битам отдаёт место следующему на этой секунде (раньше конца файла); nil — играет до конца.
    /// В базу не пишется: сдвигает «доиграл до конца» и решает «ушёл переходом» (план 21).
    public var endSeconds: Double?
    /// План 21: откуда начато (экран, радио, волна); nil — не понять.
    public var context: PlayContext?
    /// План 21: выход звука сейчас; в базу — тот, что был в начале.
    public var route: ListeningRoute?

    public init(instance: String, trackID: String?, streamID: String?, title: String, artist: String?, album: String?,
                artworkURL: URL?, durationSeconds: Double?, source: PlaySource, endSeconds: Double? = nil,
                context: PlayContext? = nil, route: ListeningRoute? = nil) {
        self.instance = instance
        self.trackID = trackID
        self.streamID = streamID
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkURL = artworkURL
        self.durationSeconds = durationSeconds
        self.source = source
        self.endSeconds = endSeconds
        self.context = context
        self.route = route
    }
}

/// Плеер в один момент: что текущее, играет ли, позиция (с), — то, что приложение видит в `PlayerEngine`.
public struct JournalSnapshot: Equatable, Sendable {
    public var item: JournalItem?
    public var isPlaying: Bool
    public var elapsed: Double

    public init(item: JournalItem?, isPlaying: Bool, elapsed: Double) {
        self.item = item
        self.isPlaying = isPlaying
        self.elapsed = elapsed
    }
}

/// Запись в журнал (`LibraryStore.beginPlay` / `updatePlay` / `recordStatEvent`): пишет `JournalWriter` вне главного
/// потока, по порядку.
public enum JournalWrite: Equatable, Sendable {
    case begin(PlayStart)
    case update(PlayProgress)
    /// План 21: поиск начат, сохранение готово.
    case event(StatEvent)
}

/// Журнал прослушиваний (план 03, G9) по событиям плеера, которые видит приложение, — не из звукового потока.
/// Прослушивание начинается, когда позиция пошла (сбой до звука — не прослушивание), и пишется сразу; конец —
/// смена места очереди, повтор того же с начала, пустой плеер или пауза дольше 30 мин.
///
/// `end_reason` (§4.4 спеки): прослушано ≥ 90 % или доиграло до конца само → `finished`; иначе перебивал звонок или
/// Siri → `interrupted`; иначе перешёл к другому → `skipped`, остановилось → `stopped`. Прослушано — время, пока
/// играло: перемотка (скачок позиции) не в счёт.
///
/// План 21: ещё перемотки (скачок вперёд больше тика или назад больше `seekBack`), позиция в конце (у пропуска — где
/// пропустил), переход по битам (кончился у точки ухода, и следом заиграло другое), контекст, выход и смещение пояса
/// в начале.
@MainActor
public final class ListeningJournal {
    public static let finishedRatio = 0.9
    /// Позиция так близко к концу — трек доиграл сам (тик позиции — 0,5 с).
    public static let endSlack = 3.0
    /// Скачок позиции больше этого — перемотка, а не прослушанное.
    public static let maxTick = 2.5
    /// План 21: позиция назад больше чем на столько — перемотка назад (меньше — дрожание позиции).
    public static let seekBack = 1.0
    /// Пауза дольше — прослушивание закончено (`stopped`), продолжение — новое.
    public static let longPause: TimeInterval = 30 * 60
    /// Промежуточная запись прослушанного: убитое приложение теряет не больше этого.
    public static let flushEvery = 30.0

    private struct Session {
        var id: String
        var item: JournalItem
        var played: Double
        var position: Double
        var interrupted = false
        var pausedAt: Date?
        var flushedPlayed: Double = 0
        /// План 21: перемотки за это прослушивание.
        var seeks = 0
    }

    private var session: Session?
    private var wasPlaying = false
    private let write: (JournalWrite) -> Void
    private let now: () -> Date
    private let newID: () -> String
    private let timeZone: () -> TimeZone

    public init(write: @escaping (JournalWrite) -> Void, now: @escaping () -> Date = { .now },
                newID: @escaping () -> String = { UUID().uuidString.lowercased() },
                timeZone: @escaping () -> TimeZone = { .current }) {
        self.write = write
        self.now = now
        self.newID = newID
        self.timeZone = timeZone
    }

    /// Новое состояние плеера (каждый тик позиции, пауза, смена трека).
    public func observe(_ snapshot: JournalSnapshot) {
        let at = now()
        if let open = session, let paused = open.pausedAt, at.timeIntervalSince(paused) >= Self.longPause,
           snapshot.isPlaying || snapshot.item?.instance != open.item.instance {
            close(open, reason: provisionalReason(open))         // долгая пауза: то прослушивание кончилось тогда
            session = nil
        }
        if var open = session {
            let same = snapshot.item?.instance == open.item.instance
            // Повтор того же места: позиция у конца, потом снова у начала.
            let restarted = same && reachedEnd(open) && snapshot.elapsed < Self.endSlack
            if !same || restarted {
                let next = restarted ? open.item : snapshot.item
                close(open, reason: endReason(open, next: next), next: next)
                session = nil
            } else {
                if let item = snapshot.item {
                    open.item.durationSeconds = item.durationSeconds ?? open.item.durationSeconds
                    open.item.endSeconds = item.endSeconds          // план 12: переход снят — снова nil
                }
                let delta = snapshot.elapsed - open.position
                if (snapshot.isPlaying || wasPlaying), delta > 0, delta <= Self.maxTick { open.played += delta }
                if delta > Self.maxTick || delta < -Self.seekBack { open.seeks += 1 }         // план 21
                open.position = snapshot.elapsed
                if !snapshot.isPlaying {
                    if open.pausedAt == nil {
                        open.pausedAt = at
                        flush(&open)                              // пауза — записать прослушанное
                    }
                } else {
                    open.pausedAt = nil
                    if open.played - open.flushedPlayed >= Self.flushEvery { flush(&open) }
                }
                session = open
            }
        }
        if session == nil, let item = snapshot.item, snapshot.isPlaying, snapshot.elapsed > 0 {
            begin(item, at: at, position: snapshot.elapsed)
        }
        wasPlaying = snapshot.isPlaying
    }

    /// План 21: событие статистики (поиск начат, сохранение готово) — в ту же очередь записей, по порядку.
    public func record(_ event: StatEvent) {
        write(.event(event))
    }

    /// Звонок или Siri перебили (или отключился выход звука): если дальше не дослушает — `interrupted`.
    public func interrupted() {
        guard var open = session else { return }
        open.interrupted = true
        flush(&open)
        session = open
    }

    // MARK: - Внутри

    private func begin(_ item: JournalItem, at: Date, position: Double) {
        let id = newID()
        // Первый тик позиции после начала — уже прослушанное; продолжение после долгой паузы — нет.
        let played = position <= Self.maxTick ? position : 0
        session = Session(id: id, item: item, played: played, position: position)
        write(.begin(PlayStart(id: id, trackID: item.trackID, streamID: item.streamID, title: item.title,
                               artist: item.artist, album: item.album, artworkURL: item.artworkURL,
                               durationSeconds: item.durationSeconds, startedAt: at, source: item.source,
                               context: item.context, route: item.route,
                               utcOffset: timeZone().secondsFromGMT(for: at))))
    }

    private func flush(_ open: inout Session) {
        open.flushedPlayed = open.played
        write(.update(progress(open, reason: provisionalReason(open), beatTransition: false)))
    }

    /// next — что заиграло следом (nil — ничего; то же место — повтор).
    private func close(_ open: Session, reason: PlayEndReason, next: JournalItem? = nil) {
        // План 21: переход по битам — стоял переход, позиция у точки ухода, и место заняло другое.
        let handedOff = open.item.endSeconds != nil && reachedEnd(open)
            && next.map { $0.instance != open.item.instance } == true
        write(.update(progress(open, reason: reason, beatTransition: handedOff)))
    }

    private func progress(_ open: Session, reason: PlayEndReason, beatTransition: Bool) -> PlayProgress {
        PlayProgress(id: open.id, playedSeconds: open.played, endReason: reason, endPosition: open.position,
                     seekCount: open.seeks, beatTransition: beatTransition)
    }

    /// Дослушано: ≥ 90 % длительности или позиция у самого конца (доиграло само).
    private func completed(_ open: Session) -> Bool {
        guard let duration = open.item.durationSeconds, duration > 0 else { return false }
        return open.played >= Self.finishedRatio * duration || reachedEnd(open)
    }

    /// Позиция у конца: у файла или, при переходе по битам, у точки ухода (план 12).
    private func reachedEnd(_ open: Session) -> Bool {
        guard let duration = open.item.durationSeconds, duration > 0 else { return false }
        return open.position >= min(duration, open.item.endSeconds ?? duration) - Self.endSlack
    }

    /// Причина, если больше ничего не случится (пауза, перебили, приложение убьют).
    private func provisionalReason(_ open: Session) -> PlayEndReason {
        if completed(open) { return .finished }
        return open.interrupted ? .interrupted : .stopped
    }

    /// Причина при смене: next — что заиграло следом (nil — ничего).
    private func endReason(_ open: Session, next: JournalItem?) -> PlayEndReason {
        if completed(open) { return .finished }
        if open.interrupted { return .interrupted }
        return next == nil ? .stopped : .skipped
    }
}

/// Пишет журнал по порядку и вне главного потока: одна очередь записей, одна задача. Сбой записи — в лог отладки:
/// журнал не мешает слушать.
public final class JournalWriter: Sendable {
    private let continuation: AsyncStream<JournalWrite>.Continuation

    public init(store: LibraryStore, log: @escaping @Sendable (String) -> Void) {
        let (stream, continuation) = AsyncStream.makeStream(of: JournalWrite.self)
        self.continuation = continuation
        Task.detached(priority: .utility) {
            for await write in stream {
                do {
                    switch write {
                    case .begin(let play): try store.beginPlay(play)
                    case .update(let progress): try store.updatePlay(progress)
                    case .event(let event): try store.recordStatEvent(event)
                    }
                } catch {
                    log("journal \(write) failed: \(String(reflecting: error))")
                }
            }
        }
    }

    public func send(_ write: JournalWrite) {
        continuation.yield(write)
    }

    deinit {
        continuation.finish()
    }
}
