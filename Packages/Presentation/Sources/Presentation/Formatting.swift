import Foundation
import Core
import Downloader
import Sourcing

/// Подписи для экранов. Числа — как в спеке: «Opus 137 · 3,9 МБ».
public enum Formatting {
    /// 225 → "3:45", 3723 → "1:02:03".
    public static func duration(_ seconds: Int) -> String {
        let h = seconds / 3_600
        let m = (seconds % 3_600) / 60
        let s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    public static func codecName(_ codec: Core.Codec) -> String {
        switch codec {
        case .opus: "Opus"
        case .aac: "AAC"
        case .mp3: "MP3"
        case .flac: "FLAC"
        case .alac: "ALAC"
        case .pcm: "PCM"
        case .vorbis: "Vorbis"
        }
    }

    /// «Opus 137 · 3,9 МБ» (Example A): мегабайты десятичные, через запятую.
    public static func quality(codec: Core.Codec, kbps: Int, sizeBytes: Int64) -> String {
        let mb = String(format: "%.1f", Double(sizeBytes) / 1_000_000).replacingOccurrences(of: ".", with: ",")
        return "\(codecName(codec)) \(kbps) · \(mb) МБ"
    }

    /// Занятое место: «0 МБ», «3,9 МБ» (до 10 МБ — с десятыми), «46 МБ», от гигабайта — «12,3 ГБ».
    /// Единицы десятичные, как в «Opus 137 · 3,9 МБ».
    public static func storage(bytes: Int64) -> String {
        let mb = Double(bytes) / 1_000_000
        if bytes == 0 { return "0 МБ" }
        if mb < 10 { return decimal(mb) + " МБ" }
        if mb < 999.5 { return String(format: "%.0f МБ", mb) }
        return decimal(mb / 1_000) + " ГБ"
    }

    /// Одна цифра после запятой: 3.876 → «3,9».
    static func decimal(_ value: Double) -> String {
        String(format: "%.1f", value).replacingOccurrences(of: ".", with: ",")
    }

    /// «Кино · Звезда по имени Солнце · 3:45».
    public static func subtitle(_ candidate: Candidate) -> String {
        [candidate.artist, candidate.album, candidate.durationSeconds.map { duration($0) }]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    /// «Альбом · 1997 · 12 треков · 53 мин»: вид, год, треки, длительность (минуты вниз, от часа — «1 ч 2 мин»).
    /// Неизвестные год и длительность пропускаются.
    public static func albumSubtitle(_ album: AlbumDetails) -> String {
        let kind = switch album.ref.kind {
        case .album: "Альбом"
        case .single: "Сингл"
        case .ep: "EP"
        }
        return [kind, album.year.map(String.init), trackCount(album.trackCount), album.totalSeconds.map(albumLength)]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    /// 1 трек, 2 трека, 5 треков, 11 треков, 21 трек.
    public static func trackCount(_ count: Int) -> String {
        let word = switch (count % 10, count % 100) {
        case (_, 11...14): "треков"
        case (1, _): "трек"
        case (2...4, _): "трека"
        default: "треков"
        }
        return "\(count) \(word)"
    }

    /// 3228 → «53 мин», 3723 → «1 ч 2 мин», 3600 → «1 ч»; меньше минуты — «1 мин».
    static func albumLength(_ seconds: Int) -> String {
        let minutes = max(1, seconds / 60)
        let (h, m) = (minutes / 60, minutes % 60)
        switch (h, m) {
        case (0, _): return "\(m) мин"
        case (_, 0): return "\(h) ч"
        default: return "\(h) ч \(m) мин"
        }
    }

    public static func stage(_ state: DownloadState) -> String {
        switch state {
        case .queued: "в очереди"
        case .resolving: "ищу поток"
        case .downloading(let received, let total?) where total > 0:
            "скачиваю \(Int(Double(received) * 100 / Double(total))) %"
        case .downloading: "скачиваю"
        case .packing: "упаковываю"
        case .done: "готово"
        case .failed(let failure): failure.messageRU
        case .cancelled: "остановлено"
        }
    }

    /// "#6b2f17" → (107/255, 47/255, 23/255); не цвет → nil.
    public static func rgb(hex: String) -> (red: Double, green: Double, blue: Double)? {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }
}
