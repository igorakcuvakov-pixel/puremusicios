import Foundation
import Core

/// Файл со звуком внутри элемента Archive.
struct ArchiveFile: Equatable, Sendable {
    let name: String
    /// .flac или .mp3.
    let codec: Codec
    /// 0 — неизвестен (бывает только у FLAC: MP3 без битрейта не берём).
    let kbps: Int
    let seconds: Double?
    /// Длительность в секундах («221.88»), а не «03:42»: годится для проверки целостности (±1 с).
    let precise: Bool

    var lossless: Bool { codec == .flac }
    var quality: SourceQuality { SourceQuality(codec: codec, kbps: kbps, lossless: lossless) }
}

/// Трек элемента: лучший файл для сохранения и лучший MP3 для прослушки.
struct ArchiveTrack: Equatable, Sendable {
    let title: String
    let artist: String?
    let album: String?
    let number: Int?
    let pack: ArchiveFile
    let stream: ArchiveFile?

    var durationSeconds: Int? { (pack.seconds ?? stream?.seconds).map { Int($0.rounded()) } }
}

/// Элемент Archive (/metadata/<id>): треки, собранные по исходному файлу.
struct ArchiveItem: Equatable, Sendable {
    let identifier: String
    let title: String?
    let creator: String?
    let tracks: [ArchiveTrack]

    typealias FileJSON = [String: Any]

