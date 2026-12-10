import Analysis
import Settings
import Testing
@testable import LiveCover

private func settings(_ style: LiveCoverSettings.Style, intensity: Double = 0.5,
                      motion: LiveCoverSettings.Motion = .smooth, shake: Double = 0) -> LiveCoverSettings {
    var settings = LiveCoverSettings.standard
    settings.style = style
    settings.intensity = intensity
    settings.motion = motion
    settings.shake = shake
    return settings
}

/// Живые уровни: бас бьёт каждые 0,5 с, середина ровная, верха нет (тишина). Позы по кадрам.
private func live(_ driver: inout LiveCoverDriver, seconds: Double = 2, from start: Int = 0, treble: Float = -200,
                  steady: Bool = false) -> [LiveCoverPose] {
    let hitEvery = Int((0.5 / frameStep).rounded())
    var poses: [LiveCoverPose] = []
    for i in start..<(start + Int(seconds / frameStep)) {
        let bass: Float = !steady && i % hitEvery == 0 && i > 0 ? -12 : -30 + wobble(i)
        let frame = LiveLevels(time: Double(i) * frameStep, rmsDB: bass + 8, bassDB: bass, midDB: -25 + wobble(i),
                               trebleDB: treble)
        poses.append(driver.step(now: frame.time, playing: true, levels: [frame], trackTime: nil))
    }
    return poses
}

/// Сетка анализа без живых уровней: 120 BPM, доли с 0,25 с; энергия: бас −30, середина −45, верх −60 dBFS.
private func grid(_ driver: inout LiveCoverDriver, until end: Double, bpm: Double = 120, count: Int = 16)
    -> [LiveCoverPose] {
    driver.setTimeline(BeatTimeline(syntheticAnalysis(bpm: bpm, count: count)))
    var poses: [LiveCoverPose] = []
    var t = 0.0
    while t <= end {
        poses.append(driver.step(now: 100 + t, playing: true, levels: [], trackTime: t))
        t += 1.0 / 60
    }
    return poses
}

@Suite struct SpectrumTests {
    @Test func positionsBlendBetweenBands() {
        let spectrum = Spectrum(bass: 1, mid: 0.5, treble: 0)
        #expect(spectrum.value(at: 0) == 1)
        #expect(spectrum.value(at: 0.5) == 0.5)
        #expect(spectrum.value(at: 1) == 0)
        #expect(spectrum.value(at: -3) == 1 && spectrum.value(at: 7) == 0 && spectrum.value(at: .nan) == 1)
        #expect(spectrum.value(at: 0.25) < 1 && spectrum.value(at: 0.25) > 0.5)
    }

