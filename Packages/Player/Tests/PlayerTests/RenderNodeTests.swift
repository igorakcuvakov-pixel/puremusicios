import AVFoundation
import CPlayer
import Testing

/// Узел PLRenderUnit офлайн (ручной рендер AVAudioEngine): шкала сегментов, стык, позиция, уход — по кадрам.
@MainActor
struct RenderNodeTests {
    static let rate = 48_000.0

    /// Обработчик-метка: пишет в канал 0 номер кадра элемента (+ 1000 × ctx-метка), канал 1 не трогает.
    static let stamp: pl_process_fn = { ctx, ch, _, frames, itemFrame, _ in
        let mark = Float(Int(bitPattern: ctx) & 0xF) * 1_000
        guard let out = ch?[0] else { return }
        for i in 0..<Int(frames) { out[i] = mark + Float(itemFrame + Int64(i)) }
    }

    @MainActor struct Rig {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let unit: AVAudioUnitEffect
        let state: OpaquePointer
        let format = AVAudioFormat(standardFormatWithSampleRate: RenderNodeTests.rate, channels: 2)!

        init() throws {
            PLRenderUnit.registerOnce()
            unit = AVAudioUnitEffect(audioComponentDescription: PLRenderUnit.componentDescription())
            state = (unit.auAudioUnit as! PLRenderUnit).state
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
            engine.attach(player)
            engine.attach(unit)
            engine.connect(player, to: unit, format: format)
            engine.connect(unit, to: engine.mainMixerNode, format: format)
            try engine.start()
        }

        /// Буфер с постоянным значением value, frames кадров.
        func constant(_ value: Float, frames: Int) -> AVAudioPCMBuffer {
            let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
            b.frameLength = AVAudioFrameCount(frames)
            for c in 0..<2 { for i in 0..<frames { b.floatChannelData![c][i] = value } }
            return b
        }

        @discardableResult
        func publish(anchor: Int64, _ segments: [pl_segment]) -> UInt32 {
            var t = pl_timeline()
            t.anchor_node = anchor
            t.count = UInt32(segments.count)
            withUnsafeMutablePointer(to: &t.seg) { tuple in
                tuple.withMemoryRebound(to: pl_segment.self, capacity: Int(PL_MAX_SEGMENTS)) { p in
                    for (i, s) in segments.enumerated() { p[i] = s }
                }
            }
            return pl_publish(state, &t)
        }

        /// Отрендерить frames кадров кусками по chunk; вернуть каналы 0 и 1.
        func render(_ frames: Int, chunk: Int = 512) throws -> ([Float], [Float]) {
            let out = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096)!
            var left = [Float](), right = [Float]()
            var remaining = frames
            while remaining > 0 {
                let n = min(chunk, remaining)
                let status = try engine.renderOffline(AVAudioFrameCount(n), to: out)
                #expect(status == .success)
                left += UnsafeBufferPointer(start: out.floatChannelData![0], count: n)
                right += UnsafeBufferPointer(start: out.floatChannelData![1], count: n)
                remaining -= n
            }
            return (left, right)
        }

        var position: pl_position {
            var p = pl_position()
            _ = pl_position_read(state, &p)
            return p
        }
    }

    /// Стык A → B ровно на кадре: громкость каждого сегмента своя, обработчик получает кадр элемента.
    @Test func joinIsSampleExact() throws {
        let rig = try Rig()
        pl_state_set_process(rig.state, Self.stamp)
        let a = 3_000, b = 2_000, anchor: Int64 = 1_024
        rig.player.scheduleBuffer(rig.constant(0.5, frames: a))
        rig.player.scheduleBuffer(rig.constant(0.5, frames: b))
        let ctxA = UnsafeMutableRawPointer(bitPattern: 1), ctxB = UnsafeMutableRawPointer(bitPattern: 2)
        rig.publish(anchor: anchor, [
            pl_segment(token: 1, player_start: 0, frames: Int64(a), item_offset: 0, gain: 1, ctx: ctxA),
            pl_segment(token: 2, player_start: Int64(a), frames: Int64(b), item_offset: 0, gain: 1, ctx: ctxB),
        ])
        rig.player.play(at: AVAudioTime(sampleTime: anchor, atRate: Self.rate))
        let (left, _) = try rig.render(Int(anchor) + a + b + 512)
        let start = Int(anchor)
        let level = 480                                    // плавный вход 10 мс: сравниваем после него
        for i in level..<a { #expect(left[start + i] == 1_000 + Float(i)) }
        for i in 0..<b { #expect(left[start + a + i] == 2_000 + Float(i)) }     // стык ровно на кадре a
        let p = rig.position
        #expect(p.token == 2)
        #expect(p.item_frame == Int64(b))
        #expect(p.item_frames == Int64(b))
        #expect(p.sample_rate == Self.rate)
    }

    /// Без обработчика сегмент ставит свою громкость; до якоря — тишина; после последнего — тишина.
    @Test func gainPerSegmentWithoutProcessor() throws {
        let rig = try Rig()
        let anchor: Int64 = 512
        rig.player.scheduleBuffer(rig.constant(0.8, frames: 2_000))
        rig.player.scheduleBuffer(rig.constant(0.8, frames: 2_000))
        rig.publish(anchor: anchor, [
            pl_segment(token: 1, player_start: 0, frames: 2_000, item_offset: 0, gain: 1, ctx: nil),
            pl_segment(token: 2, player_start: 2_000, frames: 2_000, item_offset: 0, gain: 0.5, ctx: nil),
        ])
        rig.player.play(at: AVAudioTime(sampleTime: anchor, atRate: Self.rate))
        let (left, right) = try rig.render(5_000)
        #expect(left[..<Int(anchor)].allSatisfy { $0 == 0 })
        #expect(abs(left[Int(anchor) + 1_000] - 0.8) < 1e-6)
        #expect(abs(left[Int(anchor) + 2_000] - 0.4) < 1e-6)
        #expect(abs(right[Int(anchor) + 3_999] - 0.4) < 1e-6)
        #expect(left[(Int(anchor) + 4_000)...].allSatisfy { $0 == 0 })
        #expect(pl_discontinuities(rig.state) == 0)
    }

    /// Уход 10 мс: за 480 кадров в ноль, без скачка больше шага рампы; дальше тишина.
    @Test func fadeOutIsSmooth() throws {
        let rig = try Rig()
        rig.player.scheduleBuffer(rig.constant(0.5, frames: 20_000))
        rig.publish(anchor: 0, [pl_segment(token: 1, player_start: 0, frames: 20_000, item_offset: 0, gain: 1, ctx: nil)])
        rig.player.play(at: AVAudioTime(sampleTime: 0, atRate: Self.rate))
        _ = try rig.render(2_048)
        pl_fade_out(rig.state)
        let (left, _) = try rig.render(2_048)
        let step = 0.5 / 480
        for i in 1..<left.count { #expect(abs(left[i] - left[i - 1]) <= Float(step) + 1e-6) }
        #expect(left[480...].allSatisfy { $0 == 0 })
    }

    /// Подтверждение версии шкалы: после рендера pl_acknowledged догоняет опубликованную.
    @Test func acknowledgesPublishedVersion() throws {
        let rig = try Rig()
        let v = rig.publish(anchor: PL_NO_TIME, [])
        _ = try rig.render(512)
        #expect(pl_acknowledged(rig.state) >= v)
        #expect(pl_render_count(rig.state) >= 1)
    }
}
