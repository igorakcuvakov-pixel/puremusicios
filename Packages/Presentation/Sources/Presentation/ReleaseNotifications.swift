import Foundation
import Library

/// План 20: о чём и как сообщить уведомлением после проверки. Только релизы, найденные НОВЫМИ: затравка первой
/// проверки и старое рождаются «уведомлёнными», показанное второй раз не показывается (флаг в базе).
public enum ReleaseNotifications {
    /// Куда ведёт тап.
    public enum Target: Equatable, Sendable {
        /// Один релиз — его страница альбома.
        case release(ShelfRelease)
        /// Несколько — Главная у «Новых релизов».
        case shelf
    }

    public struct Note: Equatable, Sendable {
        public var title: String
        public var body: String
        /// Какие релизы помечать уведомлёнными после показа.
        public var releaseIDs: [String]
        public var target: Target
        /// Обложка-вложение (у одного релиза).
        public var coverURL: URL?
    }

    /// Не сообщать о найденном раньше этого окна: включили уведомления позже — старым не засыпаем.
    public static let window: TimeInterval = 3 * 24 * 3600

    /// Уведомление по полке после проверки; nil — сообщать не о чем.
    public static func note(for shelf: [ShelfRelease], now: Date) -> Note? {
        let fresh = shelf.filter { !$0.notified && !$0.opened && now.timeIntervalSince($0.firstSeenAt) <= window }
        guard let first = fresh.first else { return nil }
        if fresh.count == 1 {
            return Note(title: "Новый релиз: \(first.artist) — \(first.title)",
                        body: ReleaseCaption.text(kind: first.kind, date: first.releaseDate, year: first.year),
                        releaseIDs: [first.browseID], target: .release(first), coverURL: first.thumbnailURL)
        }
        var artists: [String] = []
        for release in fresh where !artists.contains(release.artist) { artists.append(release.artist) }
        let names = artists.prefix(3).joined(separator: ", ") + (artists.count > 3 ? "…" : "")
        let titles = fresh.prefix(3).map(\.title).joined(separator: ", ")
        let rest = fresh.count > 3 ? " и ещё \(fresh.count - 3)" : ""
        return Note(title: "\(count(fresh.count)): \(names)", body: titles + rest,
                    releaseIDs: fresh.map(\.browseID), target: .shelf, coverURL: nil)
    }

    /// «3 новых релиза», «5 новых релизов», «21 новый релиз».
    static func count(_ n: Int) -> String {
        switch (n % 10, n % 100) {
        case (_, 11...14): "\(n) новых релизов"
        case (1, _): "\(n) новый релиз"
        case (2...4, _): "\(n) новых релиза"
        default: "\(n) новых релизов"
        }
    }
}

/// Когда просить iOS о следующей фоновой проверке (`BGAppRefreshTask` «plastinka.releases»).
public enum RefreshSchedule {
    /// Раньше этого iOS всё равно не разбудит; и батарею бережём.
    public static let minimumDelay: TimeInterval = 15 * 60

    /// nil — никого не отслеживаем, планировать нечего. Иначе — когда первый исполнитель станет «пора проверять»
    /// (6 часов с его проверки; непроверенный — сразу), но не раньше чем через 15 минут.
    public static func next(after now: Date, followed: [FollowedArtist]) -> Date? {
        guard !followed.isEmpty else { return nil }
        let due = followed.map { $0.checkedAt.map { $0.addingTimeInterval(FollowModel.recheckInterval) } ?? now }.min()!
        return max(due, now.addingTimeInterval(minimumDelay))
    }
}
