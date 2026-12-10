import Foundation
import Settings
import Testing
@testable import LiveCover

private func hit(_ strength: Float, downbeat: Bool = false) -> Accent {
    Accent(time: 0, strength: strength, isDownbeat: downbeat, flashes: false)
}

/// Удары `rate` раз в секунду силой `strength` с 0 до `seconds`, шаг — кадр 60 Гц. Микс «Авто» по кадрам.
private func run(_ auto: inout AutoStyle, from start: Double = 0, seconds: Double, rate: Double,
                 strength: Float = 0.8) -> [Double] {
    var mixes: [Double] = []
    let frames = Int(seconds * 60)
    var nextHit = start
    for k in 1...frames {
        let now = start + Double(k) / 60
        var accents: [Accent] = []
        if rate > 0, now >= nextHit {
            accents.append(hit(strength))
            nextHit += 1 / rate
        }
        auto.feed(now: now, dt: 1.0 / 60, accents: accents)
        mixes.append(auto.mix)
    }
    return mixes
}

@Suite struct AutoStyleTests {
    @Test func calmMusicStaysBreathe() {
        var auto = AutoStyle()
        let mixes = run(&auto, seconds: 20, rate: 0.5)
        #expect(mixes.allSatisfy { $0 == 0 })
        #expect(!auto.wantsBeat)
    }

    @Test func denseRhythmFadesSmoothlyToBeat() {
        var auto = AutoStyle()
        let mixes = run(&auto, seconds: 12, rate: 2)
        #expect(mixes[60] == 0)                                   // за 1 с плотность ещё не набрана
        #expect(auto.wantsBeat)
        #expect(mixes.last == 1)
        for (a, b) in zip(mixes, mixes.dropFirst()) { #expect(abs(b - a) <= 1.0 / 60 / AutoStyle.fade + 1e-9) }
    }

    @Test func softBeatsDoNotCount() {
        var auto = AutoStyle()
        _ = run(&auto, seconds: 12, rate: 3, strength: 0.3)
        #expect(auto.mix == 0)
    }

    @Test func calmAgainReturnsToBreatheAfterTheHold() {
        var auto = AutoStyle()
        _ = run(&auto, seconds: 8, rate: 2)
        #expect(auto.wantsBeat)
        let after = run(&auto, from: 8, seconds: 12, rate: 0)
        #expect(after[30] > 0)                                    // 0,5 с тишины — ещё «Бит»
        #expect(after.last == 0)
        #expect(!auto.wantsBeat)
    }
}

@Suite struct HapticGateTests {
    @Test func offNeverPulses() {
        var gate = HapticGate()
        #expect(gate.pulse(for: [hit(1, downbeat: true)], at: 1, mode: .off) == nil)
    }

    @Test func strongIsStrongerThanLightAndDownbeatsAddWeight() throws {
        var light = HapticGate(), strong = HapticGate(), down = HapticGate()
        let lightPulse = light.pulse(for: [hit(0.5)], at: 1, mode: .light)
        let strongPulse = strong.pulse(for: [hit(0.5)], at: 1, mode: .strong)
        let downPulse = down.pulse(for: [hit(0.5, downbeat: true)], at: 1, mode: .light)
        let soft = try #require(lightPulse)
        let hard = try #require(strongPulse)
        let first = try #require(downPulse)
        #expect(abs(soft - 0.5) < 1e-6)
        #expect(abs(hard - 0.8) < 1e-6)
        #expect(first > soft)
        var loud = HapticGate()
        let loudest = loud.pulse(for: [hit(1, downbeat: true)], at: 1, mode: .strong)
        #expect(loudest == 1)
    }

    @Test func insertedHalfBeatsAndEmptyFramesAreSkipped() {
        var gate = HapticGate()
        #expect(gate.pulse(for: [], at: 1, mode: .strong) == nil)
        #expect(gate.pulse(for: [hit(0.3)], at: 1, mode: .strong) == nil)
    }

    @Test func neverMoreThanFourPerSecond() {
        var gate = HapticGate()
        var times: [Double] = []
        for k in 0..<100 {
            let now = Double(k) * 0.1
            if gate.pulse(for: [hit(0.9)], at: now, mode: .light) != nil { times.append(now) }
        }
        #expect(times.count >= 30)
        for (a, b) in zip(times, times.dropFirst()) { #expect(b - a >= HapticGate.minInterval - 1e-9) }
    }
}

@Suite struct VinylDiscTests {
    /// Угловое расстояние, −180…180.
    static func delta(_ a: Double, _ b: Double) -> Double { VinylDisc.halfTurn(b - a) }

