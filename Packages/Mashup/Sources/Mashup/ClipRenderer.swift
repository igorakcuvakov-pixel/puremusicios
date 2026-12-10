import AVFoundation
import CryptoKit
import Foundation
import Library

/// Что звучит в клипе: отрезок источника, стемы, скорость и тон. Ключ кэша подготовленного звука:
/// гейн, фейды и переходы сюда не входят — их накладывает сведение, и правка гейна не пересчитывает клип.
public struct ClipAudioKey: Hashable, Sendable {
    public var fileVersionID: String
    /// Стемы по алфавиту; nil — весь трек.
    public var stems: [String]?
    public var inSeconds: Double
    public var outSeconds: Double
    public var rate: Double
    public var pitchSemitones: Int
    /// Стиль клипа или его дорожки (план 24), «запекается» в клип; nil — без стиля.
    public var style: StyleSetting?
    /// Сетка рубки в кадрах подготовленного клипа (из анализа источника) — только у стиля, которому она нужна.
    public var grid: StyleGrid?
    /// Стемовый пресет («Минус», «Акапелла»): клип — сумма стемов с гейнами вокала и музыки; nil — как есть.
    public var stemStyle: StyleSetting?

    public init(fileVersionID: String, stems: [String]?, inSeconds: Double, outSeconds: Double, rate: Double,
                pitchSemitones: Int, style: StyleSetting? = nil, grid: StyleGrid? = nil, stemStyle: StyleSetting? = nil) {
        self.fileVersionID = fileVersionID
        self.stems = stems?.sorted()
        self.inSeconds = inSeconds
        self.outSeconds = outSeconds
        self.rate = rate
        self.pitchSemitones = pitchSemitones
        // стемовый пресет — не «запекаемый» стиль, а гейны стемов
        self.style = style?.preset.needsStems == true ? nil : style
        self.grid = self.style?.preset.needsGrid == true ? grid : nil
        self.stemStyle = stemStyle?.preset.needsStems == true ? stemStyle : (style?.preset.needsStems == true ? style : nil)
    }

    public init(clip: MashupClip, style: StyleSetting? = nil, grid: StyleGrid? = nil, stemStyle: StyleSetting? = nil) {
        self.init(fileVersionID: clip.sourceFileVersionID, stems: clip.stems, inSeconds: clip.inSeconds,
                  outSeconds: clip.outSeconds, rate: clip.rate, pitchSemitones: clip.pitchSemitones, style: style,
                  grid: grid, stemStyle: stemStyle)
    }

    /// Гейны стемов клипа; nil — стемового пресета нет.
    public var stemMix: StyleParams.StemMix? { stemStyle?.params.stemMix }

    /// Какие стемы суммируются: выбранные в клипе, у стемового пресета без выбора — все четыре; nil — весь трек.
    public var stemNames: [String]? {
        if let stems { return stems }
        return stemStyle == nil ? nil : ["bass", "drums", "other", "vocals"]
    }

    /// Параметры стиля на клипе: темп держит проект, скорость пресета — сдвигом тона (`styleCents`).
    public var styleParams: StyleParams? { style?.params.forClip }

    /// Тон от скорости стиля, центы (Nightcore ×1,25 → +386).
    public var styleCents: Double { style?.params.pitchCents ?? 0 }

    /// Тон всего: полутоны клипа + скорость стиля, центы.
    public var totalCents: Double { Double(pitchSemitones * 100) + styleCents }

    /// Нужен ли растягиватель: скорость или тон отличаются от родных.
    public var isStretched: Bool { abs(rate - 1) > 1e-6 || abs(totalCents) > 1e-6 }

    /// Длина подготовленного клипа, кадры 48 кГц.
    public var outputFrames: Int {
        max(0, Int(((outSeconds - inSeconds) * MashupConstants.sampleRate / max(rate, 0.01)).rounded()))
    }

    /// Имя файла кэша: sha256 описания (микросекунды и миллионные доли скорости — без шума округления).
    var fileName: String {
        let stemsPart = stems?.joined(separator: "+") ?? "mix"
        var text = "clip-v1|\(fileVersionID)|\(stemsPart)|\(Int((inSeconds * 1e6).rounded()))|"
            + "\(Int((outSeconds * 1e6).rounded()))|\(Int((rate * 1e6).rounded()))|\(pitchSemitones)"
        // Без стиля имя как раньше: кэш, собранный до стилей, остаётся в силе.
        if let style { text += "|style=\(style.code)" }
        if let grid { text += "|grid=\(grid.code)" }
        if let stemStyle { text += "|stemmix=\(stemStyle.code)" }
        let digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        return String(digest.prefix(40)) + ".caf"
    }
}

