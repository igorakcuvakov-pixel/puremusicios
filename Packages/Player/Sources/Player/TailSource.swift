import AVFoundation
import Core
import Foundation

/// Хвост уходящего на переходе (план 12): кадры уходящего с кадра ухода — прямые или растянутые по темпу. Читается
/// на очереди актора `LocalEngine` (не в RT), по куску на буфер входящего.
protocol TailSource: AnyObject {
    /// Следующие count кадров хвоста в buffer с кадра 0 (каналы — формата движка); не хватило — тишина.
    func read(into buffer: AVAudioPCMBuffer, count: Int)
    /// Хвост отзвучал или снят (конец наложения, стоп, пауза, перемотка, правка очереди): отпустить запись потока и
    /// растяжитель сразу, не дожидаясь ARC. Дальше `read` даёт тишину. Повторно — ничего.
    func close()
}

enum TailSeek {
    /// Чтение file — с кадра frame. Файлу с внешней предкруткой (AVAudioFile с Opus) 160 мс до кадра читаются и
    /// выбрасываются, как в `LocalEngine.enqueue`; поток делает предкрутку сам (от Cue).
    static func seek(_ file: any EngineAudio, to frame: Int64) {
        guard file.needsPreroll, frame > 0 else {
            file.framePosition = frame
            return
        }
        let start = max(0, frame - Int64(LocalEngine.prerollSeconds * file.processingFormat.sampleRate))
        file.framePosition = start
        if frame > start, let scratch = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                           frameCapacity: AVAudioFrameCount(frame - start)) {
            try? file.read(into: scratch, frameCount: AVAudioFrameCount(frame - start))
        }
        file.framePosition = frame
    }

    static func silence(_ buffer: AVAudioPCMBuffer, from start: Int, to end: Int) {
        guard let d = buffer.floatChannelData, end > start else { return }
        for ch in 0..<Int(buffer.format.channelCount) { (d[ch] + start).update(repeating: 0, count: end - start) }
    }
}

/// Хвост потока держит его запись (план 19): свой клиент записи, пока хвост звучит, — LRU хранилища её не вытеснит.
/// Клиент воспроизведения уходящего `PlayerEngine.releaseUnneeded` закрывает сразу после стыка, а хвост звучит ещё до
/// 20 с. Файлу библиотеки держать нечего. Отпускается детерминированно: `release()` из `TailSource.close()` — в конце
/// наложения и при любом снятии шкалы (стоп, пауза, перемотка, «вперёд»/«назад», правка очереди); deinit — страховка.
/// Дольше наложения (≤ 20 с) и запаса пула (≈ 2 с) клиент не живёт, LRU вытеснит запись на следующем проходе.
final class TailPin {
    private var handle: ByteHandle?

    init(_ item: LocalEngine.Item) {
        handle = item.stream?.entry.open(nil, priority: .playback)
    }

    func release() {
        handle?.close()
        handle = nil
    }

    deinit { handle?.close() }
}

extension LocalEngine.Item {
    /// Файл библиотеки или поток, скачанный целиком: такой можно читать вторым читателем и вперёд на 20 с.
    var isWhole: Bool { stream?.entry.isComplete ?? true }
}

/// Хвост без растяжения: тот же файл вторым читателем с кадра ухода.
final class DirectTail: TailSource {
    private let file: any EngineAudio
    private let pin: TailPin?
    private var failed = false

    init(file: any EngineAudio, from frame: Int64, pin: TailPin? = nil) {
        self.file = file
        self.pin = pin
        TailSeek.seek(file, to: frame)
    }

    func read(into buffer: AVAudioPCMBuffer, count: Int) {
        var got = 0
        if !failed, count > 0 {
            do {
                try file.read(into: buffer, frameCount: AVAudioFrameCount(count))
                got = Int(buffer.frameLength)
            } catch {
                failed = true                         // файл пропал посреди перехода: дальше тишина, входящий один
            }
        }
        TailSeek.silence(buffer, from: got, to: count)
        buffer.frameLength = AVAudioFrameCount(count)
    }

    func close() {
        failed = true
        pin?.release()
    }
}

/// Хвост не открылся: тишина — входящий входит по своей кривой.
final class SilentTail: TailSource {
    func read(into buffer: AVAudioPCMBuffer, count: Int) {
        TailSeek.silence(buffer, from: 0, to: count)
        buffer.frameLength = AVAudioFrameCount(count)
    }

    func close() {}
}

/// Хвост с подгонкой темпа: офлайн `AVAudioEngine` (ручной рендер) — AVAudioPlayerNode → Varispeed(ρ/q) →
/// TimePitch(q) → микшер. TimePitch (overlap 8) держит скорость только на сетке 1/512 — q = round(512·ρ)/512 (замер
/// задачи 4: при ρ = 32/31 он играл 1,033203, и доли уплывали на 14 мс за 15 с); остаток ρ/q (≤ 0,1 %, ≤ 1,7 цента
/// высоты) доводит Varispeed — итог ровно ρ. Вход — с кадра ухода − 4096 (растяжитель успевает сойтись); первые
/// round(4096/ρ) + задержка цепочки кадров выхода выбрасываются; первые 256 — сшиваются с прямым звуком (фаза вокодера
/// в начале не та, что у только что звучавшего уходящего).
final class TimePitchTail: TailSource {
    static let leadInFrames: Int64 = 4_096
    static let spliceFrames = 256
    static let overlap: Float = 8
    static let inputChunk: AVAudioFrameCount = 16_384
    static let renderChunk: AVAudioFrameCount = 4_096

