import Foundation
import Testing
@testable import Player

/// Огибающая баса 30–150 Гц измерителя движка (bassreact) на синтетике: полоса, атака и спад, счёт владельцев.
struct BassMeterTests {
    static let rate = LevelMeterTests.rate

    /// Синус amplitude·sin(2πft) в обоих каналах с плавным входом fade с (без щелчка на старте), length сэмплов.
    static func tone(_ frequency: Double, amplitude: Float, length: Int, fade: Double = 0.005) -> [[Float]] {
        let fadeSamples = max(1.0, fade * rate)
        let left = (0..<length).map { n -> Float in
            let ramp = Float(min(1, Double(n) / fadeSamples))
            return ramp * amplitude * Float(sin(2 * Double.pi * frequency * Double(n) / rate))
        }
        return [left, left]
    }

    static func silence(_ length: Int) -> [[Float]] {
        [[Float](repeating: 0, count: length), [Float](repeating: 0, count: length)]
    }

    static func meter() -> LevelMeter {
        let meter = LevelMeter.makeForTests()
        meter.acquire()
        return meter
    }

    /// Огибающая установившегося тона: среднее lowDB последних 10 кадров.
    static func steadyLow(_ meter: LevelMeter) -> Float {
        let last = meter.frames(after: nil).suffix(10)
        return last.map(\.lowDB).reduce(0, +) / Float(last.count)
    }

    /// 60 Гц −9 dBFS RMS — огибающая у амплитуды; 3 кГц громче (−6 dBFS RMS) — на 80 dB ниже; вместе — как один бас.
    @Test func lowBandHearsTheKickNotTheHats() throws {
        let length = 48 * 1024
        let low = Self.meter()
        LevelMeterTests.feed(low, Self.tone(60, amplitude: 0.5, length: length))
        let lowDB = Self.steadyLow(low)
        #expect(abs(lowDB - Float(20 * log10(0.5))) < 1.2)            // ≈ −6,6 dBFS: пик синуса минус пульсации

        let high = Self.meter()
        LevelMeterTests.feed(high, Self.tone(3_000, amplitude: 0.7, length: length))
        let highFrame = try #require(high.frames(after: nil).last)
        let lowFrame = try #require(low.frames(after: nil).last)
        #expect(highFrame.rmsDB > lowFrame.rmsDB + 2)                 // громче по RMS
        #expect(Self.steadyLow(high) < lowDB - 80)

        // Бас под громкими тарелками: огибающая — та же, что у одного баса.
        let mix = Self.meter()
        let bass = Self.tone(60, amplitude: 0.5, length: length)
        let hats = Self.tone(3_000, amplitude: 0.7, length: length)
        LevelMeterTests.feed(mix, [zip(bass[0], hats[0]).map(+), zip(bass[1], hats[1]).map(+)])
        #expect(abs(Self.steadyLow(mix) - lowDB) < 0.5)

        // 300 Гц (голос) — уже за полосой: на 20 dB тише баса той же громкости.
        let voice = Self.meter()
        LevelMeterTests.feed(voice, Self.tone(300, amplitude: 0.5, length: length))
        #expect(Self.steadyLow(voice) < lowDB - 20)
    }

