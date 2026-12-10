import Foundation
import Core

/// Поиск Internet Archive (advancedsearch, без ключа): запросы по словам, разбор выдачи, ссылки.
enum ArchiveQuery {
    /// Не больше 6 слов: длиннее — это уже фраза, а не запрос.
    static let maxWords = 6
    static let rows = 8

    /// Каждое слово — в названии или авторе элемента; только звук.
    static func clause(_ words: [String]) -> String {
        (words.map { "(title:\($0) OR creator:\($0))" } + ["mediatype:(audio)"]).joined(separator: " AND ")
    }

    /// Все слова (точное попадание — альбом или сингл с этим названием) и одно первое слово (обычно артист:
    /// трек внутри альбома ищется уже по файлам). Одно слово — одна попытка.
    static func attempts(_ query: String) -> [String] {
        let words = Array(TrackMatcher.words(query).prefix(maxWords))
        guard let first = words.first else { return [] }
        return words.count == 1 ? [clause(words)] : [clause(words), clause([first])]
    }

    static func searchURL(_ clause: String) -> URL {
        var components = URLComponents(string: "https://archive.org/advancedsearch.php")!
        components.queryItems = [URLQueryItem(name: "q", value: clause)]
            + ["identifier", "title", "creator", "year", "format"].map { URLQueryItem(name: "fl[]", value: $0) }
            + [URLQueryItem(name: "rows", value: "\(rows)"), URLQueryItem(name: "output", value: "json")]
        return components.url!
    }

    static func metadataURL(_ identifier: String) -> URL {
        URL(string: "https://archive.org/metadata/")!.appending(path: identifier)
    }

    /// Файл элемента: имя может содержать папки и пробелы («A Moon Shaped Pool/01 Burn The Witch.flac»).
    static func downloadURL(identifier: String, file: String) -> URL {
        URL(string: "https://archive.org/download/")!.appending(path: identifier).appending(path: file)
    }

    /// Обложка элемента (служба миниатюр Archive): маленькая, годится для строки списка.
    static func thumbnailURL(_ identifier: String) -> URL {
        URL(string: "https://archive.org/services/img/")!.appending(path: identifier)
    }

    struct Doc: Equatable, Sendable {
        let identifier: String
        let title: String?
        let creator: String?
        let formats: [String]

        /// Есть FLAC или MP3 (не «Flac FingerPrint», не ZIP).
        var hasUsableAudio: Bool {
            formats.contains { format in
                let lower = format.lowercased()
                return (lower.hasSuffix("flac") && !lower.contains("fingerprint"))
                    || (lower.contains("mp3") && !lower.contains("zip"))
            }
        }
    }

    /// `response.docs` по порядку; элемент без identifier пропускается.
    static func parseDocs(_ data: Data) throws -> [Doc] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let docs = response["docs"] as? [[String: Any]] else {
            throw SourceAccessError.badResponse(.archive, "выдача поиска не разобралась")
        }
        return docs.compactMap { doc in
            guard let identifier = JSONField.string(doc["identifier"]) else { return nil }
            return Doc(identifier: identifier, title: JSONField.string(doc["title"]),
                       creator: JSONField.string(doc["creator"]), formats: doc["format"] as? [String] ?? [])
        }
    }
}
