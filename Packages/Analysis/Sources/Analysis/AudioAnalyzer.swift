import AVFoundation
import CAnalysis
import Packer

public enum AnalysisError: Error, Equatable, Sendable {
    /// Анализатор не создался или кончилась память.
    case outOfMemory
    case cancelled
}

/// Потоковый анализатор (спека миксапов §3.3): `feed` — те же куски PCM 48 кГц, что получает `LoudnessMeter`,
/// `finish` — итог. Подключается к упаковке как `PCMObserver`; для старых треков — `analyze(url:)`.
/// Не потокобезопасен: один экземпляр — один трек на одном потоке.
public final class AudioAnalyzer: PCMObserver {
    private let state: OpaquePointer?
    private var result: TrackAnalysis?

    public init() {
        state = can_create(48_000)
    }

    deinit {
        can_destroy(state)
    }

    public func feed(_ buffer: AVAudioPCMBuffer) {
        guard let state, result == nil, let data = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        precondition(buffer.format.sampleRate == 48_000, "AudioAnalyzer ждёт 48 кГц (см. PCM48)")
        let channels = Int(buffer.format.channelCount)
        data.withMemoryRebound(to: UnsafePointer<Float>?.self, capacity: channels) { pointers in
            can_feed(state, pointers, Int32(channels), Int32(buffer.frameLength))
        }
    }

    /// Итог анализа. Повторный вызов отдаёт тот же результат.
    public func finish() throws -> TrackAnalysis {
        if let result { return result }
        guard let state else { throw AnalysisError.outOfMemory }
        var r = can_result()
        guard can_finish(state, &r) == 0 else { throw AnalysisError.outOfMemory }
        let analysis = Self.analysis(from: r)
        result = analysis
        return analysis
    }

    /// Анализ готового файла (фоновый догон, анализ по требованию). `isCancelled` проверяется между кусками.
    public static func analyze(url: URL, isCancelled: () -> Bool = { false }) throws -> TrackAnalysis {
        let analyzer = AudioAnalyzer()
        try PCM48.forEachChunk(of: url) { buffer in
            if isCancelled() { throw AnalysisError.cancelled }
            analyzer.feed(buffer)
        }
        return try analyzer.finish()
    }

    static func analysis(from r: can_result) -> TrackAnalysis {
        let n = Int(r.n_beats)
        let beats = n > 0 && r.beat_s != nil ? Array(UnsafeBufferPointer(start: r.beat_s, count: n)) : []
        let strength = bytes(r.beat_strength, count: beats.count)
        let chroma = bytes(r.beat_chroma, count: 12 * beats.count)
        let bars = bytes(r.bar_onsets, count: 16 * Int(r.n_bars))
        let frames = Int(r.n_energy)
        var energy: [UInt8] = []
        if frames > 0, let e = r.energy_db {
            energy = UnsafeBufferPointer(start: e, count: 4 * frames).map { TrackAnalysis.energyByte(Double($0)) }
        }
        let tempo = r.tempo_bpm > 0 && !beats.isEmpty
            ? TrackAnalysis.Tempo(bpm: r.tempo_bpm, confidence: r.tempo_conf) : nil
        let key = r.key_pc >= 0 ? MusicalKey(pitchClass: Int(r.key_pc), mode: r.key_mode == 1 ? .minor : .major) : nil
        let phase = Int(r.downbeat_phase)
        let meter = Int(r.meter)
        let sections = tempo == nil ? [] : SectionFinder.startBars(beats: beats, downbeatPhase: phase, meter: meter,
                                                                   beatChroma: chroma, energy: energy)
        return TrackAnalysis(durationSeconds: r.duration_s, tempo: tempo, meter: meter, downbeatPhase: phase,
                             downbeatConfidence: r.downbeat_conf, key: key, keyConfidence: key == nil ? 0 : r.key_conf,
                             beats: beats, beatStrength: strength, beatChroma: chroma, barOnsets: bars, energy: energy,
                             sectionStartBars: sections)
    }

    /// 0…1 → 0…255.
    private static func bytes(_ pointer: UnsafePointer<Float>?, count: Int) -> [UInt8] {
        guard count > 0, let pointer else { return [] }
        return UnsafeBufferPointer(start: pointer, count: count).map { UInt8(max(0, min(255, ($0 * 255).rounded()))) }
    }
}
