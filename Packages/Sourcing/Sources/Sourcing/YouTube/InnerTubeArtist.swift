import Foundation
import Core

/// Исполнители YouTube Music через InnerTube: канал (/browse UC…), дискография по «Ещё» (/browse MPAD… с params),
/// поиск с фильтром «Исполнители».
extension InnerTubeSearch {
    /// Фильтр «Исполнители» (как в ytmusicapi: "EgWKAQ" + "Ig" + "AWoKEAMQBBAJEAoQBQ%3D%3D").
    static let artistsParams = "EgWKAQIgAWoKEAMQBBAJEAoQBQ%3D%3D"

    /// Страница канала и кнопки «Ещё» у альбомов и синглов (nil — карусель и так полная).
    public func artistPage(browseID: String) async throws -> (page: ArtistPage, albumsMore: ArtistMore?,
                                                              singlesMore: ArtistMore?) {
        try Self.parseArtist(try await send(Self.browseRequest(browseID: browseID, date: now())), browseID: browseID)
    }

    /// Полный список релизов по «Ещё».
    public func discography(_ more: ArtistMore, artist: String) async throws -> [AlbumRef] {
        try Self.parseDiscography(try await send(Self.discographyRequest(more, date: now())), artist: artist)
    }

    /// Исполнители по запросу, в порядке ответа.
    public func artists(_ query: String) async throws -> [SuggestedArtist] {
        try Self.parseArtists(try await send(Self.artistsRequest(query: query, date: now())))
    }

    static func discographyRequest(_ more: ArtistMore, date: Date) -> URLRequest {
        post(browseEndpoint, body: ["browseId": more.browseID, "params": more.params], date: date)
    }

    static func artistsRequest(query: String, date: Date) -> URLRequest {
        post(endpoint, body: ["query": query, "params": artistsParams], date: date)
    }

    /// Шапка musicImmersiveHeaderRenderer (у исполнителей без баннера — musicVisualHeaderRenderer): имя, аудитория,
    /// фото. «Популярное» — строки первой musicShelfRenderer (с прослушиваниями, если строка их называет). Карусели «Альбомы» и «Синглы…» (hl=ru, заголовок
    /// мы задаём сами) — релизы MPRE…; «Видео», «Похожие исполнители» и прочее не трогаем.
    static func parseArtist(_ data: Data, browseID: String) throws -> (page: ArtistPage, albumsMore: ArtistMore?,
                                                                      singlesMore: ArtistMore?) {
        let root = try json(data)
        var headers: [[String: Any]] = []
        collect("musicImmersiveHeaderRenderer", in: root, into: &headers)
        collect("musicVisualHeaderRenderer", in: root, into: &headers)
        guard let header = headers.first, let name = runsText(header["title"]) else {
            throw SourceError.searchFailed("в ответе нет исполнителя")
        }
        let audience = runsText(header["monthlyListenerCount"])
            ?? runsText(value(header, ["subscriptionButton", "subscribeButtonRenderer", "longSubscriberCountText"]))
        let photos = value(header, ["thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails"]) as? [[String: Any]]
        var page = ArtistPage(browseID: browseID, name: name, audience: audience,
                              photoURL: (photos?.last?["url"] as? String).flatMap { URL(string: $0) },
                              topTracks: [], albums: [], singles: [])
        // «Радио» шапки (startRadioButton): плейлист-волна исполнителя (RDEM…), как `radioId` у ytmusicapi.
        // Живым запросом путь не проверен (план 14, решение 2) — берём и watchPlaylistEndpoint, и watchEndpoint.
        let radioButton = value(header, ["startRadioButton", "buttonRenderer", "navigationEndpoint"])
        page.radioPlaylistID = (value(radioButton, ["watchPlaylistEndpoint", "playlistId"])
            ?? value(radioButton, ["watchEndpoint", "playlistId"])) as? String

        var shelves: [[String: Any]] = []
        collect("musicShelfRenderer", in: root, into: &shelves)
        for item in shelves.first.map(listItems) ?? [] {
            guard let candidate = topTrack(item) else { continue }
            page.topTracks.append(candidate)
            page.topPlays[candidate.id] = plays(in: flexColumns(item).dropFirst())
        }

        var albumsMore: ArtistMore?
        var singlesMore: ArtistMore?
        var carousels: [[String: Any]] = []
        collect("musicCarouselShelfRenderer", in: root, into: &carousels)
        for carousel in carousels {
            let basic = value(carousel, ["header", "musicCarouselShelfBasicHeaderRenderer"])
            let title = runsText(value(basic, ["title"]))?.lowercased() ?? ""
            let releases = (carousel["contents"] as? [[String: Any]] ?? []).compactMap {
                ($0["musicTwoRowItemRenderer"] as? [String: Any]).flatMap { release($0, artist: name) }
            }
            let more = moreButton(basic)
            if title.hasPrefix("альбомы") || title.hasPrefix("albums") {
                page.albums = releases
                albumsMore = more
            } else if title.hasPrefix("синглы") || title.hasPrefix("singles") {
                page.singles = releases
                singlesMore = more
            }
        }
        return (page, albumsMore, singlesMore)
    }