    /// Атака: кадр, в который попало d мс всплеска 60 Гц, несёт огибающую через d мс. 63 % — за 5–16 мс, 90 % — до 30 мс.
    /// Спад: после всплеска кадры несут огибающую на своём начале — 1/e (−8,7 dB) через 140–200 мс.
    @Test func attackIsFastReleaseIsAboutAFifthOfASecond() throws {
        let frame = 1024
        let steadyMeter = Self.meter()
        LevelMeterTests.feed(steadyMeter, Self.tone(60, amplitude: 0.5, length: 24 * frame, fade: 0))
        let steady = pow(10, Double(Self.steadyLow(steadyMeter)) / 20)

        var t63: Double?
        var t90: Double?
        for d in stride(from: 1, through: 40, by: 1) {
            let burst = Int(Double(d) / 1000 * Self.rate)
            let meter = Self.meter()
            LevelMeterTests.feed(meter, Self.silence(8 * frame - burst), chunk: 256)
            LevelMeterTests.feed(meter, Self.tone(60, amplitude: 0.5, length: burst, fade: 0), chunk: 256)
            let last = try #require(meter.frames(after: nil).last)
            let ratio = pow(10, Double(last.lowDB) / 20) / steady
            if t63 == nil, ratio >= 1 - exp(-1) { t63 = Double(d) / 1000 }
            if t90 == nil, ratio >= 0.9 { t90 = Double(d) / 1000 }
        }
        let attack = try #require(t63)
        #expect(attack >= 0.005 && attack <= 0.016, "атака 63 %: \(attack) с")
        #expect(try #require(t90) <= 0.03)

        let meter = Self.meter()
        LevelMeterTests.feed(meter, Self.tone(60, amplitude: 0.5, length: 24 * frame, fade: 0), chunk: 256)
        let before = meter.count
        LevelMeterTests.feed(meter, Self.silence(24 * frame), chunk: 256)
        let tail = meter.frames(after: before - 1)
        let edge = try #require(tail.firstIndex { pow(10, Double($0.lowDB) / 20) <= steady / M_E })
        let release = Double(edge * frame) / Self.rate
        #expect(release >= 0.14 && release <= 0.2, "спад до 1/e: \(release) с")
        // Через полсекунды — больше трёх постоянных спада: на 24 dB с лишним ниже.
        #expect(Double(try #require(tail.last).lowDB) < 20 * log10(steady) - 24)
    }

    /// Выключенный и снова взятый измеритель не помнит старый удар: первый кадр тишины — тишина.
    @Test func reacquiredMeterForgetsTheOldEnvelope() throws {
        let meter = Self.meter()
        LevelMeterTests.feed(meter, Self.tone(60, amplitude: 0.8, length: 8 * 1024))
        meter.release()
        LevelMeterTests.feed(meter, Self.tone(60, amplitude: 0.8, length: 1024))
        meter.acquire()
        let before = meter.count
        LevelMeterTests.feed(meter, Self.silence(1024))
        #expect(try #require(meter.frames(after: before - 1).first).lowDB < -150)
    }

    /// Счёт владельцев: пишет, пока держит хоть один; уход одного не выключает другого; лишний release — не в минус.
    @Test func ownersShareTheMeter() {
        let meter = LevelMeter.makeForTests()
        #expect(meter.owners == 0 && !meter.isEnabled)
        meter.acquire()                                    // «Сейчас играет»
        meter.acquire()                                    // карточка «Моя волна»
        #expect(meter.owners == 2 && meter.isEnabled)
        meter.release()                                    // «Сейчас играет» закрыли
        #expect(meter.owners == 1 && meter.isEnabled)
        LevelMeterTests.feed(meter, Self.tone(60, amplitude: 0.5, length: 2 * 1024))
        #expect(meter.count == 2)
        meter.release()                                    // карточка ушла — никто не смотрит
        #expect(meter.owners == 0 && !meter.isEnabled)
        LevelMeterTests.feed(meter, Self.tone(60, amplitude: 0.5, length: 4 * 1024))
        #expect(meter.count == 2)
        meter.release()                                    // лишний — счёт не уходит в минус
        #expect(meter.owners == 0)
        meter.acquire()
        #expect(meter.owners == 1 && meter.isEnabled)
    }

    /// Копии значения (`player.levelMeter` каждый раз новая) держат один и тот же измеритель узла.
    @Test func copiesShareOneCount() {
        let meter = LevelMeter.makeForTests()
        let other = meter
        meter.acquire()
        #expect(other.owners == 1 && other.isEnabled)
        other.release()
        #expect(meter.owners == 0 && !meter.isEnabled)
    }

    /// Параллельные взятия и отпускания не теряют счёт.
    @Test func concurrentAcquireAndReleaseBalance() async {
        let meter = LevelMeter.makeForTests()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<1_000 {
                        meter.acquire()
                        meter.release()
                    }
                }
            }
        }
        #expect(meter.owners == 0)
    }
}
