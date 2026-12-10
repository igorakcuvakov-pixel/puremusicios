import AVFoundation
import CPlayer
import Foundation
import Testing
@testable import Player

/// RT-измеритель движка (план 11) на синтетике: RMS, полосы, моно-сведение, нарезка кадров, кольцо, host time.
struct LevelMeterTests {
    static let rate = 48_000.0

    /// Синус amplitude·sin(2πft) в обоих каналах (right — со знаком sign), length сэмплов.
    static func sine(_ frequency: Double, amplitude: Float, length: Int, sign: Float = 1) -> [[Float]] {
        let left = (0..<length).map { amplitude * Float(sin(2 * Double.pi * frequency * Double($0) / rate)) }
        return [left, left.map { $0 * sign }]
    }

    /// Скормить сигнал кусками по chunk, как это делает рендер; host time куска растёт на его длину.
    static func feed(_ meter: LevelMeter, _ signal: [[Float]], chunk: Int = 512, hostStart: UInt64 = 0,
                     ticksPerSecond: Double = 1_000_000_000) {
        let length = signal[0].count
        var start = 0
        while start < length {
            let n = min(chunk, length - start)
            let host = hostStart == 0 ? 0 : hostStart + UInt64(Double(start) / rate * ticksPerSecond)
            meter.feed(signal.map { Array($0[start..<start + n]) }, sampleRate: rate, hostTime: host)
            start += n
        }
    }

    /// Кадры после разгона фильтров (первые 4 кадра — переходный процесс бикадов).
    static func settled(_ meter: LevelMeter) -> [LevelFrame] {
        Array(meter.frames(after: nil).dropFirst(4))
    }

    @Test func sineRMSIsAmplitudeOverRootTwo() throws {
        let meter = LevelMeter.makeForTests()
        meter.setEnabled(true)
        Self.feed(meter, Self.sine(1_000, amplitude: 0.5, length: 48 * 1024))
        let frames = Self.settled(meter)
        #expect(frames.count == 44)
        let expected = Float(20 * log10(0.5 / 2.0.squareRoot()))     // −9,03 dB
        for frame in frames {
            #expect(abs(frame.rmsDB - expected) < 0.15)
            #expect(abs(frame.peakDB - Float(20 * log10(0.5))) < 0.1)
        }
        let frame = try #require(frames.last)
        // 1 кГц — середина: бас и верх намного тише.
        #expect(abs(frame.midDB - expected) < 1)
        #expect(frame.bassDB < frame.midDB - 12)
        #expect(frame.trebleDB < frame.midDB - 12)
    }

    @Test func bassAndTrebleLandInTheirBands() throws {
        let bass = LevelMeter.makeForTests()
        bass.setEnabled(true)
        Self.feed(bass, Self.sine(60, amplitude: 0.5, length: 48 * 1024))
        let low = try #require(Self.settled(bass).last)
        #expect(abs(low.bassDB - low.rmsDB) < 0.5)
        #expect(low.trebleDB < low.bassDB - 30)
        #expect(low.midDB < low.bassDB - 10)

        let treble = LevelMeter.makeForTests()
        treble.setEnabled(true)
        Self.feed(treble, Self.sine(9_000, amplitude: 0.5, length: 48 * 1024))
        let high = try #require(Self.settled(treble).last)
        #expect(abs(high.trebleDB - high.rmsDB) < 1)
        #expect(high.bassDB < high.trebleDB - 30)
        #expect(high.midDB < high.trebleDB - 6)
    }

    @Test func silenceAndOppositePhaseReadAsSilence() throws {
        let silent = LevelMeter.makeForTests()
        silent.setEnabled(true)
        Self.feed(silent, [[Float](repeating: 0, count: 4096), [Float](repeating: 0, count: 4096)])
        let quiet = try #require(silent.frames(after: nil).last)
        #expect(quiet.rmsDB < -150)
        #expect(quiet.bassDB < -150)

        // Моно (L+R)/2: противофаза гасится — так же, как она звучит из одного динамика.
        let opposite = LevelMeter.makeForTests()
        opposite.setEnabled(true)
        Self.feed(opposite, Self.sine(1_000, amplitude: 0.5, length: 4096, sign: -1))
        #expect(try #require(opposite.frames(after: nil).last).rmsDB < -150)
    }

    @Test func monoChannelIsMeasuredAsIs() throws {
        let meter = LevelMeter.makeForTests()
        meter.setEnabled(true)
        Self.feed(meter, [Self.sine(1_000, amplitude: 0.25, length: 8 * 1024)[0]])
        let frame = try #require(meter.frames(after: nil).last)
        #expect(abs(frame.rmsDB - Float(20 * log10(0.25 / 2.0.squareRoot()))) < 0.15)
    }

    @Test func disabledMeterWritesNothing() {
        let meter = LevelMeter.makeForTests()
        #expect(!meter.isEnabled)
        Self.feed(meter, Self.sine(1_000, amplitude: 0.5, length: 8 * 1024))
        #expect(meter.count == 0)
        #expect(meter.frames(after: nil).isEmpty)
        meter.setEnabled(true)
        Self.feed(meter, Self.sine(1_000, amplitude: 0.5, length: 2 * 1024))
        #expect(meter.count == 2)
        meter.setEnabled(false)
        Self.feed(meter, Self.sine(1_000, amplitude: 0.5, length: 8 * 1024))
        #expect(meter.count == 2)
    }

