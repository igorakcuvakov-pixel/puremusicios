import CryptoKit
import Foundation
import Core

/// Вариант файла из `GET /tracks/{id}/download-info` (план 29): кодек, битрейт, отрывок ли это и где взять XML с адресом.
public struct YandexDownloadOption: Equatable, Sendable {
    /// "mp3", "aac", "he-aac".
    public var codec: String
    public var kbps: Int
    /// true — 30-секундный отрывок: так Яндекс отвечает без токена и без Плюса.
    public var preview: Bool
    public var infoURL: URL

    public init(codec: String, kbps: Int, preview: Bool, infoURL: URL) {
        self.codec = codec
        self.kbps = kbps
        self.preview = preview
        self.infoURL = infoURL
    }
}

/// Адрес файла из XML download-info: `<host/><path/><ts/><s/>`.
public struct YandexFileLocation: Equatable, Sendable {
    public var host: String
    public var path: String
    public var ts: String
    public var s: String

    public init(host: String, path: String, ts: String, s: String) {
        self.host = host
        self.path = path
        self.ts = ts
        self.s = s
    }
}

/// Звук Яндекса без расшифровки (план 29, решения 1–2). Подпись ссылки — та же, что у MarshalX/yandex-music-api
/// (`download_info.py`, `_get_direct_link`): md5 от соли, пути без первого «/» и `s`. Зашифрованных транспортов
/// (`get-file-info`, `encraw`) здесь нет и не будет.
public enum YandexAudio {
    static let signSalt = "XGRlBW9FXlekgbPrRHuSiA"

    /// Варианты из `result` download-info. Пустой список — тоже ответ (выбор скажет, что брать нечего).
    static func options(_ result: Any) throws -> [YandexDownloadOption] {
        guard let items = result as? [[String: Any]] else {
            throw SourceAccessError.badResponse(.yandex, "варианты файла не разобрались")
        }
        return items.compactMap { item in
            guard let codec = JSONField.string(item["codec"]),
                  let info = JSONField.string(item["downloadInfoUrl"]).flatMap(URL.init(string:)) else { return nil }
            return YandexDownloadOption(codec: codec.lowercased(), kbps: JSONField.int(item["bitrateInKbps"]) ?? 0,
                                        preview: (item["preview"] as? Bool) ?? false, infoURL: info)
        }
    }

    /// Лучший вариант, который мы честно возьмём: MP3 без отрывка с наибольшим битрейтом. AAC не берётся (контейнер
    /// ADTS/MP4 не проверен — решение 1). Только отрывки → нужен Плюс; нет ничего годного → нет звука.
    public static func best(_ options: [YandexDownloadOption]) throws -> YandexDownloadOption {
        let full = options.filter { !$0.preview && $0.codec == "mp3" }
        if let best = full.max(by: { $0.kbps < $1.kbps }) { return best }
        if !options.isEmpty, options.allSatisfy(\.preview) { throw SourceAccessError.subscriptionRequired(.yandex) }
        throw SourceAccessError.noUsableAudio(.yandex)
    }

    /// XML `<download-info>`; без host, path, ts или s — непонятный ответ.
    public static func location(xml: Data) throws -> YandexFileLocation {
        let text = String(decoding: xml, as: UTF8.self)
        func value(_ tag: String) -> String? {
            guard let open = text.range(of: "<\(tag)>"),
                  let close = text.range(of: "</\(tag)>", range: open.upperBound..<text.endIndex) else { return nil }
            let raw = text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            return raw.isEmpty ? nil : raw
        }
        guard let host = value("host"), let path = value("path"), path.hasPrefix("/"), let ts = value("ts"),
              let s = value("s") else {
            throw SourceAccessError.badResponse(.yandex, "адрес файла не разобрался")
        }
        return YandexFileLocation(host: host, path: path, ts: ts, s: s)
    }

    /// md5(соль + путь без первого «/» + s), шестнадцатерично.
    public static func sign(_ location: YandexFileLocation) -> String {
        let digest = Insecure.MD5.hash(data: Data((signSalt + location.path.dropFirst() + location.s).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// `https://{host}/get-mp3/{подпись}/{ts}{path}` — ссылку авторизует подпись, токен ей не нужен.
    public static func directURL(_ location: YandexFileLocation) throws -> URL {
        guard let url = URL(string: "https://\(location.host)/get-mp3/\(sign(location))/\(location.ts)\(location.path)"),
              isYandexHost(url) else {
            throw SourceAccessError.badResponse(.yandex, "адрес файла не на Яндексе")
        }
        return url
    }

    /// Хост Яндекса: только им уходит OAuth-заголовок (и только в запросы, которым он нужен).
    public static func isYandexHost(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host()?.lowercased() else { return false }
        return ["yandex.net", "yandex.ru"].contains { host == $0 || host.hasSuffix("." + $0) }
    }
}
