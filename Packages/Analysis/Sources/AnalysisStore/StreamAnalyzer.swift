import Analysis
import Foundation
import Packer

/// Анализ потока (план 12): запись хранилища, скачанная целиком (WebM с Opus), перепаковывается во временный CAF —
/// тем же путём, что у сохранения (`WebMOpusDemuxer` + `CAFWriter`), — и уходит в `AudioAnalyzer`. Кадр 0 — первый
/// после preSkip, как у `StreamAudio` плеера: доли анализа совпадают с позицией движка.
public enum StreamAnalyzer {
    /// Анализ webm; временный CAF — в scratchDirectory, после анализа удаляется.
    public static func analyze(webm: URL, scratchDirectory: URL, isCancelled: () -> Bool = { false }) throws
        -> TrackAnalysis {
        try FileManager.default.createDirectory(at: scratchDirectory, withIntermediateDirectories: true)
        let caf = scratchDirectory.appending(path: "\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: caf) }
        try CAFWriter.writeOpus(WebMOpusDemuxer.demux(url: webm), to: caf)
        return try AudioAnalyzer.analyze(url: caf, isCancelled: isCancelled)
    }
}
