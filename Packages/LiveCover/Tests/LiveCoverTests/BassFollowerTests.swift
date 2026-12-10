import Foundation
import Testing
@testable import LiveCover

/// Кадр измерителя: lowDB — пик огибающей баса за кадр, rms — весь звук.
private func frame(_ i: Int, low: Float, rms: Float) -> LiveLevels {
    LiveLevels(time: Double(i) * frameStep, rmsDB: rms, bassDB: low, midDB: rms - 3, trebleDB: rms - 12, lowDB: low)
}

/// Бочка каждые 0,5 с так, как её видит C-огибающая: скачок до peak и спад 160 мс до подложки floor; голос/тарелки
/// задают только RMS всего звука (rms над басом на extra dB).
private func kicks(_ count: Int, peak: Float = -8, floor: Float = -40, extra: Float = 0, gain: Float = 0)
    -> [LiveLevels] {
    let every = Int((0.5 / frameStep).rounded())
    return (0..<count).map { i in
        let age = Double(i % every) * frameStep
        let low = i < every ? floor : max(floor, peak + Float(20 * log10(exp(-age / BassFollower.release))))
        return frame(i, low: low + gain, rms: max(low, peak - 6) + extra + gain)
    }
}

/// Кадр за кадром, экран — те же моменты.
private func run(_ follower: inout BassFollower, _ frames: [LiveLevels]) -> (levels: [Double], accents: [Accent]) {
    var levels: [Double] = []
    var accents: [Accent] = []
    for frame in frames {
        accents += follower.feed([frame], now: frame.time)
        levels.append(follower.level)
    }
    return (levels, accents)
}

