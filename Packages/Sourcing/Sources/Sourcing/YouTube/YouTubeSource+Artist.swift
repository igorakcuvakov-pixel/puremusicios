import Foundation

/// Исполнитель YouTube Music: канал целиком (с «Ещё») и поиск канала по имени.
extension YouTubeSource: ArtistSource {
    /// Канал + полные списки альбомов и синглов: «Ещё» запрашиваются параллельно. Сбой «Ещё» — ошибка страницы:
    /// урезанную дискографию за полную не выдаём.
    public func artist(browseID: String) async throws -> ArtistPage {
        let (page, albumsMore, singlesMore) = try await searcher.artistPage(browseID: browseID)
        let searcher = self.searcher
        let name = page.name
        @Sendable func full(_ more: ArtistMore?) async throws -> [AlbumRef]? {
            guard let more else { return nil }
            return try await searcher.discography(more, artist: name)
        }
        async let albums = full(albumsMore)
        async let singles = full(singlesMore)
        var result = page
        if let albums = try await albums { result.albums = albums }
        if let singles = try await singles { result.singles = singles }
        return result
    }

    /// Поиск «Исполнители» по имени; совпадение — нормализованное имя целиком. «A & B», «A, B» — ещё и по «A».
    public func findArtist(name: String) async throws -> SuggestedArtist? {
        let artists = try await searcher.artists(name)
        let wanted = AlbumMatching.normalized(name)
        if let exact = artists.first(where: { AlbumMatching.normalized($0.name) == wanted }) { return exact }
        let first = AlbumMatching.firstArtist(name)
        guard first != wanted else { return nil }
        return artists.first { AlbumMatching.normalized($0.name) == first }
    }
}

extension AlbumMatching {
    /// Первое имя из списка исполнителей («Radiohead & Thom Yorke» → «radiohead»), нормализованное.
    static func firstArtist(_ artist: String) -> String {
        var parts = [artist.lowercased()]
        for separator in artistSeparators {
            parts = parts.flatMap { $0.components(separatedBy: separator) }
        }
        return normalized(parts.first ?? artist)
    }
}
