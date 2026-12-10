import AVFoundation
import Foundation

/// AU-часть стиля: varispeed и реверб. В графе живого превью стоят всегда (выключенные — bypass), поэтому смена
/// пресета и «Силы» — только параметры.
struct StyleRack {
    let varispeed = AVAudioUnitVarispeed()
    let reverb = AVAudioUnitReverb()

    init() {
        apply(nil)
    }

    /// Параметры стиля мастера; nil — всё выключено.
    func apply(_ params: StyleParams?) {
        let speed = params?.speed ?? 1
        if abs(speed - 1) > 1e-9 {
            varispeed.rate = Float(speed)
            varispeed.bypass = false
        } else {
            varispeed.bypass = true
            varispeed.rate = 1
        }
        if let reverb = params?.reverb {
            self.reverb.loadFactoryPreset(reverb.room.preset)
            self.reverb.wetDryMix = Float(reverb.wetPercent)
            self.reverb.bypass = false
        } else {
            // и обход, и сухой звук: обход на неготовом AU может опоздать на цикл — сухой реверб звучит как без него
            self.reverb.wetDryMix = 0
            self.reverb.bypass = true
        }
    }
}

/// Источник контента для офлайн-рендера стиля: сведение (`MixSession`) или готовый клип с обработкой.
protocol StyleContentSource: AnyObject {
    /// Следующие кадры контента в `buffer` (48 кГц стерео); 0 — конец.
    func render(into buffer: AVAudioPCMBuffer) throws -> Int
}

extension MixSession: StyleContentSource {}

/// Подготовленный клип (CAF float32 48 кГц) → Swift-звенья стиля, кусками.
final class FileContentSource: StyleContentSource {
    let file: AVAudioFile
    let processor: StyleProcessor?
    private var position = 0

    init(url: URL, processor: StyleProcessor?) throws {
        file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        self.processor = processor
    }

    var frames: Int { Int(file.length) }

    func render(into buffer: AVAudioPCMBuffer) throws -> Int {
        let n = min(Int(buffer.frameCapacity), frames - position)
        guard n > 0 else {
            buffer.frameLength = 0
            return 0
        }
        file.framePosition = AVAudioFramePosition(position)
        try file.read(into: buffer, frameCount: AVAudioFrameCount(n))
        let got = Int(buffer.frameLength)
        guard got > 0, let data = buffer.floatChannelData else { return 0 }
        if buffer.format.channelCount < 2 {
            // моно-клип не бывает (клипы — стерео), но на всякий случай
            return got
        }
        processor?.process(data[0], data[1], count: got, at: position)
        position += got
        return got
    }
}

/// Офлайн-рендер стиля (план 24): контент (сведение или клип, уже со Swift-звеньями) → плеер → varispeed → реверб →
/// выход (ручной офлайн-режим движка) → + подложка (треск, по кадру выхода) → лимитер −1 dBFS (как у сведения
/// миксапа) → CAF float32 48 кГц.
/// Длина — `StyleTiming.outputFrames`: контент / скорость + хвост реверба; последние 100 мс хвоста — затухание.
/// Плеер получает куски синхронно, с запасом впереди того, что съел varispeed.
enum StyleRenderer {
    static let chunk = MashupConstants.previewBufferFrames

