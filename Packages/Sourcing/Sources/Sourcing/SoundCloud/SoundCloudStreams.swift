import Foundation
import Core

/// Годный вариант звука SoundCloud: что в нём лежит и как его брать.
public struct SoundCloudVariant: Equatable, Sendable {
    public var transcoding: SoundCloudTranscoding
    public var codec: Codec
    public var kbps: Int
    /// HLS — плейлист и части; иначе одна прямая ссылка (`progressive`).
    public var isHLS: Bool

    /// Честное качество для выбора источника.
    public var quality: SourceQuality { SourceQuality(codec: codec, kbps: kbps) }

    /// Что окажется в склеенном файле: AAC — fMP4 (`init.mp4` + `.m4s`), MP3 — кадры MP3, Opus — Ogg.
    public var sourceInfo: SourceInfo {
        switch codec {
        case .aac: SourceInfo(codec: .aac, container: .mp4, kbps: kbps, lossless: false, sampleRate: 0)
        case .opus: SourceInfo(codec: .opus, container: .ogg, kbps: kbps, lossless: false, sampleRate: 48_000)
        default: SourceInfo(codec: .mp3, container: .mp3, kbps: kbps, lossless: false, sampleRate: 0)
        }
    }

    public var fileExtension: String {
        switch codec {
        case .aac: "m4a"
        case .opus: "ogg"
        default: "mp3"
        }
    }
}

/// Выбор варианта звука SoundCloud (план 30, решение 2). Годен только незашифрованный полный поток: не отрывок, не
/// `/preview/`, протокол ровно `progressive` или `hls`, без `cbcs`/`encrypted`/`drm` в типе, не адаптивный мастер
/// (`abr_*`). Расшифровки нет и не будет: зашифрованный вариант просто не выбирается.
public enum SoundCloudStreams {
    /// Годный вариант или nil (зашифрован, отрывок, мастер, незнакомый).
    public static func variant(_ t: SoundCloudTranscoding) -> SoundCloudVariant? {
        guard !t.snipped, !t.url.path().contains("/preview/") else { return nil }
        guard t.protocolName == "hls" || t.protocolName == "progressive" else { return nil }
        let mime = t.mimeType.lowercased()
        guard !["cbcs", "cenc", "encrypted", "drm"].contains(where: mime.contains) else { return nil }
        let preset = t.preset.lowercased()
        guard !preset.hasPrefix("abr"), !mime.contains("mpegurl") else { return nil }
        let isHLS = t.protocolName == "hls"
        if mime.contains("mp4a") || mime.hasPrefix("audio/mp4") || preset.hasPrefix("aac") {
            // AAC только по HLS (fMP4); «прогрессивного» AAC SoundCloud не отдаёт, а голый ADTS Packer не берёт.
            guard isHLS else { return nil }
            return SoundCloudVariant(transcoding: t, codec: .aac, kbps: kbps(preset) ?? 160, isHLS: true)
        }
        if mime.hasPrefix("audio/mpeg") || preset.hasPrefix("mp3") {
            return SoundCloudVariant(transcoding: t, codec: .mp3, kbps: 128, isHLS: isHLS)
        }
        if mime.contains("opus") || preset.hasPrefix("opus") {
            return SoundCloudVariant(transcoding: t, codec: .opus, kbps: 64, isHLS: isHLS)
        }
        return nil
    }

    /// Для сохранения: AAC ≥ 128 (выше битрейт — раньше) → MP3 прогрессивный → MP3 HLS → Opus 64 → AAC < 128.
    public static func forSaving(_ transcodings: [SoundCloudTranscoding]) -> SoundCloudVariant? {
        best(transcodings) { v in
            switch v.codec {
            case .aac where v.kbps >= 128: 0
            case .mp3: v.isHLS ? 2 : 1
            case .opus: 3
            default: 4
            }
        }
    }

    /// Для прослушки (AVPlayer): MP3 прогрессивный → AAC ≥ 128 по HLS → MP3 HLS → AAC < 128. Opus в HLS AVPlayer не
    /// играет — не предлагается.
    public static func forStreaming(_ transcodings: [SoundCloudTranscoding]) -> SoundCloudVariant? {
        best(transcodings) { v in
            switch v.codec {
            case .mp3: v.isHLS ? 2 : 0
            case .aac where v.kbps >= 128: 1
            case .aac: 3
            default: nil
            }
        }
    }

    /// Наименьший ранг, при равном — выше битрейт, дальше — как пришли.
    static func best(_ transcodings: [SoundCloudTranscoding], rank: (SoundCloudVariant) -> Int?) -> SoundCloudVariant? {
        let ranked = transcodings.enumerated().compactMap { index, t -> (Int, Int, Int, SoundCloudVariant)? in
            guard let v = variant(t), let r = rank(v) else { return nil }
            return (r, -v.kbps, index, v)
        }
        return ranked.min { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }?.3
    }