/// Подготовка клипа (спека §3.5, «порядок обработки клипа»), не RT: файлы источника (весь трек или стемы) →
/// сумма → `AVAudioUnitTimePitch` (скорость, тон в центах) в офлайн-движке → CAF float32 48 кГц стерео в кэше.
///
/// Офлайн `AVAudioUnitTimePitch` сам компенсирует свою задержку (замер на Mac: атака на месте ±6 мс при
/// скорости 0,92–1,08 и тоне ±3), поэтому выход режется по ожидаемой длине без сдвига.
/// Без растяжения узла в цепочке нет: звук копируется как есть (с пересэмплингом стемов 44,1 → 48 кГц).
public final class ClipRenderer: Sendable {
    public static var defaultCacheDirectory: URL {
        URL.cachesDirectory.appending(path: "MashupClips", directoryHint: .isDirectory)
    }

    public let cacheDirectory: URL

    public init(cacheDirectory: URL = ClipRenderer.defaultCacheDirectory) {
        self.cacheDirectory = cacheDirectory
    }

    /// Готовый клип в кэше или nil.
    public func cachedURL(_ key: ClipAudioKey) -> URL? {
        let url = cacheDirectory.appending(path: key.fileName)
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
    }

    /// Подготовить клип (из кэша — сразу). Синхронный: вызывать не с главного потока. `gains` — по источнику
    /// (стемовый пресет: вокал и музыка); nil — все 1.
    public func render(_ key: ClipAudioKey, sources: [URL], gains: [Float]? = nil, title: String,
                       isCancelled: @Sendable () -> Bool = { false }) throws -> URL {
        if let cached = cachedURL(key) {
            try? FileManager.default.setAttributes([.modificationDate: Date()],
                                                   ofItemAtPath: cached.path(percentEncoded: false))
            return cached
        }
        guard !sources.isEmpty, key.outputFrames > 0 else {
            throw MashupError.clipFailed(title: title, detail: "пустой отрезок")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let final = cacheDirectory.appending(path: key.fileName)
        let temp = cacheDirectory.appending(path: ".work-\(UUID().uuidString).caf")
        let styled = cacheDirectory.appending(path: ".work-\(UUID().uuidString)-style.caf")
        do {
            try Self.renderFile(key, sources: sources, gains: gains, title: title, to: temp, isCancelled: isCancelled)
            if let params = key.styleParams, params.hasProcessor || params.reverb != nil || params.hasBed {
                try Self.applyStyle(params, grid: key.grid, from: temp, to: styled, title: title, isCancelled: isCancelled)
                try fm.removeItem(at: temp)
                try fm.moveItem(at: styled, to: temp)
            }
            if fm.fileExists(atPath: final.path(percentEncoded: false)) { try fm.removeItem(at: final) }
            try fm.moveItem(at: temp, to: final)
            return final
        } catch {
            try? fm.removeItem(at: temp)
            try? fm.removeItem(at: styled)
            if let mashup = error as? MashupError { throw mashup }
            throw MashupError.clipFailed(title: title, detail: error.localizedDescription)
        }
    }

    static let format = AVAudioFormat(standardFormatWithSampleRate: MashupConstants.sampleRate, channels: 2)!

    static func renderFile(_ key: ClipAudioKey, sources: [URL], gains: [Float]? = nil, title: String, to url: URL,
                           isCancelled: () -> Bool) throws {
        let format = Self.format
        let engine = AVAudioEngine()
        let sum = AVAudioMixerNode()
        engine.attach(sum)
        var segments: [(AVAudioPlayerNode, AVAudioFile, AVAudioFramePosition, AVAudioFrameCount)] = []
        for (index, source) in sources.enumerated() {
            let file: AVAudioFile
            do {
                file = try AVAudioFile(forReading: source)
            } catch {
                throw MashupError.unreadableSource(title: title, detail: error.localizedDescription)
            }
            let rate = file.processingFormat.sampleRate
            let start = max(0, AVAudioFramePosition((key.inSeconds * rate).rounded()))
            let end = min(file.length, AVAudioFramePosition((key.outSeconds * rate).rounded()))
            guard end > start else { continue }
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: sum, format: file.processingFormat)
            if let gains, index < gains.count { player.volume = gains[index] }
            segments.append((player, file, start, AVAudioFrameCount(end - start)))
        }
        guard !segments.isEmpty else {
            throw MashupError.clipFailed(title: title, detail: "отрезок за концом трека")
        }
        if key.isStretched {
            let stretcher = AVAudioUnitTimePitch()
            stretcher.rate = Float(key.rate)
            stretcher.pitch = Float(key.totalCents)
            stretcher.overlap = MashupConstants.timePitchOverlap
            engine.attach(stretcher)
            engine.connect(sum, to: stretcher, format: format)
            engine.connect(stretcher, to: engine.mainMixerNode, format: format)
        } else {
            engine.connect(sum, to: engine.mainMixerNode, format: format)
        }
        let chunk: AVAudioFrameCount = 4_096
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: chunk)
        try engine.start()
        defer { engine.stop() }
        for (player, file, start, count) in segments {
            player.scheduleSegment(file, startingFrame: start, frameCount: count, at: nil)
            player.play()
        }

