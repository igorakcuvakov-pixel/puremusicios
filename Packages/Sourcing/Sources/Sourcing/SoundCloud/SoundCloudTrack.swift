import Foundation
import Core

/// Вариант звука трека SoundCloud (`media.transcodings[]`): что за поток и где взять на него ссылку.
public struct SoundCloudTranscoding: Equatable, Sendable {
    /// `https://api-v2.soundcloud.com/media/soundcloud:tracks:<id>/<uuid>/stream/<hls|progressive>` — ссылку на сам
    /// поток отдаёт GET с `client_id` и `track_authorization`.
    public var url: URL
    /// «aac_160k», «aac_96k», «mp3_1_0», «opus_0_0», «abr_sq».
    public var preset: String
    /// «hls», «progressive»; зашифрованные — «encrypted-hls», «ctr-encrypted-hls», «cbc-encrypted-hls».
    public var protocolName: String
    /// «audio/mp4; codecs="mp4a.40.2"», «audio/mpeg», «audio/ogg; codecs="opus"», «audio/mpegurl».
    public var mimeType: String
    /// Отрывок (SNIP): такой вариант не берётся никогда.
    public var snipped: Bool

    public init(url: URL, preset: String, protocolName: String, mimeType: String, snipped: Bool) {
        self.url = url
        self.preset = preset
        self.protocolName = protocolName
        self.mimeType = mimeType
        self.snipped = snipped
    }
}

/// Трек SoundCloud из веб-API v2 (поиск, карточка): только то, что нужно строке, выбору варианта и сверке.
public struct SoundCloudTrack: Equatable, Sendable {
    public var id: String
    public var title: String
    /// Кто залил (`user.username`).
    public var uploader: String?
    /// `publisher_metadata.artist` — у загрузок лейблов и дистрибьюторов.
    public var publisherArtist: String?
    public var album: String?
    /// Сколько играет поток (у SNIP — 30 000).
    public var durationMs: Int
    /// Длительность трека целиком.
    public var fullDurationMs: Int
    /// «ALLOW», «MONETIZE», «SNIP» (целиком — по подписке Go+), «BLOCK» (закрыт для страны).
    public var policy: String?
    public var streamable: Bool
    /// `artwork_url` как есть (…-large.jpg, 100×100); nil — обложки нет.
    public var artworkURL: URL?
    /// `user.avatar_url` — им SoundCloud показывает трек без обложки.
    public var avatarURL: URL?
    /// Путь страницы трека: «daft-punk-id/daft-punk-one-more-time».
    public var permalinkPath: String?
    public var trackAuthorization: String?
    public var transcodings: [SoundCloudTranscoding]
    /// `publisher_metadata.explicit` у загрузок лейблов: true — помечен «без цензуры»; иначе nil (молчит).
    public var explicit: Bool? = nil

    /// Отрывок: SNIP, все варианты — отрывки, или поток заметно короче трека целиком.
    public var isPreviewOnly: Bool {
        if policy?.uppercased() == "SNIP" { return true }
        if fullDurationMs > 0, durationMs > 0, fullDurationMs - durationMs > Self.previewSlackMs { return true }
        return !transcodings.isEmpty && transcodings.allSatisfy(\.snipped)
    }

    public var isBlocked: Bool { policy?.uppercased() == "BLOCK" }

    /// Длительность трека целиком, с: с ней `DownloadQueue` сверяет упакованный файл (±1 с).
    public var expectedSeconds: Double {
        Double(fullDurationMs > 0 ? fullDurationMs : durationMs) / 1_000
    }

    /// «<id>/<путь страницы>»: resolve берёт число до «/», ссылка «Поделиться» — путь.
    public var providerID: String { permalinkPath.map { "\(id)/\($0)" } ?? id }

    /// Поток короче трека больше чем на столько — это отрывок (у полного трека расхождение ≈ 10 мс).
    static let previewSlackMs = 3_000

