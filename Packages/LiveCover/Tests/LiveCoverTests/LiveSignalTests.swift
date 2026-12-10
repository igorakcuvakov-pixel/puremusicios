import Analysis
import Settings
import Testing
@testable import LiveCover

/// Кадр измерителя каждые 1024 / 48000 с.
let frameStep = 1024.0 / 48_000

/// Детерминированная «дрожь» ±0,3 dB, чтобы ровный звук не был идеально ровным.
func wobble(_ i: Int) -> Float { Float((i * 7919) % 7) / 10 - 0.3 }

func levels(_ i: Int, bass: Float, rms: Float = -20) -> LiveLevels {
    LiveLevels(time: Double(i) * frameStep, rmsDB: rms, bassDB: bass, midDB: rms - 3, trebleDB: rms - 12)
}

@Suite struct LevelFollowerTests {
    @Test func louderReadsHigherAndStaysInRange() {
        var follower = LevelFollower()
        var quiet = 0.0, loud = 0.0
        for i in 0..<100 { quiet = follower.feed(dB: -30, at: Double(i) * frameStep) }
        for i in 100..<110 { loud = follower.feed(dB: -10, at: Double(i) * frameStep) }
        #expect(loud > quiet)
        #expect((0...1).contains(quiet))
        #expect((0...1).contains(loud))
    }

    @Test func attackIsFastReleaseIsSlow() {
        var follower = LevelFollower()
        for i in 0..<200 { _ = follower.feed(dB: -40, at: Double(i) * frameStep) }
        let base = follower.feed(dB: -40, at: 200 * frameStep)
        var up = base
        for i in 201..<204 { up = follower.feed(dB: -16, at: Double(i) * frameStep) }   // 64 мс
        #expect(up - base > 0.3)
        #expect(up > 0.85)
        let peak = up
        let after = follower.feed(dB: -60, at: 204 * frameStep + 0.06)
        #expect(after > peak * 0.6)
    }

    @Test func silenceReadsZero() {
        var follower = LevelFollower()
        var value = 1.0
        for i in 0..<300 { value = follower.feed(dB: -200, at: Double(i) * frameStep) }
        #expect(value < 0.01)
    }
}

@Suite struct LiveCoverDriverTests {
    static func settings(_ style: LiveCoverSettings.Style, intensity: Double = 0.5, shake: Double = 0)
        -> LiveCoverSettings {
        var settings = LiveCoverSettings.standard
        settings.style = style
        settings.intensity = intensity
        settings.shake = shake
        return settings
    }

    /// 2 с живых уровней с ударами баса каждые 0,5 с; экран — те же моменты. Последняя поза.
    static func live(_ driver: inout LiveCoverDriver, seconds: Double = 2, playing: Bool = true) -> LiveCoverPose {
        var pose = LiveCoverPose.rest
        let hitEvery = Int((0.5 / frameStep).rounded())
        for i in 0..<Int(seconds / frameStep) {
            let bass: Float = i % hitEvery == 0 && i > 0 ? -12 : -30 + wobble(i)
            let frame = levels(i, bass: bass, rms: bass + 8)
            pose = driver.step(now: frame.time, playing: playing, levels: [frame], trackTime: nil)
        }
        return pose
    }

    @Test func noSignalIsRest() {
        var driver = LiveCoverDriver(settings: Self.settings(.beat, shake: LiveCoverSettings.legacyShake), reduceMotion: false)
        for i in 0..<120 {
            let pose = driver.step(now: Double(i) / 60, playing: true, levels: [], trackTime: Double(i) / 60)
            #expect(pose == .rest)
        }
        #expect(driver.signal == .none)
    }

    @Test func pausedOrOffIsRest() {
        var paused = LiveCoverDriver(settings: Self.settings(.breathe), reduceMotion: false)
        #expect(Self.live(&paused, playing: false) == .rest)
        var off = Self.settings(.breathe)
        off.isOn = false
        var disabled = LiveCoverDriver(settings: off, reduceMotion: false)
        #expect(Self.live(&disabled) == .rest)
    }

    @Test func liveLevelsMakeItBreathe() {
        var driver = LiveCoverDriver(settings: Self.settings(.breathe), reduceMotion: false)
        let pose = Self.live(&driver)
        #expect(driver.signal == .levels)
        #expect(pose.scale > 1)
        #expect(pose.halo > 0)
        #expect(pose.background > 0)
        #expect(pose.offsetX == 0 && pose.offsetY == 0 && pose.rotation == 0)
    }

    @Test func levelsThatStopMeanRestAgain() {
        var driver = LiveCoverDriver(settings: Self.settings(.breathe), reduceMotion: false)
        _ = Self.live(&driver)
        var pose = LiveCoverPose.rest
        for k in 1...60 { pose = driver.step(now: 2 + Double(k) / 60, playing: true, levels: [], trackTime: nil) }
        #expect(driver.signal == .none)
        #expect(pose == .rest)
    }

