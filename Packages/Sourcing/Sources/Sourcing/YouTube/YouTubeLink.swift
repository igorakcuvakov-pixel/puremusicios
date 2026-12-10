import Foundation

/// Ссылка YouTube или YouTube Music, вставленная в поле поиска.
/// Разбор — чистая функция `parse`: nil значит «не ссылка», текст ищется как обычно.
public enum YouTubeLink: Equatable, Sendable {
    /// Видео: watch?v=, youtu.be/, shorts/, live/, embed/. Параметры list, t, si и прочие не важны.
    case video(id: String)
    /// Альбом YouTube Music: browse/MPREb_…
    case album(browseID: String)
    /// Канал исполнителя: channel/UC… или browse/UC… (24 знака).
    case artist(browseID: String)
    /// Альбомный плейлист (OLAK5uy_…): его альбом ищется отдельным запросом.
    case albumPlaylist(id: String)
    /// Обычный плейлист (PL…, RD… и т. п.) — по ссылке пока не открываем.
    case playlist(id: String)
    /// Ссылка YouTube, но id в ней нет или он битый.
    case invalid
    /// Страница YouTube, которую мы не открываем: @-хэндл, главная, результаты поиска.
    case unsupported
    /// Ссылка не на YouTube.
    case foreign

    /// Хосты YouTube без «www.», «m.», «music.».
    static let youTubeHosts: Set<String> = ["youtube.com", "youtu.be"]

    /// Текст поля поиска → ссылка. Ссылка — одно «слово» (пробелы по краям не в счёт), которое начинается
    /// со схемы http(s):// или с хоста YouTube («youtu.be/…», «music.youtube.com/…»). Всё остальное — текст (nil).
    public static func parse(_ text: String) -> YouTubeLink? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        let lowered = trimmed.lowercased()
        let address: String
        if lowered.hasPrefix("https://") || lowered.hasPrefix("http://") {
            address = trimmed
        } else if let host = lowered.split(separator: "/", maxSplits: 1).first.map(String.init),
                  youTubeHosts.contains(baseHost(host)) {
            address = "https://" + trimmed
        } else {
            return nil
        }
        guard let components = URLComponents(string: address), let rawHost = components.host, !rawHost.isEmpty else {
            return .invalid
        }
        let host = baseHost(rawHost.lowercased())
        guard youTubeHosts.contains(host) else { return .foreign }
        let path = components.path.split(separator: "/").map(String.init)
        let query = { (name: String) in components.queryItems?.first { $0.name == name }?.value }
        if host == "youtu.be" {
            return video(path.first)
        }
        switch path.first {
        case "watch":
            if let id = query("v") { return video(id) }
            if let list = query("list") { return playlist(list) }
            return .invalid
        case "shorts", "live", "embed":
            return video(path.count > 1 ? path[1] : nil)
        case "playlist":
            return playlist(query("list"))
        case "channel":
            return channel(path.count > 1 ? path[1] : nil)
        case "browse":
            guard path.count > 1 else { return .invalid }
            let id = path[1]
            if id.hasPrefix("MPREb_") {
                return id.count > "MPREb_".count && isIDText(id) ? .album(browseID: id) : .invalid
            }
            if id.hasPrefix("UC") { return channel(id) }
            return .unsupported
        default:
            return .unsupported
        }
    }

    /// «www.youtube.com», «m.youtube.com», «music.youtube.com» → «youtube.com».
    static func baseHost(_ host: String) -> String {
        for prefix in ["www.", "m.", "music."] where host.hasPrefix(prefix) {
            return String(host.dropFirst(prefix.count))
        }
        return host
    }

    /// id видео — ровно 11 знаков из [A-Za-z0-9_-].
    static func video(_ id: String?) -> YouTubeLink {
        guard let id, id.count == 11, isIDText(id) else { return .invalid }
        return .video(id: id)
    }

    /// id канала — «UC» и ещё 22 знака из [A-Za-z0-9_-].
    static func channel(_ id: String?) -> YouTubeLink {
        guard let id, id.count == 24, id.hasPrefix("UC"), isIDText(id) else { return .invalid }
        return .artist(browseID: id)
    }

    static func playlist(_ id: String?) -> YouTubeLink {
        guard let id, !id.isEmpty, isIDText(id) else { return .invalid }
        return id.hasPrefix("OLAK5uy_") ? .albumPlaylist(id: id) : .playlist(id: id)
    }

    static func isIDText(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-")
        }
    }
}
