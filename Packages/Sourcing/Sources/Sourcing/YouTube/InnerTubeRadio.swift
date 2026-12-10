import Foundation

/// «Волна» YouTube Music через InnerTube /youtubei/v1/next (WEB_REMIX), проверено curl 2026-12-06 (план 14):
/// - от трека — {videoId, playlistId: "RDAMVM"+videoId, params: "wAEB", флаги очереди}: в playlistPanelRenderer
///   50 строк playlistPanelVideoRenderer, первая — сам трек (selected), isInfinite: true;
/// - от плейлиста-волны (радио исполнителя RDEM…) — то же без videoId;
/// - следующая страница — {continuation} из nextRadioContinuationData: строки в
///   continuationContents.playlistPanelContinuation (около 70% повторяют прошлую — дубли убирает приложение).
/// Строки — `watchCandidate`, как у ссылки на видео. Фильтр слов запроса (план 06) радио не касается.
extension InnerTubeSearch {
    /// params радио веб-клиента (как у ytmusicapi get_watch_playlist(radio=True)).
    static let radioParams = "wAEB"

    /// Первая страница волны.
    public func radio(_ start: RadioStart) async throws -> RadioPage {
        try Self.parseRadio(try await send(Self.radioRequest(start, date: now())))
    }

    /// Следующая страница волны.
    public func radioMore(_ continuation: String) async throws -> RadioPage {
        try Self.parseRadio(try await send(Self.radioMoreRequest(continuation: continuation, date: now())))
    }

    /// Флаги очереди веб-клиента. Функция, а не static let: [String: Any] не Sendable (Swift 6).
    static func radioFlags() -> [String: Any] {
        ["isAudioOnly": true, "enablePersistentPlaylistPanel": true, "tunerSettingValue": "AUTOMIX_SETTING_NORMAL"]
    }

    static func radioRequest(_ start: RadioStart, date: Date) -> URLRequest {
        var body = radioFlags()
        body["params"] = radioParams
        switch start {
        case .video(let id):
            body["videoId"] = id
            body["playlistId"] = "RDAMVM" + id
        case .playlist(let id):
            body["playlistId"] = id
        }
        return post(nextEndpoint, body: body, date: date)
    }

    static func radioMoreRequest(continuation: String, date: Date) -> URLRequest {
        var body = radioFlags()
        body["continuation"] = continuation
        return post(nextEndpoint, body: body, date: date)
    }

    /// Строки волны по порядку, без повторов videoId. Следующая страница лежит в
    /// continuationContents.playlistPanelContinuation, первая — в playlistPanelRenderer. Строка в обёртке
    /// (playlistPanelVideoWrapperRenderer) — основная версия, без «другой»; строка с unplayableText пропускается.
    /// Очереди нет (видео недоступно) — пустая страница.
    static func parseRadio(_ data: Data) throws -> RadioPage {
        let root = try json(data)
        var panel = value(root, ["continuationContents", "playlistPanelContinuation"]) as? [String: Any]
        if panel == nil {
            var panels: [[String: Any]] = []
            collect("playlistPanelRenderer", in: root, into: &panels)
            panel = panels.first
        }
        guard let panel else { return RadioPage(tracks: [], continuation: nil) }
        var seen = Set<String>()
        var tracks: [Candidate] = []
        for item in panel["contents"] as? [[String: Any]] ?? [] {
            let row = item["playlistPanelVideoRenderer"] as? [String: Any]
                ?? value(item, ["playlistPanelVideoWrapperRenderer", "primaryRenderer", "playlistPanelVideoRenderer"])
                    as? [String: Any]
            guard let row, row["unplayableText"] == nil, let candidate = watchCandidate(row),
                  seen.insert(candidate.providerID).inserted else { continue }
            tracks.append(candidate)
        }
        let continuations = panel["continuations"] as? [[String: Any]] ?? []
        let next = continuations.lazy.compactMap { item in
            (value(item, ["nextRadioContinuationData", "continuation"])
                ?? value(item, ["nextContinuationData", "continuation"])) as? String
        }.first
        return RadioPage(tracks: tracks, continuation: next)
    }
}