    /// Скорость TimePitch на его сетке.
    static func quantized(_ rate: Double) -> Double { (512 * rate).rounded() / 512 }

    /// Задержка цепочки сверх подводки, кадры выхода: замер щелчками (задача 4) — 11 при ρ = 0,94, 49 при 1,0,
    /// 70 при 1,0323, 85 при 1,059; по прямой, ошибка ≤ 10 кадров.
    static func alignmentFrames(rate: Double) -> Int { Int((49 + 622 * (rate - 1)).rounded()) }

    private let file: any EngineAudio
    private let pin: TailPin?
    private let rate: Double
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let rendered: AVAudioPCMBuffer
    private let splice: AVAudioPCMBuffer
    private let inputStart: Int64
    private var fed: Int64
    private var inputEnded = false
    private var renderedTotal: Int64 = 0
    private var discard: Int
    private var pendingStart = 0
    private var delivered = 0
    private var closed = false

    init(file: any EngineAudio, exit: Int64, rate: Double, pin: TailPin? = nil) throws {
        let format = file.processingFormat
        guard let rendered = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.renderChunk),
              let splice = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Self.spliceFrames)) else {
            throw PlayerError.unplayable(trackID: "tail")
        }
        // Прямые кадры для сшивки — до того, как читатель уйдёт на подводку.
        TailSeek.seek(file, to: exit)
        try file.read(into: splice, frameCount: AVAudioFrameCount(Self.spliceFrames))
        TailSeek.silence(splice, from: Int(splice.frameLength), to: Self.spliceFrames)
        let inputStart = max(0, exit - Self.leadInFrames)
        TailSeek.seek(file, to: inputStart)
        let q = Self.quantized(rate)
        let varispeed = AVAudioUnitVarispeed()
        varispeed.rate = Float(rate / q)
        let timePitch = AVAudioUnitTimePitch()
        timePitch.rate = Float(q)
        timePitch.pitch = 0
        timePitch.overlap = Self.overlap
        engine.attach(player)
        engine.attach(varispeed)
        engine.attach(timePitch)
        engine.connect(player, to: varispeed, format: format)
        engine.connect(varispeed, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: Self.renderChunk)
        try engine.start()
        player.play()
        self.file = file
        self.pin = pin
        self.rate = rate
        self.rendered = rendered
        self.splice = splice
        self.inputStart = inputStart
        fed = inputStart
        discard = Int((Double(exit - inputStart) / rate).rounded()) + Self.alignmentFrames(rate: rate)
    }

    deinit {
        player.stop()
        engine.stop()
    }

    func close() {
        guard !closed else { return }
        closed = true
        player.stop()
        engine.stop()
        pin?.release()
    }

    func read(into buffer: AVAudioPCMBuffer, count: Int) {
        guard !closed else {
            TailSeek.silence(buffer, from: 0, to: count)
            buffer.frameLength = AVAudioFrameCount(count)
            return
        }
        guard let out = buffer.floatChannelData, let src = rendered.floatChannelData,
              let direct = splice.floatChannelData else { return }
        let channels = Int(buffer.format.channelCount)
        var filled = 0
        while filled < count {
            if pendingStart >= Int(rendered.frameLength) {
                guard renderMore() else { break }
                continue
            }
            let n = min(count - filled, Int(rendered.frameLength) - pendingStart)
            for ch in 0..<channels {
                let s = src[min(ch, Int(rendered.format.channelCount) - 1)] + pendingStart
                let d = out[ch] + filled
                d.update(from: s, count: n)
                // Сшивка: первые 256 кадров — от прямого звука к растянутому, линейно.
                var k = 0
                while k < n, delivered + k < Self.spliceFrames {
                    let w = (Float(delivered + k) + 0.5) / Float(Self.spliceFrames)
                    d[k] = (1 - w) * direct[ch][delivered + k] + w * d[k]
                    k += 1
                }
            }
            pendingStart += n
            filled += n
            delivered += n
        }
        TailSeek.silence(buffer, from: filled, to: count)
        buffer.frameLength = AVAudioFrameCount(count)
    }

    /// Следующий кусок растяжителя; вход — наперёд на (отрисовано + кусок + подводка) · ρ + кусок входа.
    private func renderMore() -> Bool {
        let need = inputStart + Int64((Double(renderedTotal + Int64(Self.renderChunk) + Self.leadInFrames) * rate)
            .rounded(.up)) + Int64(Self.inputChunk)
        while fed < need, !inputEnded {
            guard let chunk = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: Self.inputChunk),
                  (try? file.read(into: chunk, frameCount: Self.inputChunk)) != nil, chunk.frameLength > 0 else {
                inputEnded = true                     // конец файла или сбой: растяжитель доиграет поданное, дальше тишина
                break
            }
            player.scheduleBuffer(chunk, completionHandler: nil)
            fed += Int64(chunk.frameLength)
        }
        guard let status = try? engine.renderOffline(Self.renderChunk, to: rendered), status == .success,
              rendered.frameLength > 0 else { return false }
        renderedTotal += Int64(rendered.frameLength)
        pendingStart = min(discard, Int(rendered.frameLength))
        discard -= pendingStart
        return true
    }
}
