import Foundation
import Core

/// Видео для группы «Видео» под песнями (`SearchModel`).
public protocol VideoSearching: Sendable {
    /// Видео к запросу; выключены — пусто без сети. Не успел или упал — ошибка: песни от неё не страдают.
    func videos(_ query: String) async throws -> [Candidate]
}

/// Группа «Видео» (решение пользователя 2026-12-06: «А, да, нужно»): обычные видео YouTube — концерты, каверы,
/// редкие записи, которых нет в каталоге YouTube Music. Своя группа под песнями, не вперемешку.
/// - ищется, только пока включены YouTube Music и «Видео YouTube» (`SourcePreferences.showsVideos`); текст-ссылка
///   (Bandcamp) — не запрос для видео;
/// - срок — как у дополнительных источников (3 с): песни видео не ждут, а видео не ждут дольше;
/// - каждое найденное видео — в `book` с одним предложением YouTube: сохраняется и играет ровно это видео, без тихой
///   подмены другим источником (`SourcePicker` строку из книги у других не ищет). Строку песен с тем же id не трогаем;
/// - строки группы — `rows(_:below:)`; пре-резолв — только `isPrefetchable`.
public struct VideoSearch: VideoSearching {
    /// Строк в группе не больше.
    public static let limit = 10
    /// Длиннее — альбом целиком, концерт или микс: показываем, но не пре-резолвим.
    public static let longSeconds = 15 * 60

    let search: @Sendable (String) async throws -> [Candidate]
    let preferences: SourcePreferencesBox
    let book: OfferBook
    let deadline: Double

    public init(youtube: YouTubeSource, preferences: SourcePreferencesBox, book: OfferBook,
                deadline: Double = MultiSourceSearch.defaultExtraDeadline) {
        self.init(search: { try await youtube.videos($0) }, preferences: preferences, book: book, deadline: deadline)
    }

    init(search: @escaping @Sendable (String) async throws -> [Candidate], preferences: SourcePreferencesBox,
         book: OfferBook, deadline: Double = MultiSourceSearch.defaultExtraDeadline) {
        self.search = search
        self.preferences = preferences
        self.book = book
        self.deadline = deadline
    }

    public func videos(_ query: String) async throws -> [Candidate] {
        guard preferences.current.showsVideos, !Self.isLink(query) else { return [] }
        let search = self.search
        let found = try await Deadline.run(seconds: deadline) { try await search(query) }
        let book = self.book
        book.record(found.filter { book.offers(for: $0.id) == nil }
            .map { MergedTrack(display: $0, offers: [YouTubeOffers.offer($0)]) })
        return found
    }

    /// Строки группы: без видео, которые уже есть строкой песен (тот же id или тот же трек по `TrackMatcher`:
    /// название, артист, ±4 с), без повторов, не больше `limit`. «Creep (Live at Pinkpop 1996)» при песне «Creep»
    /// остаётся: название другое.
    public static func rows(_ videos: [Candidate], below songs: [Candidate]) -> [Candidate] {
        var seen = Set(songs.map(\.id))
        var rows: [Candidate] = []
        for video in videos where seen.insert(video.id).inserted {
            guard !songs.contains(where: { TrackMatcher.isSameTrack($0, video) }) else { continue }
            rows.append(video)
            if rows.count == limit { break }
        }
        return rows
    }

    /// Пре-резолвить можно: длительность известна и не длиннее `longSeconds`.
    public static func isPrefetchable(_ video: Candidate) -> Bool {
        guard let seconds = video.durationSeconds else { return false }
        return seconds <= longSeconds
    }

    /// Текст-ссылка — не запрос для видео.
    static func isLink(_ query: String) -> Bool {
        query.hasPrefix("http://") || query.hasPrefix("https://")
    }
}