@Suite struct BassFollowerTests {
    /// Удар — почти до верха, между ударами — вниз; удары найдены ровно там, где бочка.
    @Test func kicksPumpTheLevelAndAreFound() throws {
        var follower = BassFollower()
        let every = Int((0.5 / frameStep).rounded())
        let (levels, accents) = run(&follower, kicks(every * 8))
        let hits = (1..<8).map { Double($0 * every) * frameStep }
        #expect(accents.count == hits.count)
        for (accent, hit) in zip(accents, hits) { #expect(abs(accent.time - hit) < frameStep / 2) }
        #expect(accents.allSatisfy { $0.strength > 0.6 && !$0.isDownbeat })
        for k in 2..<8 {
            #expect(levels[k * every] > 0.95)                   // удар
            #expect(levels[k * every + every / 2] < 0.2)        // через 0,24 с: e^(−0,24/0,16) ≈ 0,23 → над полом ≈ 0,15
        }
        #expect(follower.kick > 0)
    }

    /// −20 dB копия того же трека двигает так же: потолок подстраивается за первый же удар.
    @Test func quietMasterMovesLikeALoudOne() {
        var loud = BassFollower()
        var quiet = BassFollower()
        let frames = 24 * 8
        let a = run(&loud, kicks(frames))
        let b = run(&quiet, kicks(frames, gain: -20))
        for i in 24..<frames { #expect(abs(a.levels[i] - b.levels[i]) < 0.02, "кадр \(i)") }
        #expect(a.accents.count == b.accents.count)
    }

    /// Громкий голос или тарелки без баса (полоса ловит только утечку на −24 dB под голосом) — спокойно: и после бочки
    /// (потолок помнит её), и с самого начала трека (потолок не ниже громкости − 6 dB).
    @Test func loudVoiceWithoutBassStaysCalm() {
        var after = BassFollower()
        _ = run(&after, kicks(24 * 4))
        let voice = (24 * 4..<24 * 16).map { frame($0, low: -34 + wobble($0) * 10, rms: -10 + wobble($0) * 10) }
        let calm = run(&after, voice)
        #expect(calm.levels.suffix(24 * 10).allSatisfy { $0 < 0.12 })
        #expect(calm.accents.isEmpty)

        var fresh = BassFollower()
        let alone = run(&fresh, (0..<24 * 12).map { frame($0, low: -34 + wobble($0) * 10, rms: -10 + wobble($0) * 10) })
        #expect(alone.levels.allSatisfy { $0 < 0.12 })
        #expect(alone.accents.isEmpty)
    }

    /// Ровный бас: высоко и ровно, ударов нет.
    @Test func steadyBassHasNoKicks() {
        var follower = BassFollower()
        let (levels, accents) = run(&follower, (0..<300).map { frame($0, low: -10 + wobble($0), rms: -12) })
        #expect(accents.isEmpty)
        #expect(levels.suffix(200).allSatisfy { $0 > 0.85 })
    }

    /// Атака — в кадре (C уже поднял огибающую за 3 мс); спад между кадрами — по часам экрана, 160 мс до 1/e, гладко.
    @Test func attackIsImmediateReleaseFollowsTheScreen() throws {
        var follower = BassFollower()
        _ = follower.feed([frame(0, low: -60, rms: -60)], now: 0)
        _ = follower.feed([frame(1, low: -6, rms: -9)], now: frameStep)
        #expect(follower.level > 0.99)
        var values: [Double] = []
        for k in 1...30 { values.append({ _ = follower.feed([], now: frameStep + Double(k) / 60); return follower.level }()) }
        // Вниз каждым кадром экрана, без ступенек кадров измерителя: шаг — 1 − e^(−1/60/0,16) ≈ 10 % огибающей.
        for (a, b) in zip(values, values.dropFirst()) where a > 0 { #expect(b < a && a - b < 0.11) }
        let tau = Int((BassFollower.release * 60).rounded())                                   // ≈ 10 кадров экрана
        let expected = (exp(-1) - BassFollower.floor) / (1 - BassFollower.floor)
        #expect(abs(values[tau - 1] - expected) < 0.05)
    }

    /// Почти тишина (потолок не ниже −60 dBFS) — ни движения, ни ударов.
    @Test func nearSilenceDoesNotTrigger() {
        var follower = BassFollower()
        let (levels, accents) = run(&follower, (0..<100).map { frame($0, low: $0 % 20 == 10 ? -68 : -85, rms: -80) })
        #expect(accents.isEmpty)
        #expect(levels.allSatisfy { $0 < 0.4 })
    }

    /// Часы источника пошли назад (другой источник) — первый кадр только опора, не удар.
    @Test func timeGoingBackResetsTheKickHistory() {
        var follower = BassFollower()
        _ = run(&follower, (0..<50).map { frame($0, low: -40 + wobble($0), rms: -20) })
        #expect(follower.feed([frame(0, low: -8, rms: -10)], now: 50 * frameStep).isEmpty)
    }

    /// Частая бочка (8 в секунду) — удары все, вспышки и толчок `kick` — не чаще 3 в секунду.
    @Test func flashesAtMostThreePerSecond() {
        var follower = BassFollower()
        let frames = (0..<Int(3 / frameStep)).map { i -> LiveLevels in
            frame(i, low: i % 6 == 0 && i > 0 ? -8 : -30, rms: -12)
        }
        var flashes: [Double] = []
        var kicks: [Double] = []
        var lastKick = 0.0
        for f in frames {
            for accent in follower.feed([f], now: f.time) where accent.flashes { flashes.append(accent.time) }
            if follower.kick > lastKick + 0.3 { kicks.append(f.time) }
            lastKick = follower.kick
        }
        #expect(flashes.count >= 6)
        for (a, b) in zip(flashes, flashes.dropFirst()) { #expect(b - a >= FlashLimiter.minInterval) }
        for (a, b) in zip(kicks, kicks.dropFirst()) { #expect(b - a >= FlashLimiter.minInterval) }
    }

    /// Пачка кадров за один шаг экрана: старший кадр пачки уже спал на свой возраст.
    @Test func olderFramesOfABatchHaveDecayed() {
        var follower = BassFollower()
        _ = follower.feed([frame(0, low: -20, rms: -20)], now: 0)
        _ = follower.feed([frame(1, low: -6, rms: -9), frame(5, low: -60, rms: -9)], now: 5 * frameStep)
        let aged = exp(-4 * frameStep / BassFollower.release)
        let expected = (aged - BassFollower.floor) / (1 - BassFollower.floor)
        #expect(abs(follower.level - expected) < 0.03)
    }
}