    /// Пустой ответ `{}` — элемента нет (`SourceAccessError.gone`). Звук — файлы .flac и .mp3. Производные
    /// (`source: derivative`) идут в группу своего исходника (`original` — строка или список). Два исходника с теми же
    /// номером и названием (FLAC и «320Kbps MP3» у NIN) — один трек.
    static func parse(_ data: Data, identifier: String) throws -> ArchiveItem {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SourceAccessError.badResponse(.archive, "metadata не разобралась")
        }
        guard let files = json["files"] as? [FileJSON] else { throw SourceAccessError.gone(.archive) }
        let metadata = json["metadata"] as? [String: Any] ?? [:]
        let itemTitle = JSONField.string(metadata["title"])
        let creator = JSONField.string(metadata["creator"])
        var byName: [String: FileJSON] = [:]
        for file in files {
            if let name = file["name"] as? String, byName[name] == nil { byName[name] = file }
        }
        var order: [String] = []
        var groups: [String: [(file: FileJSON, origin: FileJSON)]] = [:]
        for file in files {
            guard let name = file["name"] as? String, codec(of: name) != nil else { continue }
            let origin = origin(of: file, in: byName)
            let key = groupKey(file: file, origin: origin)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append((file, origin))
        }
        let single = order.count == 1
        let tracks = order.compactMap { key in
            track(groups[key] ?? [], single: single, itemTitle: itemTitle, creator: creator)
        }
        return ArchiveItem(identifier: identifier, title: itemTitle, creator: creator, tracks: tracks)
    }

    static func codec(of name: String) -> Codec? {
        let lower = name.lowercased()
        if lower.hasSuffix(".flac") { return .flac }
        if lower.hasSuffix(".mp3") { return .mp3 }
        return nil
    }

    /// Исходник файла: по цепочке `original` до `source: original`, не глубже 5 шагов.
    static func origin(of file: FileJSON, in byName: [String: FileJSON]) -> FileJSON {
        var current = file
        for _ in 0..<5 {
            guard (current["source"] as? String) != "original", let parent = JSONField.string(current["original"]),
                  let next = byName[parent] else { break }
            current = next
        }
        return current
    }

    /// Номер и название исходника, если есть; иначе — имя исходного файла.
    static func groupKey(file: FileJSON, origin: FileJSON) -> String {
        let number = JSONField.int(origin["track"]) ?? JSONField.int(file["track"])
        if let title = JSONField.string(origin["title"]) ?? JSONField.string(file["title"]) {
            return "t\(number ?? -1)|\(AlbumMatching.normalized(title))"
        }
        return "f\(origin["name"] as? String ?? "")"
    }

    /// Для сохранения — FLAC, иначе MP3 с бо́льшим битрейтом; для прослушки — MP3 с бо́льшим битрейтом.
    /// Название: из тегов файла; у элемента из одного трека — название элемента без «Автор - »; иначе — имя файла.
    static func track(_ group: [(file: FileJSON, origin: FileJSON)], single: Bool, itemTitle: String?,
                      creator: String?) -> ArchiveTrack? {
        let audio = group.compactMap { audioFile($0.file) }
        guard let pack = audio.max(by: { ($0.lossless ? 1 : 0, $0.kbps) < ($1.lossless ? 1 : 0, $1.kbps) }),
              let first = group.first else { return nil }
        let stream = audio.filter { $0.codec == .mp3 }.max { $0.kbps < $1.kbps }
        let (file, origin) = (first.file, first.origin)
        let title = JSONField.string(origin["title"]) ?? JSONField.string(file["title"])
            ?? (single ? itemTitle.map { strippingCreator($0, creator) } : nil)
            ?? stemTitle(pack.name)
        let artist = JSONField.string(origin["artist"]) ?? JSONField.string(file["artist"])
            ?? JSONField.string(origin["creator"]) ?? JSONField.string(file["creator"]) ?? creator
        let album = JSONField.string(origin["album"]) ?? JSONField.string(file["album"]) ?? (single ? nil : itemTitle)
        return ArchiveTrack(title: title, artist: artist, album: album,
                            number: JSONField.int(origin["track"]) ?? JSONField.int(file["track"]),
                            pack: pack, stream: stream)
    }

    /// Битрейт: поле `bitrate`, иначе из формата («320Kbps MP3»), иначе размер × 8 / длительность.
    static func audioFile(_ file: FileJSON) -> ArchiveFile? {
        guard let name = file["name"] as? String, let codec = codec(of: name) else { return nil }
        let length = JSONField.string(file["length"]).flatMap(parseSeconds)
        var kbps = JSONField.int(file["bitrate"]) ?? formatKbps(JSONField.string(file["format"])) ?? 0
        if kbps == 0, let size = JSONField.string(file["size"]).flatMap({ Double($0) }), let seconds = length?.seconds,
           seconds > 0 {
            kbps = Int((size * 8 / seconds / 1_000).rounded())
        }
        // MP3 без битрейта не берём: «MP3 ?» не сравнить с YouTube и не упаковать по правилам ступени.
        if codec == .mp3, kbps == 0 { return nil }
        return ArchiveFile(name: name, codec: codec, kbps: kbps, seconds: length?.seconds, precise: length?.precise ?? false)
    }

    /// «320Kbps MP3» → 320.
    static func formatKbps(_ format: String?) -> Int? {
        guard let format else { return nil }
        let digits = format.prefix(while: \.isNumber)
        guard !digits.isEmpty, format.dropFirst(digits.count).hasPrefix("Kbps") else { return nil }
        return Int(digits)
    }

    /// «221.88» → (221.88, точно); «03:42» и «1:02:03» → секунды, не точно.
    static func parseSeconds(_ text: String) -> (seconds: Double, precise: Bool)? {
        guard text.contains(":") else { return Double(text).map { ($0, true) } }
        var total = 0.0
        for part in text.split(separator: ":") {
            guard let value = Double(part) else { return nil }
            total = total * 60 + value
        }
        return (total, false)
    }

    /// «Radiohead - Paranoid Android» → «Paranoid Android», если «Radiohead» — автор элемента.
    static func strippingCreator(_ title: String, _ creator: String?) -> String {
        guard let creator else { return title }
        for separator in [" - ", " – ", " — "] {
            let prefix = creator + separator
            if title.lowercased().hasPrefix(prefix.lowercased()) {
                let rest = String(title.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { return rest }
            }
        }
        return title
    }

    /// «A Moon Shaped Pool/01 Burn The Witch.flac» → «Burn The Witch»; «01_Ghosts_I.flac» → «Ghosts I».
    static func stemTitle(_ name: String) -> String {
        let stem = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
            .replacingOccurrences(of: "_", with: " ")
        let digits = stem.prefix(while: \.isNumber)
        let rest = stem.dropFirst(digits.count).drop { " .-".contains($0) }
        let title = (digits.isEmpty || rest.isEmpty ? Substring(stem) : rest).trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? name : title
    }
}