    @Test func intensityZeroIsRest() {
        var driver = LiveCoverDriver(settings: Self.settings(.beat, intensity: 0, shake: LiveCoverSettings.legacyShake), reduceMotion: false)
        #expect(Self.live(&driver) == .rest)
    }

    /// Сетка анализа: экран и трек идут вместе, звука-уровней нет — энергия из анализа.
    static func grid(_ driver: inout LiveCoverDriver, until end: Double) -> [LiveCoverPose] {
        driver.setTimeline(BeatTimeline(syntheticAnalysis()))
        var poses: [LiveCoverPose] = []
        var t = 0.0
        while t <= end {
            poses.append(driver.step(now: 100 + t, playing: true, levels: [], trackTime: t))
            t += 1.0 / 60
        }
        return poses
    }

    @Test func gridAloneDrivesTheCover() {
        var driver = LiveCoverDriver(settings: Self.settings(.beat), reduceMotion: false)
        let poses = Self.grid(&driver, until: 2)
        #expect(driver.signal == .grid)
        #expect(poses.contains { $0.scale > 1.01 })
    }

    @Test func beatPunchesHarderThanBreathe() throws {
        var beat = LiveCoverDriver(settings: Self.settings(.beat), reduceMotion: false)
        var breathe = LiveCoverDriver(settings: Self.settings(.breathe), reduceMotion: false)
        // Кадр сразу после сильной доли 0,75 с.
        let index = Int((0.8 * 60).rounded())
        let beatPose = Self.grid(&beat, until: 1)[index]
        let breathePose = Self.grid(&breathe, until: 1)[index]
        #expect(beatPose.scale > breathePose.scale + 0.01)
    }

    @Test func shakeOnlyOnStrongBeatsAndOnlyWhenAsked() {
        var shaking = LiveCoverDriver(settings: Self.settings(.beat, shake: LiveCoverSettings.legacyShake), reduceMotion: false)
        let poses = Self.grid(&shaking, until: 1)
        // До первой сильной доли (0,75 с) — не трясёт; сразу после — трясёт.
        #expect(poses[..<45].allSatisfy { $0.offsetX == 0 && $0.offsetY == 0 })
        #expect(poses[46...50].contains { abs($0.offsetX) > 0.5 || abs($0.offsetY) > 0.5 })

        var calm = LiveCoverDriver(settings: Self.settings(.beat, shake: 0), reduceMotion: false)
        #expect(Self.grid(&calm, until: 1).allSatisfy { $0.offsetX == 0 && $0.offsetY == 0 && $0.rotation == 0 })
    }

    @Test func ripplesSpawnOnBeatsAndFade() {
        var driver = LiveCoverDriver(settings: Self.settings(.ripples), reduceMotion: false)
        let poses = Self.grid(&driver, until: 3)
        #expect(poses[10].ripples.isEmpty)                         // до первой доли 0,25 с
        #expect(!poses[20].ripples.isEmpty)
        #expect(poses[20].ripples.allSatisfy { $0.progress < 0.2 })
        #expect(poses.allSatisfy { $0.ripples.count <= LiveCoverDriver.maxRipples })
        #expect(poses.allSatisfy { $0.ripples.allSatisfy { (0...1).contains($0.progress) } })
    }

    @Test func reduceMotionIsGentleOnly() {
        var driver = LiveCoverDriver(settings: Self.settings(.ripples, intensity: 1, shake: LiveCoverSettings.legacyShake), reduceMotion: true)
        let gridPoses = Self.grid(&driver, until: 3)
        var beat = LiveCoverDriver(settings: Self.settings(.beat, intensity: 1, shake: LiveCoverSettings.legacyShake), reduceMotion: true)
        let poses = gridPoses + Self.grid(&beat, until: 3) + [Self.live(&beat)]
        #expect(poses.allSatisfy { $0.offsetX == 0 && $0.offsetY == 0 && $0.rotation == 0 })
        #expect(poses.allSatisfy { $0.ripples.isEmpty })
        #expect(poses.allSatisfy { $0.scale <= 1.012 })
        #expect(poses.contains { $0.scale > 1 })
    }

    @Test func haloFlashesNeverExceedThreePerSecond() throws {
        var driver = LiveCoverDriver(settings: Self.settings(.halo, intensity: 1), reduceMotion: false)
        driver.setTimeline(BeatTimeline(syntheticAnalysis(bpm: 240, count: 35)))
        var flashes: [Double] = []
        var t = 0.0, previous = 0.0
        while t <= 9 {
            let pose = driver.step(now: t, playing: true, levels: [], trackTime: t)
            if pose.flash > previous + 0.25 { flashes.append(t) }      // резкий подъём = вспышка
            previous = pose.flash
            t += 1.0 / 60
        }
        #expect(!flashes.isEmpty)
        for (a, b) in zip(flashes, flashes.dropFirst()) { #expect(b - a >= 1.0 / 3 - 1.0 / 60) }
    }
}
