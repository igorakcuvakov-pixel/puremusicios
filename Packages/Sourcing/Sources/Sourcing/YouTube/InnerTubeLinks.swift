import Foundation
import Core

/// Трек и альбом по ссылке через InnerTube (WEB_REMIX):
/// - видео — /youtubei/v1/next {videoId}: первая строка очереди (playlistPanelVideoRenderer) — само видео с названием,
///   «артист • альбом • год» (или «артист • просмотры • отметки» у клипа), длительностью и обложкой;
/// - альбомный плейлист (OLAK5uy_…) — /youtubei/v1/browse {browseId: "VL<плейлист>"}: у треков в колонке альбома
///   ссылка на альбом (MPREb_…). Отдельного поля «альбом плейлиста» в ответе нет (проверено curl 2026-12-06).
extension InnerTubeSearch {
    static let nextEndpoint = URL(string: "https://music.youtube.com/youtubei/v1/next?prettyPrint=false")!

    /// Трек по id видео; видео нет или недоступно → nil. Нет сети → URLError; не 2xx или не JSON → SourceError.searchFailed.
    public func track(videoID: String) async throws -> Candidate? {
        try Self.parseWatchTrack(try await send(Self.nextRequest(videoID: videoID, date: now())), videoID: videoID)
    }

    /// Альбом (MPREb_…) альбомного плейлиста; плейлиста нет или в нём нет альбома → nil.
    public func albumBrowseID(playlistID: String) async throws -> String? {
        try Self.parsePlaylistAlbum(try await send(Self.browseRequest(browseID: "VL" + playlistID, date: now())))
    }

    static func nextRequest(videoID: String, date: Date) -> URLRequest {
        post(nextEndpoint, body: ["videoId": videoID], date: date)
    }

    /// Строка очереди с этим videoId → кандидат (`watchCandidate`).
    static func parseWatchTrack(_ data: Data, videoID: String) throws -> Candidate? {
        var rows: [[String: Any]] = []
        collect("playlistPanelVideoRenderer", in: try json(data), into: &rows)
        return rows.first(where: { $0["videoId"] as? String == videoID }).flatMap(watchCandidate)
    }

    /// Строка очереди (playlistPanelVideoRenderer) → кандидат; без videoId или названия — nil. Артист — группа со
    /// ссылкой на канал (UC…), иначе первая; альбом — группа со ссылкой MPRE…; длительность — lengthText; обложка —
    /// крупнейшая (lh3 → 544 px). Общая для ссылки на видео и радио (план 14).
    static func watchCandidate(_ row: [String: Any]) -> Candidate? {
        guard let videoID = row["videoId"] as? String, let title = runsText(row["title"]) else { return nil }
        let groups = detailGroups(value(row, ["longBylineText", "runs"]) as? [[String: Any]] ?? [])
        let artistGroup = groups.first { group in group.contains { browseID(in: $0)?.hasPrefix("UC") == true } }
            ?? groups.first
        let albumGroup = groups.first { group in group.contains { browseID(in: $0)?.hasPrefix("MPRE") == true } }
        let albumID = albumGroup?.lazy.compactMap { browseID(in: $0) }.first { $0.hasPrefix("MPRE") }
        let thumbnails = value(row, ["thumbnail", "thumbnails"]) as? [[String: Any]]
        return Candidate(provider: .youtube, providerID: videoID, title: title, artist: artistGroup.flatMap { text($0) },
                         album: albumGroup.flatMap { text($0) },
                         durationSeconds: runsText(row["lengthText"]).flatMap(parseDuration),
                         thumbnailURL: (thumbnails?.last?["url"] as? String).flatMap(upgradeThumbnail),
                         albumBrowseID: albumID, artists: artistCredits(artistGroup ?? []))
    }

    /// Альбом большинства треков плейлиста (ссылка MPRE… в их колонках); при равенстве — первый встреченный.
    static func parsePlaylistAlbum(_ data: Data) throws -> String? {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for item in listItems(in: try json(data)) {
            let ids = flexColumns(item).dropFirst().flatMap { $0 }.compactMap { browseID(in: $0) }
            guard let album = ids.first(where: { $0.hasPrefix("MPRE") }) else { continue }
            if counts[album] == nil { order.append(album) }
            counts[album, default: 0] += 1
        }
        var best: String?
        for album in order where counts[album, default: 0] > best.map({ counts[$0, default: 0] }) ?? 0 {
            best = album
        }
        return best
    }
}