    /// Трек из JSON API v2; без id или названия — nil.
    static func parse(_ item: [String: Any]) -> SoundCloudTrack? {
        guard let id = JSONField.string(item["id"]), id.allSatisfy(\.isNumber),
              let title = JSONField.string(item["title"])?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        let user = item["user"] as? [String: Any] ?? [:]
        let publisher = item["publisher_metadata"] as? [String: Any] ?? [:]
        let media = item["media"] as? [String: Any] ?? [:]
        let transcodings = (media["transcodings"] as? [[String: Any]] ?? []).compactMap { entry -> SoundCloudTranscoding? in
            guard let url = JSONField.string(entry["url"]).flatMap(URL.init(string:)) else { return nil }
            let format = entry["format"] as? [String: Any] ?? [:]
            return SoundCloudTranscoding(url: url, preset: JSONField.string(entry["preset"]) ?? "",
                                         protocolName: JSONField.string(format["protocol"])?.lowercased() ?? "",
                                         mimeType: JSONField.string(format["mime_type"])?.lowercased() ?? "",
                                         snipped: (entry["snipped"] as? Bool) ?? false)
        }
        let permalink = JSONField.string(item["permalink_url"]).flatMap(URL.init(string:))
        let path = permalink.flatMap { url -> String? in
            guard url.host()?.lowercased() == "soundcloud.com" else { return nil }
            let trimmed = url.path().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return trimmed.isEmpty ? nil : trimmed
        }
        return SoundCloudTrack(
            id: id, title: title, uploader: clean(user["username"]), publisherArtist: clean(publisher["artist"]),
            album: clean(publisher["album_title"]), durationMs: JSONField.int(item["duration"]) ?? 0,
            fullDurationMs: JSONField.int(item["full_duration"]) ?? 0, policy: JSONField.string(item["policy"]),
            streamable: (item["streamable"] as? Bool) ?? true,
            artworkURL: JSONField.string(item["artwork_url"]).flatMap(URL.init(string:)),
            avatarURL: JSONField.string(user["avatar_url"]).flatMap(URL.init(string:)),
            permalinkPath: path, trackAuthorization: JSONField.string(item["track_authorization"]),
            transcodings: transcodings, explicit: publisher["explicit"] as? Bool)
    }

    static func clean(_ value: Any?) -> String? {
        guard let text = JSONField.string(value)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    /// Исполнитель и название строки (решение 5): исполнитель лейбла → «Исполнитель - Название» в названии →
    /// тот, кто залил. Название вида «<исполнитель лейбла> - …» теряет повтор исполнителя.
    var artistAndTitle: (artist: String?, title: String) {
        let split = Self.split(title)
        if let publisherArtist {
            if let split, AlbumMatching.normalized(split.artist) == AlbumMatching.normalized(publisherArtist) {
                return (publisherArtist, split.title)
            }
            return (publisherArtist, title)
        }
        if let split { return (split.artist, split.title) }
        return (uploader, title)
    }

    /// «Исполнитель - Название» (дефис, «–» или «—» с пробелами), по первому разделителю.
    static func split(_ title: String) -> (artist: String, title: String)? {
        let separators = [" - ", " – ", " — "]
        let found = separators.compactMap { title.range(of: $0) }.min { $0.lowerBound < $1.lowerBound }
        guard let found else { return nil }
        let artist = title[..<found.lowerBound].trimmingCharacters(in: .whitespaces)
        let rest = title[found.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !artist.isEmpty, !rest.isEmpty else { return nil }
        return (artist, rest)
    }

    /// Обложка строки: `artwork_url`, иначе аватар загрузчика (так показывает сам SoundCloud), в размере 500×500.
    /// Заглушка-аватар по умолчанию — не обложка.
    var thumbnailURL: URL? {
        if let artworkURL { return Self.sized(artworkURL, "t500x500") }
        guard let avatarURL, !avatarURL.absoluteString.contains("default_avatar") else { return nil }
        return Self.sized(avatarURL, "t500x500")
    }

    /// «…-large.jpg» → «…-<size>.jpg» (размеры SoundCloud: large 100, t300x300, crop 400, t500x500, original).
    public static func sized(_ url: URL, _ size: String) -> URL {
        let text = url.absoluteString
        guard let match = text.firstMatch(of: #/-(large|t\d+x\d+|crop|original|small|tiny|badge|mini|t67x67)\.(\w+)$/#)
        else { return url }
        return URL(string: String(text[..<match.range.lowerBound]) + "-\(size).\(match.2)") ?? url
    }
}

extension Candidate {
    /// Трек SoundCloud: исполнитель и название по решению 5, альбом лейбла, длительность целиком, обложка 500×500.
    public init(soundcloud track: SoundCloudTrack) {
        let (artist, title) = track.artistAndTitle
        self.init(provider: .soundcloud, providerID: track.providerID, title: title, artist: artist, album: track.album,
                  durationSeconds: track.expectedSeconds > 0 ? Int(track.expectedSeconds.rounded()) : nil,
                  thumbnailURL: track.thumbnailURL, contentMark: track.explicit == true ? .explicit : nil)
    }
}