    /// «Ещё» у карусели: кнопка moreContentButton или ссылка заголовка — только дискография (MPAD…).
    static func moreButton(_ header: Any?) -> ArtistMore? {
        let endpoints = [value(header, ["moreContentButton", "buttonRenderer", "navigationEndpoint", "browseEndpoint"]),
                         value((value(header, ["title", "runs"]) as? [[String: Any]])?.first,
                               ["navigationEndpoint", "browseEndpoint"])]
        for endpoint in endpoints {
            if let id = value(endpoint, ["browseId"]) as? String, id.hasPrefix("MPAD"),
               let params = value(endpoint, ["params"]) as? String {
                return ArtistMore(browseID: id, params: params)
            }
        }
        return nil
    }

    /// Плитка релиза (карусель или дискография): ссылка MPRE…, название, «Сингл • 2021» / «2021» / «Альбом • 2021»,
    /// обложка 544 px. Исполнитель — хозяин канала.
    static func release(_ item: [String: Any], artist: String) -> AlbumRef? {
        guard let browseID = value(item, ["navigationEndpoint", "browseEndpoint", "browseId"]) as? String
                ?? value((value(item, ["title", "runs"]) as? [[String: Any]])?.first,
                         ["navigationEndpoint", "browseEndpoint", "browseId"]) as? String,
              browseID.hasPrefix("MPRE"), let title = runsText(item["title"]) else { return nil }
        let info = parseRelease(value(item, ["subtitle", "runs"]) as? [[String: Any]] ?? [])
        let thumbnails = value(item, ["thumbnailRenderer", "musicThumbnailRenderer", "thumbnail", "thumbnails"])
            as? [[String: Any]]
        return AlbumRef(browseID: browseID, title: title, artist: artist, year: info.year, kind: info.kind,
                        thumbnailURL: (thumbnails?.last?["url"] as? String).flatMap(upgradeThumbnail))
    }

    /// Строка «Популярного». Колонки: название; исполнитель (ссылка UC…); прослушивания; альбом (ссылка MPRE…).
    static func topTrack(_ item: [String: Any]) -> Candidate? {
        let columns = flexColumns(item)
        guard let title = text(columns.first), let videoID = videoID(in: item) else { return nil }
        let rest = columns.dropFirst()
        let artist = rest.first { runs in runs.contains { browseID(in: $0)?.hasPrefix("UC") == true } }
        let album = rest.first { runs in runs.contains { browseID(in: $0)?.hasPrefix("MPRE") == true } }
        return Candidate(provider: .youtube, providerID: videoID, title: title, artist: text(artist),
                         album: text(album), durationSeconds: nil, thumbnailURL: thumbnail(in: item),
                         albumBrowseID: album?.lazy.compactMap { browseID(in: $0) }.first,
                         artists: artistCredits(artist ?? []))
    }

    /// Страница «Ещё»: все плитки релизов по порядку.
    static func parseDiscography(_ data: Data, artist: String) throws -> [AlbumRef] {
        var items: [[String: Any]] = []
        collect("musicTwoRowItemRenderer", in: try json(data), into: &items)
        return items.compactMap { release($0, artist: artist) }
    }

    /// Строки поиска «Исполнители»: имя — первая колонка, канал — ссылка строки (UC…).
    static func parseArtists(_ data: Data) throws -> [SuggestedArtist] {
        try listItems(in: json(data)).compactMap(suggestedArtist)
    }
}