    /// Записать результат в `url`; возвращает число кадров выхода.
    @discardableResult
    static func render(source: StyleContentSource, contentFrames: Int, params: StyleParams, limited: Bool,
                       masterGain: Float = 1, to url: URL, isCancelled: () -> Bool = { false },
                       progress: (Double) -> Void = { _ in }) throws -> Int {
        let format = ClipRenderer.format
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        var last: AVAudioNode = player
        if abs(params.speed - 1) > 1e-9 {
            let varispeed = AVAudioUnitVarispeed()
            varispeed.rate = Float(params.speed)
            engine.attach(varispeed)
            engine.connect(last, to: varispeed, format: format)
            last = varispeed
        }
        if let room = params.reverb {
            let reverb = AVAudioUnitReverb()
            reverb.loadFactoryPreset(room.room.preset)
            reverb.wetDryMix = Float(room.wetPercent)
            engine.attach(reverb)
            engine.connect(last, to: reverb, format: format)
            last = reverb
        }
        engine.connect(last, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = masterGain
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: AVAudioFrameCount(chunk))
        try engine.start()
        defer { engine.stop() }

        let total = StyleTiming.outputFrames(contentFrames: contentFrames, params: params)
        let fadeFrames = params.tailSeconds > 0 ? Int(0.1 * MashupConstants.sampleRate) : 0
        let out = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32,
                                  interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                            frameCapacity: AVAudioFrameCount(chunk)) else {
            throw MashupError.mixFailed("нет памяти под буфер")
        }
        var limiter = Limiter()
        let bed = params.crackle.map { CrackleBed($0) }
        var scheduled = 0
        var sourceDone = false
        var written = 0
        var stalls = 0
        player.play()
        while written < total {
            if isCancelled() { throw MashupError.cancelled }
            // запас впереди: контент, нужный следующему куску выхода, + 3 куска
            let need = Int(Double(written + chunk) * params.speed) + 3 * chunk
            while !sourceDone, scheduled < need {
                guard let piece = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk)) else {
                    throw MashupError.mixFailed("нет памяти под буфер")
                }
                let n = try source.render(into: piece)
                if n == 0 {
                    sourceDone = true
                } else {
                    player.scheduleBuffer(piece)
                    scheduled += n
                }
            }
            let frames = AVAudioFrameCount(min(chunk, total - written))
            let status = try engine.renderOffline(frames, to: buffer)
            switch status {
            case .success:
                let n = Int(buffer.frameLength)
                guard n > 0, let data = buffer.floatChannelData else {
                    stalls += 1
                    if stalls > 100 { throw MashupError.mixFailed("движок не отдаёт звук") }
                    continue
                }
                let left = data[0], right = data[1]
                for i in 0..<n {
                    if !left[i].isFinite { left[i] = 0 }
                    if !right[i].isFinite { right[i] = 0 }
                }
                bed?.add(left, right, count: n, at: written, fadeOutEnd: total)
                for i in 0..<n {
                    var l = left[i], r = right[i]
                    let fromEnd = total - (written + i)
                    if fromEnd < fadeFrames {
                        let g = Float(fromEnd) / Float(fadeFrames)
                        l *= g
                        r *= g
                    }
                    if limited { limiter.process(&l, &r) }
                    left[i] = l
                    right[i] = r
                }
                try out.write(from: buffer)
                written += n
                progress(Double(written) / Double(max(total, 1)))
            case .insufficientDataFromInputNode, .cannotDoInCurrentContext:
                stalls += 1
                if stalls > 100 { throw MashupError.mixFailed("движок не отдаёт звук") }
            case .error:
                throw MashupError.mixFailed("ошибка офлайн-рендера стиля")
            @unknown default:
                throw MashupError.mixFailed("ошибка офлайн-рендера стиля")
            }
        }
        out.close()
        return written
    }
}

/// Лимитер сведения миксапа (−1 dBFS, мгновенная атака, отпускание 150 мс) отдельным звеном.
struct Limiter {
    private var gain: Float = 1
    private let ceiling = Float(pow(10, MashupConstants.limiterCeilingDB / 20))
    private let release = Float(1 - exp(-1 / (MashupConstants.limiterReleaseSeconds * MashupConstants.sampleRate)))

    @inline(__always)
    mutating func process(_ l: inout Float, _ r: inout Float) {
        let peak = max(abs(l), abs(r))
        let target = peak > ceiling ? ceiling / peak : 1
        if target < gain { gain = target } else { gain += (target - gain) * release }
        l *= gain
        r *= gain
    }
}