    @Test func ringHasBassBelowTrebleAboveMirrored() {
        let ring = Spectrum(bass: 0.9, mid: 0.4, treble: 0.1).ring(8)
        #expect(ring.count == 8)
        #expect(ring[0] == 0.9)                         // низ
        #expect(abs(ring[4] - 0.1) < 1e-9)              // верх
        #expect(abs(ring[2] - 0.4) < 1e-9 && abs(ring[6] - 0.4) < 1e-9)
        for k in 1..<8 { #expect(abs(ring[k] - ring[8 - k]) < 1e-9) }
        #expect(Spectrum(bass: 1, mid: 1, treble: 1).ring(0).isEmpty)
    }

    @Test func liveBandsDriveTheBars() throws {
        var driver = LiveCoverDriver(settings: settings(.spectrum), reduceMotion: false)
        let pose = try #require(live(&driver).last)
        #expect(driver.signal == .levels)
        let spectrum = try #require(pose.spectrum)
        #expect(spectrum.bass > 0.2)
        #expect(spectrum.mid > 0.2)
        #expect(spectrum.treble == 0)                   // верха нет — полосы сверху не растут
        let ring = spectrum.ring(24)
        #expect(ring[0] > ring[12])
        #expect(pose.wave.isEmpty && pose.aura == 0)
    }

    @Test func gridEnergyDrivesTheBarsWithoutLiveSound() throws {
        var driver = LiveCoverDriver(settings: settings(.spectrum), reduceMotion: false)
        let spectrum = try #require(grid(&driver, until: 2).last?.spectrum)
        #expect(driver.signal == .grid)
        #expect(spectrum.bass > spectrum.mid)
        #expect(spectrum.mid >= spectrum.treble)
        #expect(spectrum.treble == 0)
    }

    @Test func noSignalPausedOrReducedMotionHasNoBars() {
        var silent = LiveCoverDriver(settings: settings(.spectrum, intensity: 1), reduceMotion: false)
        for i in 0..<60 { #expect(silent.step(now: Double(i) / 60, playing: true, levels: [], trackTime: nil) == .rest) }
        var paused = LiveCoverDriver(settings: settings(.spectrum), reduceMotion: false)
        _ = live(&paused)
        #expect(paused.step(now: 2.1, playing: false, levels: [], trackTime: nil) == .rest)
        var reduced = LiveCoverDriver(settings: settings(.spectrum, intensity: 1), reduceMotion: true)
        let poses = live(&reduced)
        #expect(poses.allSatisfy { $0.spectrum == nil && $0.scale <= 1.012 })
        #expect(poses.contains { $0.scale > 1 })
    }
}

@Suite struct WaveTests {
    @Test func ribbonIsTheRecentLevelOldestFirst() throws {
        var driver = LiveCoverDriver(settings: settings(.wave), reduceMotion: false)
        // 2 с почти тишины, потом 0,5 с громко: новая часть ленты выше старой.
        var poses: [LiveCoverPose] = []
        for i in 0..<Int(2.5 / frameStep) {
            let loud = Double(i) * frameStep >= 2
            let db: Float = loud ? -10 : -60
            let frame = LiveLevels(time: Double(i) * frameStep, rmsDB: db, bassDB: db, midDB: db, trebleDB: db)
            poses.append(driver.step(now: frame.time, playing: true, levels: [frame], trackTime: nil))
        }
        let wave = try #require(poses.last?.wave)
        #expect(wave.count == LiveCoverDriver.waveCount)
        #expect(wave.allSatisfy { (0...1).contains($0) })
        #expect(wave.suffix(10).allSatisfy { $0 > 0.5 })
        #expect(wave.prefix(10).allSatisfy { $0 < 0.05 })
        #expect(poses.allSatisfy { (0...1).contains($0.waveShift) })
        #expect(poses.last?.spectrum == nil && poses.last?.aura == 0)
    }

    @Test func burstScrollsLeftAsTimeGoesOn() throws {
        var driver = LiveCoverDriver(settings: settings(.wave), reduceMotion: false)
        var peaks: [Int] = []
        for i in 0..<Int(1.5 / frameStep) {
            let t = Double(i) * frameStep
            let db: Float = (0.4..<0.6).contains(t) ? -8 : -60
            let frame = LiveLevels(time: t, rmsDB: db, bassDB: db, midDB: db, trebleDB: db)
            let wave = driver.step(now: t, playing: true, levels: [frame], trackTime: nil).wave
            if t > 0.8, let peak = wave.indices.max(by: { wave[$0] < wave[$1] }) { peaks.append(peak) }
        }
        #expect(peaks.count > 10)
        #expect(try #require(peaks.last) < (try #require(peaks.first)))
        #expect(zip(peaks, peaks.dropFirst()).allSatisfy { $1 <= $0 })
    }

    @Test func noSignalOrPauseClearsTheRibbon() {
        var driver = LiveCoverDriver(settings: settings(.wave), reduceMotion: false)
        _ = live(&driver)
        var pose = LiveCoverPose.rest
        for k in 1...30 { pose = driver.step(now: 2 + Double(k) / 60, playing: true, levels: [], trackTime: nil) }
        #expect(pose == .rest)
        // Снова звук — лента начинается с ровной линии, без хвоста старого.
        let resumed = driver.step(now: 3, playing: true,
                                  levels: [LiveLevels(time: 3, rmsDB: -10, bassDB: -10, midDB: -10, trebleDB: -10)],
                                  trackTime: nil)
        #expect(resumed.wave.allSatisfy { $0 == 0 })
    }
}

@Suite struct AuraTests {
    @Test func glowsAndDriftsOnlyWithEnergy() throws {
        var driver = LiveCoverDriver(settings: settings(.aura), reduceMotion: false)
        let poses = live(&driver)
        let last = try #require(poses.last)
        #expect(last.aura > 0.1 && last.aura <= 1)
        #expect(last.auraPhase > 0)
        #expect(last.halo == 0 && last.spectrum == nil && last.wave.isEmpty)
        #expect(zip(poses, poses.dropFirst()).allSatisfy { $1.auraPhase >= $0.auraPhase })

        // Тот же источник, но тишина: поле гаснет, пятна стоят.
        var phase = last.auraPhase
        var quietPose = last
        for i in 0..<Int(3 / frameStep) {
            let index = Int(2 / frameStep) + i
            let frame = LiveLevels(time: Double(index) * frameStep, rmsDB: -200, bassDB: -200, midDB: -200,
                                   trebleDB: -200)
            quietPose = driver.step(now: frame.time, playing: true, levels: [frame], trackTime: nil)
            if i == Int(1.5 / frameStep) { phase = quietPose.auraPhase }
        }
        #expect(quietPose.aura < 0.02)
        #expect(abs(quietPose.auraPhase - phase) < 0.01)
    }

    @Test func noSignalIsRestAndReduceMotionHasNoField() {
        var silent = LiveCoverDriver(settings: settings(.aura, intensity: 1), reduceMotion: false)
        for i in 0..<60 { #expect(silent.step(now: Double(i) / 60, playing: true, levels: [], trackTime: nil) == .rest) }
        var reduced = LiveCoverDriver(settings: settings(.aura, intensity: 1), reduceMotion: true)
        let poses = live(&reduced)
        #expect(poses.allSatisfy { $0.aura == 0 && $0.auraPhase == 0 && $0.scale <= 1.012 })
        #expect(poses.contains { $0.halo > 0 })          // только мягкое дыхание
    }

    @Test func beatModeBrightnessPulsesAtMostThreePerSecond() {
        var driver = LiveCoverDriver(settings: settings(.aura, intensity: 1, motion: .beats), reduceMotion: false)
        let poses = grid(&driver, until: 9, bpm: 240, count: 35)
        var rises: [Double] = []
        for (k, (a, b)) in zip(poses, poses.dropFirst()).enumerated() where b.aura > a.aura + 0.1 {
            rises.append(Double(k + 1) / 60)
        }
        #expect(rises.count >= 10)
        for (a, b) in zip(rises, rises.dropFirst()) { #expect(b - a >= 1.0 / 3 - 1.0 / 60) }
    }
}

/// По битам светлое (полосы, лента) загорается не чаще 3 раз в секунду даже на 240 BPM.
@Suite struct BeatModeFlashLimitTests {
    static func rises(_ values: [Double]) -> [Double] {
        zip(values, values.dropFirst()).enumerated().compactMap { k, pair in
            pair.1 > pair.0 + 0.1 ? Double(k + 1) / 60 : nil
        }
    }

    @Test func spectrumAndWaveFlashAtMostThreePerSecond() {
        var spectrum = LiveCoverDriver(settings: settings(.spectrum, intensity: 1, motion: .beats),
                                       reduceMotion: false)
        let bars = grid(&spectrum, until: 9, bpm: 240, count: 35).map { $0.spectrum?.bass ?? 0 }
        var wave = LiveCoverDriver(settings: settings(.wave, intensity: 1, motion: .beats), reduceMotion: false)
        let ribbon = grid(&wave, until: 9, bpm: 240, count: 35).map { $0.wave.last ?? 0 }
        for values in [bars, ribbon] {
            let rises = Self.rises(values)
            #expect(rises.count >= 10)
            for (a, b) in zip(rises, rises.dropFirst()) { #expect(b - a >= 1.0 / 3 - 1.0 / 60) }
        }
    }
}

@Suite struct MotionModeTests {
    /// Кадры вокруг доли 1,25 с (слабая доля; прошлая, сильная, — 0,75 с).
    static let before = 74, after = 76

    @Test func smoothFollowsLevelBeatsLockToTheBeat() {
        var smooth = LiveCoverDriver(settings: settings(.breathe), reduceMotion: false)
        var beats = LiveCoverDriver(settings: settings(.breathe, motion: .beats), reduceMotion: false)
        let s = grid(&smooth, until: 1.5)
        let b = grid(&beats, until: 1.5)
        // Плавно: энергия баса ровная — доля ничего не меняет.
        #expect(s[Self.before].scale > 1.01)
        #expect(abs(s[Self.after].scale - s[Self.before].scale) < 0.002)
        // По битам: перед долей почти покой, на доле — толчок.
        #expect(b[Self.before].scale < s[Self.before].scale)
        #expect(b[Self.after].scale > b[Self.before].scale + 0.005)
    }

    @Test func beatsModeWithoutBeatsStandsStill() {
        var smooth = LiveCoverDriver(settings: settings(.breathe), reduceMotion: false)
        var beats = LiveCoverDriver(settings: settings(.breathe, motion: .beats), reduceMotion: false)
        let s = live(&smooth, steady: true)
        let b = live(&beats, steady: true)
        #expect(beats.signal == .levels)
        #expect(s.last.map { $0.scale > 1.01 } == true)
        #expect(b.allSatisfy { $0.scale == 1 && $0.halo == 0 })
    }

    @Test func beatsModeAppliesToNewStyles() throws {
        var spectrum = LiveCoverDriver(settings: settings(.spectrum, motion: .beats), reduceMotion: false)
        let poses = grid(&spectrum, until: 1.5)
        let before = try #require(poses[Self.before].spectrum)
        let after = try #require(poses[Self.after].spectrum)
        #expect(after.bass > before.bass + 0.05)
        var wave = LiveCoverDriver(settings: settings(.wave, motion: .beats), reduceMotion: false)
        let ribbon = live(&wave).last?.wave ?? []
        // Лента по битам — острые пики на ударах и спады между ними.
        #expect((ribbon.max() ?? 0) > 0.2)
        #expect((ribbon.min() ?? 1) < 0.05)
    }
}

@Suite struct ShakeStrengthTests {
    static func maxShake(_ strength: Double) -> Double {
        var driver = LiveCoverDriver(settings: settings(.beat, shake: strength), reduceMotion: false)
        let poses = grid(&driver, until: 1.2)
        return poses.map { max(abs($0.offsetX), abs($0.offsetY)) }.max() ?? 0
    }

    @Test func zeroIsOffAndMoreIsStronger() {
        #expect(Self.maxShake(0) == 0)
        let gentle = Self.maxShake(0.25), legacy = Self.maxShake(LiveCoverSettings.legacyShake), full = Self.maxShake(1)
        #expect(gentle > 0)
        #expect(legacy > gentle)
        #expect(abs(full - 4 * gentle) < 1e-6)
    }

    @Test func reduceMotionNeverShakes() {
        var driver = LiveCoverDriver(settings: settings(.beat, intensity: 1, shake: 1), reduceMotion: true)
        #expect(grid(&driver, until: 2).allSatisfy { $0.offsetX == 0 && $0.offsetY == 0 && $0.rotation == 0 })
    }
}