    @Test func framesAreExactly1024SamplesWhateverTheBufferSize() {
        let meter = LevelMeter.makeForTests()
        meter.setEnabled(true)
        Self.feed(meter, Self.sine(440, amplitude: 0.3, length: 10 * 1024 + 700), chunk: 333)
        #expect(meter.count == 10)
        // Хвост 700 сэмплов ждёт следующего буфера.
        Self.feed(meter, Self.sine(440, amplitude: 0.3, length: 324), chunk: 333)
        #expect(meter.count == 11)
    }

    /// Кольцо 256 кадров ≈ 5,5 с при 48 кГц: кадры доживают до динамика и с задержкой AirPlay (≈ 2 с).
    @Test func ringKeepsTheLast256InOrder() throws {
        let meter = LevelMeter.makeForTests()
        meter.setEnabled(true)
        Self.feed(meter, Self.sine(440, amplitude: 0.3, length: 300 * 1024), chunk: 1024)
        #expect(meter.count == 300)
        let all = meter.frames(after: nil)
        #expect(all.map(\.index) == Array(44..<300))
        let fresh = meter.frames(after: 297)
        #expect(fresh.map(\.index) == [298, 299])
        #expect(meter.frames(after: 299).isEmpty)
        // Отставший читатель получает то, что ещё в кольце, а не мусор.
        #expect(meter.frames(after: 3).map(\.index) == Array(44..<300))
        #expect(try #require(meter.latest()).index == 299)
        #expect(Double(PL_METER_RING * PL_METER_FRAME_SAMPLES) / Self.rate > 5)
    }

    @Test func hostTimeIsBufferStartPlusOffset() throws {
        let meter = LevelMeter.makeForTests()
        meter.setEnabled(true)
        // Один буфер 4096 с host time 2 с (в тиках mach): кадры кончаются через 1024, 2048, 3072, 4096 сэмплов.
        let ticks = LevelMeter.ticksPerSecond
        let start = UInt64(2 * ticks)
        meter.feed(Self.sine(440, amplitude: 0.3, length: 4096), sampleRate: Self.rate, hostTime: start)
        let frames = meter.frames(after: nil)
        #expect(frames.count == 4)
        for (k, frame) in frames.enumerated() {
            #expect(abs(frame.hostSeconds - (2 + Double(k + 1) * 1024 / Self.rate)) < 1e-4)
        }
        // Без host time — 0: время неизвестно.
        let unknown = LevelMeter.makeForTests()
        unknown.setEnabled(true)
        unknown.feed(Self.sine(440, amplitude: 0.3, length: 1024), sampleRate: Self.rate, hostTime: 0)
        #expect(try #require(unknown.latest()).hostSeconds == 0)
    }

    @Test func sampleRateChangeKeepsBandsRight() throws {
        let meter = LevelMeter.makeForTests()
        meter.setEnabled(true)
        Self.feed(meter, Self.sine(60, amplitude: 0.5, length: 16 * 1024))
        // Тот же 60 Гц на 44,1 кГц: коэффициенты пересчитаны, бас остаётся басом.
        let rate = 44_100.0
        let signal = (0..<(16 * 1024)).map { Float(0.5 * sin(2 * Double.pi * 60 * Double($0) / rate)) }
        var start = 0
        while start < signal.count {
            meter.feed([Array(signal[start..<start + 512])], sampleRate: rate, hostTime: 0)
            start += 512
        }
        let frame = try #require(meter.latest())
        #expect(abs(frame.bassDB - frame.rmsDB) < 0.5)
        #expect(frame.trebleDB < frame.bassDB - 30)
    }
}

/// Измеритель внутри узла движка: `pl_render` кормит его тем, что уходит на выход (после громкости и ухода).
@MainActor
struct LevelMeterRenderTests {
    @Test func renderNodeFeedsTheMeter() throws {
        let rig = try RenderNodeTests.Rig()
        let meter = LevelMeter(state: rig.state)
        meter.setEnabled(true)
        let frames = 8 * 1024
        rig.player.scheduleBuffer(rig.constant(0.25, frames: frames + 4096))
        rig.publish(anchor: 0, [pl_segment(token: 1, player_start: 0, frames: Int64(frames + 4096), item_offset: 0,
                                           gain: 1, ctx: nil)])
        rig.player.play(at: AVAudioTime(sampleTime: 0, atRate: RenderNodeTests.rate))
        _ = try rig.render(frames)
        let written = meter.frames(after: nil)
        #expect(written.count >= 7)
        // Постоянная 0,25 после плавного входа 10 мс: RMS ≈ −12 dB.
        let last = try #require(written.last)
        #expect(abs(last.rmsDB - Float(20 * log10(0.25))) < 0.2)
        // Выключенный — ни кадра больше.
        meter.setEnabled(false)
        let before = meter.count
        _ = try rig.render(2048)
        #expect(meter.count == before)
    }
}
