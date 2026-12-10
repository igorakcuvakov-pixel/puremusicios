import AVFoundation
import Core

/// Результат упаковки: временный файл и всё, что LibraryStore запишет в file_version и track.
/// loudnessLUFS и peakDBFS: на маршруте перекодирования измерены по PCM, поданному в кодер (то есть по источнику);
/// при remux и passthrough — по выходному файлу.
public struct PackedFile: Equatable, Sendable {
    public let url: URL
    public let plan: PackPlan
    public let codec: Codec
    public let sizeBytes: Int64
    public let durationSeconds: Double
    public let loudnessLUFS: Double?
    public let peakDBFS: Double
    public let gainDB: Double

    public init(url: URL, plan: PackPlan, codec: Codec, sizeBytes: Int64, durationSeconds: Double,
                loudnessLUFS: Double?, peakDBFS: Double, gainDB: Double) {
        self.url = url
        self.plan = plan
        self.codec = codec
        self.sizeBytes = sizeBytes
        self.durationSeconds = durationSeconds
        self.loudnessLUFS = loudnessLUFS
        self.peakDBFS = peakDBFS
        self.gainDB = gainDB
    }

    public var kbps: Int {
        guard durationSeconds > 0 else { return 0 }
        return Int((Double(sizeBytes) * 8 / durationSeconds / 1_000).rounded())
    }
}

/// Наблюдатель PCM упаковки (спека миксапов §3.1): получает ровно те куски 48 кГц float32, что и `LoudnessMeter`,
/// на любом маршруте (encode — по пути в кодер, remux и passthrough — при замере выхода). Сам Packer про анализ не знает.
public protocol PCMObserver: AnyObject {
    func feed(_ buffer: AVAudioPCMBuffer)
}

public struct Packer: Sendable {
    public init() {}

    /// Упаковывает сырой файл по правилам PackDecision.
    /// Результат — "<outputBase>.tmp.<ext>". Переименование в постоянное имя и запись в базу
    /// делает LibraryStore.commitVersion (план 02). Синхронный: вызывать не с главного потока.
    /// Любая ошибка наружу — `PackError` (см. `PackError.normalize`).
    /// `observer` (анализ трека) получает тот же PCM, что и замер громкости; вызывается синхронно, на этом же потоке.
    public func pack(raw: URL, source: SourceInfo, step: QualityStep, outputBase: URL,
                     observer: PCMObserver? = nil, isCancelled: () -> Bool = { false }) throws -> PackedFile {
        do {
            return try packUnnormalized(raw: raw, source: source, step: step, outputBase: outputBase, observer: observer,
                                        isCancelled: isCancelled)
        } catch {
            throw PackError.normalize(error)
        }
    }

    private func packUnnormalized(raw: URL, source: SourceInfo, step: QualityStep, outputBase: URL,
                                  observer: PCMObserver?, isCancelled: () -> Bool) throws -> PackedFile {
        if source.codec == .vorbis { throw PackError.unsupportedCodec("vorbis") }
        let plan = PackDecision.decide(source: source, step: step)
        switch plan {
        case .remux:
            let stream = try Self.demuxOpus(raw, container: source.container)
            if isCancelled() { throw PackError.cancelled }
            let out = FileNaming.temporaryURL(base: outputBase, ext: "caf")
            return try Self.removingOnFailure(out) {
                try CAFWriter.writeOpus(stream, to: out)
                return try Self.finish(out, plan: plan, codec: .opus, expectedSeconds: stream.durationSeconds, meter: nil,
                                       observer: observer, isCancelled: isCancelled)
            }

        case .passthrough:
            let playable: Set<AudioContainer> = [.mp4, .mp3, .caf]
            guard playable.contains(source.container) else {
                throw PackError.unsupportedCodec("\(source.codec.rawValue) in \(source.container.rawValue)")
            }
            let out = FileNaming.temporaryURL(base: outputBase, ext: Self.fileExtension(source.container))
            try? FileManager.default.removeItem(at: out)
            return try Self.removingOnFailure(out) {
                try FileManager.default.copyItem(at: raw, to: out)
                return try Self.finish(out, plan: plan, codec: source.codec,
                                       expectedSeconds: try AudioDuration.seconds(of: raw), meter: nil,
                                       observer: observer, isCancelled: isCancelled)
            }

        case .encode(let kbps):
            var input = raw
            var scratch: URL?
            var expected: Double?
            defer { if let scratch { try? FileManager.default.removeItem(at: scratch) } }
            if source.container == .webm || source.container == .ogg {
                guard source.codec == .opus else {
                    throw PackError.unsupportedCodec("\(source.codec.rawValue) in \(source.container.rawValue)")
                }
                // AVAudioFile не читает WebM/Ogg: сначала без потерь перекладываем пакеты в CAF.
                let stream = try Self.demuxOpus(raw, container: source.container)
                if isCancelled() { throw PackError.cancelled }
                let s = FileNaming.sourceScratchURL(base: outputBase)
                scratch = s   // до записи: если writeOpus бросит, defer всё равно уберёт недописанный файл
                try CAFWriter.writeOpus(stream, to: s)
                input = s
                // Эталон — длительность из демуксера, а не из только что записанного scratch (иначе проверка тавтологична).
                expected = stream.durationSeconds
            }
            let out = FileNaming.temporaryURL(base: outputBase, ext: "caf")
            return try Self.removingOnFailure(out) {
                let expectedSeconds = try expected ?? AudioDuration.seconds(of: input)
                let meter = LoudnessMeter()
                _ = try OpusEncoder.encode(source: input, to: out, kbps: kbps) { buffer in
                    meter.feed(buffer)
                    observer?.feed(buffer)
                }
                // Кодер не бросает из колбэка: перекодирование обрывается только после него (ограничение плана 19).
                if isCancelled() { throw PackError.cancelled }
                return try Self.finish(out, plan: plan, codec: .opus, expectedSeconds: expectedSeconds, meter: meter,
                                       observer: nil, isCancelled: isCancelled)
            }
        }
    }