    @Test func turnsThirtyThreeAndAThird() throws {
        var disc = VinylDisc()
        var angles: [Double] = []
        for k in 0...108 {
            let t = Double(k) / 60
            angles.append(disc.turn(playhead: 10 + t, now: t))
        }
        for (a, b) in zip(angles, angles.dropFirst()) {
            #expect(abs(Self.delta(a, b) - VinylDisc.degreesPerSecond / 60) < 1e-6)
        }
        #expect(abs(abs(Self.delta(angles[0], angles[54])) - 180) < 1e-6)  // 0,9 с — полоборота
        #expect(angles.allSatisfy { (0..<360).contains($0) })
    }

    @Test func playerTicksDoNotJerkTheDisc() {
        // Позиция плеера — тиками раз в 0,5 с с ошибкой до 40 мс, между тиками — 1:1.
        var disc = VinylDisc()
        var previous: Double?
        var steps: [Double] = []
        for k in 0...600 {
            let t = Double(k) / 60
            let tick = (t / 0.5).rounded(.down) * 0.5
            let jitter = [0.0, 0.04, -0.03, 0.02][Int(t / 0.5) % 4]
            let angle = disc.turn(playhead: tick + jitter + (t - tick), now: t)
            if let previous { steps.append(Self.delta(previous, angle)) }
            previous = angle
        }
        let nominal = VinylDisc.degreesPerSecond / 60
        // Без сглаживания скачок тика — до 8° за кадр; диск идёт ровно.
        #expect(steps.allSatisfy { abs($0 - nominal) < 1 })
    }

    @Test func seekScratchesFromTheOldAngleThenSettles() {
        var disc = VinylDisc()
        var angle = 0.0
        for k in 0...60 { angle = disc.turn(playhead: Double(k) / 60, now: Double(k) / 60) }
        let before = angle
        // Перемотка на 30,37 с: новый угол далеко от прежнего.
        let seekAt = 61.0 / 60
        let target = 30.37
        var after: [Double] = []
        for k in 0...60 {
            let t = seekAt + Double(k) / 60
            after.append(disc.turn(playhead: target + Double(k) / 60, now: t))
        }
        let settled = VinylDisc.wrapped((target + 1) * VinylDisc.degreesPerSecond)
        #expect(abs(Self.delta(before, after[0])) < 10)            // скретч стартует с прежнего угла
        #expect(abs(Self.delta(after[60], settled)) < 0.5)        // через 1 с — ровно по позиции
        // Качается: в первые 0,6 с отклонение от хода меняет знак.
        let swings = after.prefix(36).enumerated().map { k, a in
            Self.delta(VinylDisc.wrapped((target + Double(k) / 60) * VinylDisc.degreesPerSecond), a)
        }
        #expect(swings.contains { $0 > 1 } && swings.contains { $0 < -1 })
    }

    @Test func resumingAfterAPauseNeitherJumpsNorScratches() {
        var disc = VinylDisc()
        var angle = 0.0
        for k in 0...60 { angle = disc.turn(playhead: 5 + Double(k) / 60, now: Double(k) / 60) }
        // Пауза 30 с: кадров нет, позиция стоит. Первый кадр после паузы — там же, дальше обычный ход.
        let resumed = disc.turn(playhead: 6 + 1.0 / 60, now: 31)
        #expect(abs(Self.delta(angle, resumed) - VinylDisc.degreesPerSecond / 60) < 1e-6)
        let next = disc.turn(playhead: 6 + 2.0 / 60, now: 31 + 1.0 / 60)
        #expect(abs(Self.delta(resumed, next) - VinylDisc.degreesPerSecond / 60) < 1e-6)
    }
}

@Suite struct LiveCoverStylesTests {
    static func settings(_ style: LiveCoverSettings.Style, intensity: Double = 0.5) -> LiveCoverSettings {
        var settings = LiveCoverSettings.standard
        settings.style = style
        settings.intensity = intensity
        return settings
    }

    /// Только позиция трека: ни уровней, ни сетки.
    static func playheadOnly(_ driver: inout LiveCoverDriver, seconds: Double = 1) -> [LiveCoverPose] {
        (0...Int(seconds * 60)).map { k in
            let t = Double(k) / 60
            return driver.step(now: t, playing: true, levels: [], trackTime: nil, playhead: 42 + t)
        }
    }