        let out = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32,
                                  interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: chunk) else {
            throw MashupError.clipFailed(title: title, detail: "нет памяти под буфер")
        }
        let total = key.outputFrames
        var written = 0
        var stalls = 0
        while written < total {
            if isCancelled() { throw MashupError.cancelled }
            let frames = AVAudioFrameCount(min(Int(chunk), total - written))
            let status = try engine.renderOffline(frames, to: buffer)
            switch status {
            case .success:
                guard buffer.frameLength > 0 else {
                    stalls += 1
                    if stalls > 100 { throw MashupError.clipFailed(title: title, detail: "движок не отдаёт звук") }
                    continue
                }
                try out.write(from: buffer)
                written += Int(buffer.frameLength)
            case .insufficientDataFromInputNode, .cannotDoInCurrentContext:
                stalls += 1
                if stalls > 100 { throw MashupError.clipFailed(title: title, detail: "движок не отдаёт звук") }
            case .error:
                throw MashupError.clipFailed(title: title, detail: "ошибка офлайн-рендера")
            @unknown default:
                throw MashupError.clipFailed(title: title, detail: "ошибка офлайн-рендера")
            }
        }
        out.close()
    }

    /// Проход стиля по готовому клипу (план 24): Swift-звенья → реверб → подложка; длина та же (хвост реверба
    /// срезается краем клипа, у края — анти-щелчок сведения). Вращение 8D — от начала клипа, оборот 10 с; рубка —
    /// по сетке анализа источника (`grid`).
    static func applyStyle(_ params: StyleParams, grid: StyleGrid? = nil, from input: URL, to output: URL, title: String,
                           isCancelled: () -> Bool) throws {
        do {
            let processor = params.hasProcessor ? StyleProcessor(params: params, grid: grid) : nil
            let source = try FileContentSource(url: input, processor: processor)
            var clipParams = params
            clipParams.speed = 1
            clipParams.reverb?.tailSeconds = 0
            try StyleRenderer.render(source: source, contentFrames: source.frames, params: clipParams, limited: false,
                                     to: output, isCancelled: isCancelled)
        } catch let error as MashupError {
            throw error
        } catch {
            throw MashupError.clipFailed(title: title, detail: "стиль: \(error.localizedDescription)")
        }
    }

    /// Кэш не больше `capBytes`: удаляются давно не использованные клипы, кроме `keeping` (имена файлов).
    public func trimCache(capBytes: Int64 = MashupConstants.clipCacheCapBytes, keeping: Set<String> = []) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: cacheDirectory,
                                                      includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
        else { return }
        var files = urls.compactMap { url -> (URL, Int64, Date)? in
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else {
                return nil
            }
            return (url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }
        var total = files.reduce(0) { $0 + $1.1 }
        guard total > capBytes else { return }
        files.sort { $0.2 < $1.2 }
        for (url, size, _) in files where total > capBytes && !keeping.contains(url.lastPathComponent) {
            if (try? fm.removeItem(at: url)) != nil { total -= size }
        }
    }

    /// Удалить кэш клипов целиком.
    public func clearCache() {
        try? FileManager.default.removeItem(at: cacheDirectory)
    }
}

extension ClipAudioKey {
    /// Имя файла кэша — для `trimCache(keeping:)`.
    public var cacheFileName: String { fileName }
}
