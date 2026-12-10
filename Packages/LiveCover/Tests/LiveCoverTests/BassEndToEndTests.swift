import Foundation
import Testing
@testable import LiveCover
@testable import Player

/// Сквозной бас: синтетический звук → настоящий C-измеритель движка (`LevelMeter`) → `BassFollower` → 0…1 и удары.
struct BassEndToEndTests {
    static let rate = 48_000.0

    /// Бочка: свип 120 → 50 Гц, спад 0,15 с.
    static func kick(_ t: Double) -> Double {
        guard t >= 0, t < 0.6 else { return 0 }
        let phase = 2 * Double.pi * (50 * t + 70 * 0.03 * (1 - exp(-t / 0.03)))
        return sin(phase) * exp(-t / 0.15) * min(1, t / 0.002)
    }

    /// Хэт: три верхних синуса (6, 8,3, 10,1 кГц), спад 30 мс.
    static func hat(_ t: Double) -> Double {
        guard t >= 0, t < 0.15 else { return 0 }
        return (sin(2 * .pi * 6_000 * t) + sin(2 * .pi * 8_300 * t + 1) + sin(2 * .pi * 10_100 * t + 2)) / 3
            * exp(-t / 0.03) * min(1, t / 0.0005)
    }

    /// Звук по секундам: f(t) — моно-сэмпл.
    static func render(seconds: Double, _ f: (Double) -> Double) -> [Float] {
        (0..<Int(seconds * rate)).map { Float(f(Double($0) / rate)) }
    }

    struct Step {
        let time: Double
        let level: Double
        let accents: [Accent]
    }

    /// Звук кусками по 512 через измеритель; после каждого куска — шаг экрана с новыми кадрами.
    static func follow(_ signal: [Float]) -> [Step] {
        let meter = LevelMeter.makeForTests()
        meter.acquire()
        var follower = BassFollower()
        var last: UInt64?
        var steps: [Step] = []
        var start = 0
        while start < signal.count {
            let n = min(512, signal.count - start)
            let chunk = Array(signal[start..<start + n])
            meter.feed([chunk, chunk], sampleRate: rate, hostTime: 0)
            start += n
            let frames = meter.frames(after: last)
            if let newest = frames.last { last = newest.index }
            let levels = frames.map {
                LiveLevels(time: Double($0.index + 1) * 1024 / rate, rmsDB: $0.rmsDB, bassDB: $0.bassDB, midDB: $0.midDB,
                           trebleDB: $0.trebleDB, lowDB: $0.lowDB)
            }
            let now = Double(start) / rate
            let accents = follower.feed(levels, now: now)
            steps.append(Step(time: now, level: follower.level, accents: accents))
        }
        return steps
    }

    static func rms(_ x: [Float]) -> Double {
        (x.reduce(0) { $0 + Double($1 * $1) } / Double(x.count)).squareRoot()
    }

    /// 60 Гц всплеск — до верха за десятки миллисекунд; 3 кГц той же и большей громкости — почти ноль.
    @Test func sixtyHertzMovesThreeKilohertzDoesNot() throws {
        let burst = Self.render(seconds: 2) { t in t >= 1 && t < 1.5 ? 0.4 * sin(2 * .pi * 60 * t) : 0 }
        let steps = Self.follow(burst)
        let onset = try #require(steps.first { $0.time >= 1.06 })
        #expect(onset.level > 0.9)
        #expect(steps.filter { $0.time > 1.1 && $0.time < 1.5 }.allSatisfy { $0.level > 0.9 })
        // После всплеска — спад: через 0,16 с около 1/e амплитуды (в долях над полом нормировки).
        let after = try #require(steps.first { $0.time >= 1.5 + 0.03 + BassFollower.release })
        let expected = (exp(-1) - BassFollower.floor) / (1 - BassFollower.floor)
        #expect(abs(after.level - expected) < 0.12)

        for amplitude in [0.4, 0.8] {
            let tone = Self.render(seconds: 2) { t in amplitude * sin(2 * .pi * 3_000 * t) * min(1, t / 0.005) }
            #expect(Self.rms(tone) >= Self.rms(Array(burst[48_000..<72_000])) * 0.99)
            let hats = Self.follow(tone)
            #expect(hats.allSatisfy { $0.level < 0.05 })
            #expect(hats.allSatisfy { $0.accents.isEmpty })
        }
    }

    /// Полсекунды одних хэтов, потом бочка на каждую долю 120 BPM под громкими хэтами на каждую восьмую: удары —
    /// ровно на бочке (в пределах 50 мс), на хэтах — нет; потом 2 с одних хэтов — спокойно.
    @Test func pulsesOnKicksNotOnHats() {
        let kicks = 6
        let end = 0.5 * Double(kicks + 1)
        let song = Self.render(seconds: end + 2) { t in
            let beat = t.truncatingRemainder(dividingBy: 0.5)
            let eighth = t.truncatingRemainder(dividingBy: 0.25)
            let k = t >= 0.5 && t < end ? 0.7 * Self.kick(beat) : 0
            return k + 0.6 * Self.hat(eighth)
        }
        let steps = Self.follow(song)
        let accents = steps.flatMap(\.accents)
        #expect(accents.count == kicks, "удары: \(accents.map(\.time))")
        for (index, accent) in accents.enumerated() {
            let kickAt = 0.5 * Double(index + 1)
            #expect(accent.time >= kickAt && accent.time - kickAt < 0.05, "удар \(index): \(accent.time)")
        }
        #expect(steps.filter { $0.time < 0.5 }.allSatisfy { $0.level < 0.05 })
        let tail = steps.filter { $0.time > end + 0.8 }
        #expect(tail.allSatisfy { $0.level < 0.05 && $0.accents.isEmpty })
    }

    /// −20 dB копия: после первой бочки движение то же.
    @Test func quietCopyMovesTheSame() {
        let song = Self.render(seconds: 3) { t in 0.7 * Self.kick(t.truncatingRemainder(dividingBy: 0.5)) }
        let loud = Self.follow(song)
        let quiet = Self.follow(song.map { $0 * 0.1 })
        for (a, b) in zip(loud, quiet) where a.time > 0.6 { #expect(abs(a.level - b.level) < 0.03) }
        #expect(loud.flatMap(\.accents).count == quiet.flatMap(\.accents).count)
    }
}
