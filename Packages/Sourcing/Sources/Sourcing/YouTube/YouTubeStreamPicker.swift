import Foundation
import Core

/// Выбор звукового потока YouTube (§4.3): itag 251 → 250 (Opus/WebM, план 19) → itag 140 (AAC/m4a).
/// Всё нужное есть в параметрах ссылки googlevideo: itag, clen (байты), dur (секунды).
/// Поэтому от YouTubeKit берём только URL, и смена его API нас почти не задевает.
public enum YouTubeStreamPicker {
    /// План 19: 250 (Opus ≈ 70 kbps) — между 251 и AAC: Opus играет свой движок, а Packer перекладывает его без
    /// перекодирования (remux), поэтому у плеера и сохранения один и тот же ключ хранилища.
    static let preferredItags = ["251", "250", "140"]
    /// Битрейт, если в ссылке нет clen или dur: типичные значения из §1 спеки.
    static let fallbackKbps = ["251": 130, "250": 70, "140": 129]

    /// videoID — ключ хранилища байтов (план 19): у Opus-потока заполняется `bytes`.
    public static func pick(from urls: [URL], videoID: String? = nil) -> ResolvedStream? {
        var byItag: [String: URL] = [:]
        for url in urls {
            if let itag = query(url)["itag"], byItag[itag] == nil { byItag[itag] = url }
        }
        for itag in preferredItags {
            if let url = byItag[itag] {
                var stream = describe(url, itag: itag)
                if let videoID, let bytes = byteSource(from: urls, videoID: videoID), bytes.key.itag == itag {
                    stream.bytes = bytes
                }
                return stream
            }
        }
        return nil
    }

    /// Для прослушки — только itag 140 (AAC/MP4): AVPlayer не играет WebM/Opus.
    /// Нет 140 → SourceError.youtubeNoAudioStream. Длительность — из параметра dur.
    public static func playable(from urls: [URL], videoID: String? = nil) throws -> PlayableStream {
        guard let url = urls.first(where: { query($0)["itag"] == playableItag }) else {
            throw SourceError.youtubeNoAudioStream
        }
        var stream = PlayableStream(url: url, durationSeconds: query(url)["dur"].flatMap { Double($0) })
        if let videoID { stream.bytes = byteSource(from: urls, videoID: videoID) }
        return stream
    }

    /// Запись хранилища видео (план 19): первый из 251/250 с clen; зеркало соседнего узла — для гонки первого
    /// куска; срок — параметр expire; длительность — dur.
    public static func byteSource(from urls: [URL], videoID: String) -> ByteSource? {
        for itag in ByteStore.opusItags {
            guard let url = urls.first(where: { query($0)["itag"] == itag }) else { continue }
            let q = query(url)
            guard let clen = q["clen"].flatMap({ Int64($0) }), clen > 0 else { continue }
            let expires = q["expire"].flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
            let link = ByteLink(url: url, mirrors: mirror(of: url).map { [$0] } ?? [], contentLength: clen,
                                expires: expires)
            return ByteSource(key: ByteKey(videoID: videoID, itag: itag), link: link,
                              durationSeconds: q["dur"].flatMap { Double($0) })
        }
        return nil
    }

    /// Тот же файл на соседнем узле `rr<fvip>---<mn[1]>.googlevideo.com`: путь и подпись те же, байты те же
    /// (проверено 2026-12-06, 206 за 0,46/0,60 с). Нет mn из двух узлов или fvip — nil.
    static func mirror(of url: URL) -> URL? {
        let q = query(url)
        let nodes = (q["mn"] ?? "").split(separator: ",")
        guard nodes.count > 1, let fvip = q["fvip"], url.host()?.hasSuffix(".googlevideo.com") == true,
              var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        c.host = "rr\(fvip)---\(nodes[1]).googlevideo.com"
        return c.url
    }

    /// Поток сохранения по записи хранилища, без resolve (план 19): битрейт — по clen и dur записи.
    public static func resolved(from source: ByteSource) -> ResolvedStream {
        var stream = describe(source.link.url, itag: source.key.itag, contentLength: source.link.contentLength,
                              duration: source.durationSeconds)
        stream.bytes = source
        return stream
    }

    static let playableItag = "140"

    static func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var result: [String: String] = [:]
        for item in items where result[item.name] == nil {
            if let value = item.value { result[item.name] = value }
        }
        return result
    }

    static func describe(_ url: URL, itag: String, contentLength: Int64? = nil, duration: Double? = nil)
        -> ResolvedStream {
        let q = query(url)
        let clen = contentLength ?? q["clen"].flatMap { Int64($0) }
        let dur = duration ?? q["dur"].flatMap { Double($0) }
        let kbps: Int
        if let clen, let dur, dur > 0 {
            kbps = Int((Double(clen) * 8 / dur / 1_000).rounded())
        } else {
            kbps = fallbackKbps[itag] ?? 0
        }
        let isOpus = ByteStore.opusItags.contains(itag)
        let source = isOpus
            ? SourceInfo(codec: .opus, container: .webm, kbps: kbps, lossless: false, sampleRate: 48_000)
            : SourceInfo(codec: .aac, container: .mp4, kbps: kbps, lossless: false, sampleRate: 44_100)
        return ResolvedStream(url: url, source: source, formatID: itag, contentLength: clen, durationSeconds: dur,
                              fileExtension: isOpus ? "webm" : "m4a")
    }
}
