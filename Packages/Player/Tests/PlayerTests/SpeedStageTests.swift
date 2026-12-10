import AVFoundation
import Testing
@testable import Player

/// План 26: хвост графа под скорость подкастов (`SpeedStage.wire` — тот же код, что у `LocalEngine.configure`).
/// 1× — узла скорости в графе нет: выход бит в бит как у графа до плана 26 (музыка не обрабатывается), и после
/// переключения с 1,5× обратно — тоже; 1,5× — обработка: звук есть, он другой; 2× кусками по 4096 — без ошибки.
@MainActor
struct SpeedStageTests {
    static let rate = 48_000.0
    static let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!

    /// Детерминированный шум: «музыка», с которой нельзя совпасть случайно.
    static func noise(frames: Int) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        var x: UInt32 = 0x9E37_79B9
        for c in 0..<2 {
            for i in 0..<frames {
                x = x &* 1_664_525 &+ 1_013_904_223
                buffer.floatChannelData![c][i] = (Float(x >> 8) / Float(1 << 24) - 0.5) * 0.8
            }
        }
        return buffer
    }

    /// Ручной рендер: player → хвост (`wire` по rates, по порядку; пусто — player → микшер напрямую, граф до плана 26).
    /// Каналы подряд.
    static func render(rates: [Double], frames: Int, chunk: Int) throws -> (samples: [Float], wired: Bool) {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let node = AVAudioUnitTimePitch()
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
        engine.attach(player)
        engine.attach(node)
        if rates.isEmpty {
            engine.connect(player, to: engine.mainMixerNode, format: format)
        }
        for rate in rates {
            SpeedStage.wire(engine, from: player, through: node, rate: rate, format: format)
        }
        let wired = SpeedStage.isWired(node, in: engine)
        try engine.start()
        player.scheduleBuffer(noise(frames: frames * 3), at: nil)
        player.play()
        let out = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4_096)!
        var left: [Float] = [], right: [Float] = []
        var remaining = frames
        while remaining > 0 {
            let n = min(chunk, remaining)
            let status = try engine.renderOffline(AVAudioFrameCount(n), to: out)
            #expect(status == .success)
            left += UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength))
            right += UnsafeBufferPointer(start: out.floatChannelData![1], count: Int(out.frameLength))
            remaining -= n
        }
        engine.stop()
        return (left + right, wired)
    }

    static func rms(_ samples: [Float]) -> Float {
        (samples.reduce(0) { $0 + $1 * $1 } / Float(max(1, samples.count))).squareRoot()
    }

    @Test func oneXIsOutOfGraphBitExact() throws {
        let reference = try Self.render(rates: [], frames: 48_000, chunk: 512)
        let oneX = try Self.render(rates: [1], frames: 48_000, chunk: 512)
        #expect(!oneX.wired)
        #expect(oneX.samples.count == reference.samples.count)
        #expect(oneX.samples == reference.samples, "1× — бит в бит, узел музыку не обрабатывает")
        #expect(Self.rms(reference.samples) > 0.1)
        // С 1,5× обратно на 1× (прежние связи сняты, вход микшера свободен) — снова бит в бит.
        let back = try Self.render(rates: [1.5, 1], frames: 48_000, chunk: 512)
        #expect(!back.wired)
        #expect(back.samples == reference.samples)
    }

    @Test func otherSpeedsProcessWithoutGaps() throws {
        let reference = try Self.render(rates: [], frames: 48_000, chunk: 512)
        let faster = try Self.render(rates: [1.5], frames: 48_000, chunk: 512)
        #expect(faster.wired)
        #expect(faster.samples != reference.samples)
        #expect(Self.rms(Array(faster.samples.suffix(24_000))) > 0.05, "звук идёт, не тишина")
        // 2× кусками по 4096: узел тянет у источника вдвое больше — без ошибки рендера.
        let double = try Self.render(rates: [1, 2], frames: 4_096 * 6, chunk: 4_096)
        #expect(double.wired)
        #expect(Self.rms(Array(double.samples.suffix(8_192))) > 0.05)
    }

    @Test func rateIsClampedAndOneXBypasses() {
        #expect(SpeedStage.clamped(3) == 2 && SpeedStage.clamped(0.1) == 0.5 && SpeedStage.clamped(.nan) == 1)
        let node = AVAudioUnitTimePitch()
        SpeedStage.apply(0.8, to: node)
        #expect(!node.bypass && abs(node.rate - 0.8) < 1e-6 && node.pitch == 0)
        SpeedStage.apply(1, to: node)
        #expect(node.bypass && node.rate == 1)
    }
}