    /// Выполняет body; при любой ошибке удаляет (недописанный) файл `url` и пробрасывает ошибку дальше.
    static func removingOnFailure<T>(_ url: URL, _ body: () throws -> T) rethrows -> T {
        do {
            return try body()
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// Замер громкости, размер; длительность проверяется по эталону (verify удаляет файл при расхождении).
    /// Без готового замера (remux, passthrough) выход декодируется один раз: громкость и наблюдатель — с одного прохода.
    /// isCancelled — между кусками PCM (план 05): `PackError.cancelled`, файл удалит `removingOnFailure`.
    static func finish(_ out: URL, plan: PackPlan, codec: Codec, expectedSeconds: Double,
                       meter: LoudnessMeter?, observer: PCMObserver?,
                       isCancelled: () -> Bool = { false }) throws -> PackedFile {
        let actual = try verify(out, expectedSeconds: expectedSeconds)
        let m: LoudnessMeter
        if let meter {
            m = meter
        } else {
            m = LoudnessMeter()
            try PCM48.forEachChunk(of: out) { buffer in
                if isCancelled() { throw PackError.cancelled }
                m.feed(buffer)
                observer?.feed(buffer)
            }
        }
        let lufs = m.integratedLUFS
        return PackedFile(url: out, plan: plan, codec: codec, sizeBytes: try FileSize.bytes(out),
                          durationSeconds: actual, loudnessLUFS: lufs, peakDBFS: m.peakDBFS,
                          gainDB: lufs.map(LoudnessMeter.gainDB(integratedLUFS:)) ?? 0)
    }

    /// Короче этого файл считается пустым (оборванная загрузка, один init-сегмент).
    static let minDurationSeconds = 0.1

    /// |Δ длительности| ≤ 50 мс и длительность ≥ 0,1 с, иначе файл удаляется и бросается verificationFailed.
    static func verify(_ out: URL, expectedSeconds: Double) throws -> Double {
        let actual: Double
        do {
            actual = try AudioDuration.seconds(of: out)
        } catch {
            try? FileManager.default.removeItem(at: out)
            throw error
        }
        guard actual >= minDurationSeconds, abs(actual - expectedSeconds) <= QualityLadder.verifyToleranceSeconds else {
            try? FileManager.default.removeItem(at: out)
            throw PackError.verificationFailed(expected: expectedSeconds, actual: actual)
        }
        return actual
    }

    static func demuxOpus(_ url: URL, container: AudioContainer) throws -> OpusStream {
        switch container {
        case .webm:
            return try WebMOpusDemuxer.demux(url: url)
        case .ogg:
            return try OggOpusDemuxer.demux(url: url)
        default:
            throw PackError.unsupportedCodec("opus in \(container.rawValue)")
        }
    }

    static func fileExtension(_ container: AudioContainer) -> String {
        switch container {
        case .mp4: "m4a"
        case .mp3: "mp3"
        case .caf: "caf"
        case .flac: "flac"
        case .wav: "wav"
        case .webm: "webm"
        case .ogg: "ogg"
        }
    }
}