    /// «aac_160k» → 160.
    static func kbps(_ preset: String) -> Int? {
        preset.firstMatch(of: #/(\d+)k/#).flatMap { Int($0.1) }
    }
}

/// HLS-плейлист SoundCloud (план 30): init-сегмент (`#EXT-X-MAP`), сегменты по порядку, сумма `#EXTINF`.
/// Шифрование (`#EXT-X-KEY` / `#EXT-X-SESSION-KEY` с методом не `NONE`) — отказ до загрузки: не расшифровываем.
/// `BYTERANGE` не поддерживается (SoundCloud его не шлёт). Мастер-плейлист — варианты по `BANDWIDTH`.
public struct SoundCloudHLS: Equatable, Sendable {
    public var initURL: URL?
    public var segments: [URL]
    /// Сумма `#EXTINF`, с.
    public var seconds: Double
    /// Мастер: варианты (`BANDWIDTH`, ссылка); у медиаплейлиста пусто.
    public var variants: [Variant]

    public struct Variant: Equatable, Sendable {
        public var bandwidth: Int
        public var url: URL
    }

    /// Файл целиком: init-сегмент (если есть) и сегменты по порядку.
    public var parts: [URL] { (initURL.map { [$0] } ?? []) + segments }

    public var isMaster: Bool { segments.isEmpty && !variants.isEmpty }

    /// Лучший вариант мастера (наибольший `BANDWIDTH`).
    public var bestVariant: URL? { variants.max { $0.bandwidth < $1.bandwidth }?.url }

    public static func parse(_ text: String, base: URL) throws -> SoundCloudHLS {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.first?.hasPrefix("#EXTM3U") == true else {
            throw SourceAccessError.badResponse(.soundcloud, "плейлист не разобрался")
        }
        var result = SoundCloudHLS(initURL: nil, segments: [], seconds: 0, variants: [])
        var pendingBandwidth: Int?
        for line in lines.dropFirst() where !line.isEmpty {
            if line.hasPrefix("#EXT-X-KEY:") || line.hasPrefix("#EXT-X-SESSION-KEY:") {
                let method = attributes(line)["METHOD"]?.uppercased() ?? "NONE"
                if method != "NONE" { throw SourceAccessError.noUsableAudio(.soundcloud) }   // зашифровано — не берём
            } else if line.hasPrefix("#EXT-X-BYTERANGE") {
                throw SourceAccessError.noUsableAudio(.soundcloud)
            } else if line.hasPrefix("#EXT-X-MAP:") {
                let attrs = attributes(line)
                guard attrs["BYTERANGE"] == nil, let uri = attrs["URI"], let url = resolve(uri, base) else {
                    throw SourceAccessError.noUsableAudio(.soundcloud)
                }
                result.initURL = url
            } else if line.hasPrefix("#EXTINF:") {
                let value = line.dropFirst("#EXTINF:".count).prefix { $0 != "," }
                result.seconds += Double(value.trimmingCharacters(in: .whitespaces)) ?? 0
            } else if line.hasPrefix("#EXT-X-STREAM-INF:") {
                pendingBandwidth = Int(attributes(line)["BANDWIDTH"] ?? "") ?? 0
            } else if !line.hasPrefix("#") {
                guard let url = resolve(line, base) else {
                    throw SourceAccessError.badResponse(.soundcloud, "плейлист не разобрался")
                }
                if let bandwidth = pendingBandwidth {
                    result.variants.append(Variant(bandwidth: bandwidth, url: url))
                    pendingBandwidth = nil
                } else {
                    result.segments.append(url)
                }
            }
        }
        guard !result.segments.isEmpty || !result.variants.isEmpty else {
            throw SourceAccessError.badResponse(.soundcloud, "в плейлисте нет звука")
        }
        return result
    }

    /// `KEY=VALUE,KEY="VALUE"` после двоеточия.
    static func attributes(_ line: String) -> [String: String] {
        guard let colon = line.firstIndex(of: ":") else { return [:] }
        var out: [String: String] = [:]
        for match in line[line.index(after: colon)...].matches(of: #/([A-Z0-9-]+)=("[^"]*"|[^,]*)/#) {
            out[String(match.1)] = String(match.2).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return out
    }

    /// Ссылка сегмента: абсолютная https или относительно плейлиста.
    static func resolve(_ uri: String, _ base: URL) -> URL? {
        guard let url = URL(string: uri, relativeTo: base)?.absoluteURL, url.scheme == "https" else { return nil }
        return url
    }
}