    @Test func vinylSpinsOnThePlayheadAloneAndStandsOnPause() throws {
        var driver = LiveCoverDriver(settings: Self.settings(.vinyl), reduceMotion: false)
        let poses = Self.playheadOnly(&driver)
        #expect(driver.signal == .playhead)
        #expect(Set(poses.map(\.rotation)).count > 50)
        #expect(poses.allSatisfy { $0.scale == 1 && $0.halo == 0 && $0.offsetX == 0 })
        let last = try #require(poses.last)
        #expect(driver.discAngle == last.rotation)
        let paused = driver.step(now: 1.1, playing: false, levels: [], trackTime: nil, playhead: 43)
        #expect(paused == .rest)
        #expect(driver.discAngle == last.rotation)                // на паузе диск стоит под прежним углом
    }

    @Test func vinylSpinsEvenAtZeroIntensity() {
        var driver = LiveCoverDriver(settings: Self.settings(.vinyl, intensity: 0), reduceMotion: false)
        #expect(Set(Self.playheadOnly(&driver).map(\.rotation)).count > 50)
    }

    @Test func playheadAloneMovesNothingButVinyl() {
        for style in LiveCoverSettings.Style.allCases where style != .vinyl {
            var driver = LiveCoverDriver(settings: Self.settings(style, intensity: 1), reduceMotion: false)
            #expect(Self.playheadOnly(&driver).allSatisfy { $0 == .rest })
            #expect(driver.signal == .none)
        }
        var noPlayhead = LiveCoverDriver(settings: Self.settings(.vinyl), reduceMotion: false)
        for k in 0..<60 {
            #expect(noPlayhead.step(now: Double(k) / 60, playing: true, levels: [], trackTime: nil) == .rest)
        }
    }

    @Test func reduceMotionStopsTheRecord() {
        var driver = LiveCoverDriver(settings: Self.settings(.vinyl, intensity: 1), reduceMotion: true)
        #expect(Self.playheadOnly(&driver).allSatisfy { $0 == .rest })
        #expect(driver.discAngle == nil)
    }

    /// Сетка 120 BPM, все доли заметные (сила ≥ 0,47): «Авто» уходит в «Бит».
    @Test func autoTurnsDenseGridIntoBeat() {
        var driver = LiveCoverDriver(settings: Self.settings(.auto), reduceMotion: false)
        driver.setTimeline(BeatTimeline(syntheticAnalysis(bpm: 120, count: 40)))
        var mixes: [Double] = []
        var t = 0.0
        while t <= 12 {
            _ = driver.step(now: 100 + t, playing: true, levels: [], trackTime: t)
            mixes.append(driver.autoMix)
            t += 1.0 / 60
        }
        #expect(mixes[60] == 0)
        #expect(mixes.last == 1)
    }

    @Test func autoAtFullBeatPunchesLikeBeat() throws {
        // Те же доли — «Авто» после перехода совпадает с «Битом» кадр в кадр.
        func poses(_ style: LiveCoverSettings.Style) -> [LiveCoverPose] {
            var driver = LiveCoverDriver(settings: Self.settings(style), reduceMotion: false)
            driver.setTimeline(BeatTimeline(syntheticAnalysis(bpm: 120, count: 40)))
            var out: [LiveCoverPose] = []
            var t = 0.0
            while t <= 15 {
                out.append(driver.step(now: 100 + t, playing: true, levels: [], trackTime: t))
                t += 1.0 / 60
            }
            return out
        }
        let auto = poses(.auto), beat = poses(.beat), breathe = poses(.breathe)
        for k in (13 * 60)..<(14 * 60) {
            #expect(abs(auto[k].scale - beat[k].scale) < 1e-9)
            #expect(abs(auto[k].halo - beat[k].halo) < 1e-9)
        }
        for k in 30..<60 { #expect(abs(auto[k].scale - breathe[k].scale) < 1e-9) }
    }

    @Test func accentsOfTheStepAreReportedOnce() {
        var driver = LiveCoverDriver(settings: Self.settings(.breathe), reduceMotion: false)
        driver.setTimeline(BeatTimeline(syntheticAnalysis(bpm: 120, count: 16)))
        var reported: [Double] = []
        var t = 0.0
        while t <= 3 {
            _ = driver.step(now: 100 + t, playing: true, levels: [], trackTime: t)
            reported += driver.accents.map(\.time)
            t += 1.0 / 60
        }
        // Первый кадр только запоминает место; дальше — каждая доля 0,25 … 2,75 ровно один раз.
        #expect(reported == stride(from: 0.25, through: 2.75, by: 0.5).map { $0 })
        _ = driver.step(now: 104, playing: false, levels: [], trackTime: 3.1)
        #expect(driver.accents.isEmpty)
    }
}
