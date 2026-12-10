import Foundation
import Settings

/// Поза обложки на один кадр экрана. `rest` — обложка стоит.
public struct LiveCoverPose: Sendable, Equatable {
    public struct Ripple: Sendable, Equatable {
        /// 0 — только что родился у края обложки, 1 — растворился.
        public var progress: Double
        public var strength: Double
    }

    public var scale = 1.0
    /// Ореол в цвет обложки, 0…1.
    public var halo = 0.0
    /// Вспышка ореола на доле, 0…1 (уже с ограничением 3 в секунду).
    public var flash = 0.0
    /// Свечение фона вокруг обложки, 0…1 — медленное, не вспышки.
    public var background = 0.0
    /// Тряска, точки и градусы.
    public var offsetX = 0.0
    public var offsetY = 0.0
    public var rotation = 0.0
    public var ripples: [Ripple] = []
    /// «Спектр»: энергия полос 0…1 (уже с силой); nil — полос нет.
    public var spectrum: Spectrum?
    /// «Волна»: уровень за последние `LiveCoverDriver.waveSpan` с, 0…1, старое — первым; пусто — волны нет.
    public var wave: [Double] = []
    /// «Волна»: на какую долю шага между отсчётами лента уже уехала влево (0…1) — течёт плавно, а не ступеньками.
    public var waveShift = 0.0
    /// «Аура»: яркость цветного поля 0…1.
    public var aura = 0.0
    /// «Аура»: фаза дрейфа пятен, радианы. Растёт только от энергии: тишина — пятна стоят.
    public var auraPhase = 0.0

    public static let rest = LiveCoverPose()
}

/// «Спектр»: энергия трёх полос 0…1 — бас (< 250 Гц), середина, верх (> 4 кГц), как у измерителя и анализа.
public struct Spectrum: Sendable, Equatable {
    public var bass: Double
    public var mid: Double
    public var treble: Double

    public init(bass: Double, mid: Double, treble: Double) {
        self.bass = bass
        self.mid = mid
        self.treble = treble
    }

    /// Точка спектра: 0 — бас, 0,5 — середина, 1 — верх; между полосами — плавный (косинусный) переход.
    public func value(at position: Double) -> Double {
        let p = position.isNaN ? 0 : min(max(position, 0), 1)
        let (from, to, f) = p < 0.5 ? (bass, mid, p / 0.5) : (mid, treble, (p - 0.5) / 0.5)
        return from + (to - from) * (1 - cos(.pi * f)) / 2
    }

    /// Полосы по кругу обложки: первая — снизу, дальше по кругу; снизу бас, по бокам середина, сверху верх, левая
    /// и правая половины — зеркало.
    public func ring(_ count: Int) -> [Double] {
        guard count > 0 else { return [] }
        return (0..<count).map { k in
            let turn = Double(k) / Double(count)
            return value(at: 2 * min(turn, 1 - turn))
        }
    }
}

/// Откуда сейчас движение.
public enum LiveSignal: Sendable, Equatable {
    /// Ни живых уровней, ни сетки — обложка стоит.
    case none
    /// Живые уровни (и всплески из них).
    case levels
    /// Только анализ: доли и энергия.
    case grid
    /// Уровни живые, доли — из сетки.
    case both
    /// Музыкальных сигналов нет, но известна звучащая секунда трека: крутится «Винил» (на паузе — стоит).
    case playhead
}

/// Сигнал → поза по настройкам. Шаг — кадр экрана. Без сигнала, на паузе, выключено или интенсивность 0 — `rest`
/// («Винил» при интенсивности 0 только крутится: его ход задаёт позиция трека, а не сила).
/// Движение — от баса (бочка и бас, ≈ 30–150 Гц, `BassFollower`), не от общей громкости: громкий голос или тарелки
/// без баса — спокойно. Без живого звука — бас из анализа трека.
/// «Уменьшение движения»: только медленное дыхание и ореол от баса — без тряски, толчков, кругов, вспышек,
/// полос «Спектра», ленты «Волны», поля «Ауры» и вращения «Винила».
/// «Плавно» — движение за огибающей баса; «По битам» — толчок на доле (сетка или удар баса живого звука) и спад
/// до следующей. По битам всё светлое (ореол, полосы, лента, поле «Ауры») загорается только на долях с правом
/// на вспышку — не чаще 3 раз в секунду; масштаб и тряска обложки — на каждой доле.
public struct LiveCoverDriver: Sendable {
    public static let maxRipples = 4
    public static let rippleLife = 1.2
    /// Уровни старше — источник замолчал (пауза, поток мимо своего движка).
    public static let freshness = 0.25
    /// «По битам»: спад толчка доли, с.
    public static let pulseDecay = 0.22
    /// «Волна»: сколько секунд уровня видно и сколько отсчётов на ленте.
    public static let waveSpan = 2.0
    public static let waveCount = 60
    /// «Аура»: скорость дрейфа пятен на полной энергии, рад/с.
    public static let auraSpeed = 1.6

    public var settings: LiveCoverSettings
    public var reduceMotion: Bool
    public private(set) var signal: LiveSignal = .none
    /// Удары этого шага (для тактильной отдачи): доли сетки или удары баса живого звука, уже прозвучавшие.
    public private(set) var accents: [Accent] = []
    /// Последний угол «Винила» (0..<360) — под ним обложка стоит на паузе; nil — ещё не крутилась.
    public var discAngle: Double? { disc.angle }
    /// «Авто» сейчас: 0 — «Дыхание», 1 — «Бит».
    public var autoMix: Double { auto.mix }

    private var bass = BassFollower()
    private var timeline: BeatTimeline?
    private var scheduler: AccentScheduler?
    private var recent: [(at: Double, accent: Accent, serial: Int)] = []
    private var serial = 0
    private var lastLevelsAt: Double?
    private var lastNow: Double?
    private var level = 0.0
    private var calm = 0.0
    private var disc = VinylDisc()
    private var auto = AutoStyle()
    private var midFollower = LevelFollower()
    private var trebleFollower = LevelFollower()
    /// Середина и верх «Спектра» (бас полос — `level`).
    private var bands = Spectrum(bass: 0, mid: 0, treble: 0)
    private var waveHistory = [Double](repeating: 0, count: LiveCoverDriver.waveCount)
    private var waveSampledAt: Double?
    private var auraPhase = 0.0

    public init(settings: LiveCoverSettings, reduceMotion: Bool) {
        self.settings = settings
        self.reduceMotion = reduceMotion
    }

    /// Сетка нового трека (nil — анализа нет или трек не из библиотеки).
    public mutating func setTimeline(_ timeline: BeatTimeline?) {
        guard timeline != self.timeline else { return }
        self.timeline = timeline
        scheduler = timeline.flatMap { $0.hasBeats ? AccentScheduler(timeline: $0) : nil }
        recent = []
        auto = AutoStyle()
    }

    /// Кадр экрана: now — часы экрана (с); levels — кадры уровней, прозвучавшие с прошлого шага; trackTime — секунда
    /// трека для сетки анализа (nil — сетки нет или секунда неизвестна); playhead — звучащая секунда трека для «Винила»
    /// (nil — неизвестна).
    public mutating func step(now: Double, playing: Bool, levels: [LiveLevels], trackTime: Double?,
                              playhead: Double? = nil) -> LiveCoverPose {
        let dt = lastNow.map { min(max(now - $0, 0), 0.1) } ?? 0
        lastNow = now
        accents = []
        guard settings.isOn, playing else { return stand() }

        var fresh: [Accent] = []
        if !levels.isEmpty {
            lastLevelsAt = now
            feedBands(mid: levels.map(\.midDB).max() ?? -200, treble: levels.map(\.trebleDB).max() ?? -200, at: now)
        }
        let hasLevels = lastLevelsAt.map { now - $0 <= Self.freshness } ?? false
        if hasLevels {
            // Между кадрами — тоже шаг: огибающая спадает по часам экрана, без ступенек.
            fresh = bass.feed(levels, now: now)
            level = bass.level
        }
        let energy = trackTime.flatMap { t in timeline?.energyDB(at: t) }
        let hasGrid = trackTime != nil && (scheduler != nil || energy != nil)
        let spinning = settings.style == .vinyl && !reduceMotion ? playhead : nil
        switch (hasLevels, hasGrid) {
        case (false, false):
            guard let spinning else { return stand() }
            quiet()
            signal = .playhead
            return spin(pose(now: now), playhead: spinning, now: now)
        case (true, false): signal = .levels
        case (false, true): signal = .grid
        case (true, true): signal = .both
        }
        if !hasLevels, let t = trackTime, let energy, let known = timeline?.bandsDB(at: t) {
            // Без живого звука — бас из анализа (RMS полосы < 250 Гц за 20 мс); удары тогда — доли сетки.
            let frame = LiveLevels(time: now, rmsDB: energy, bassDB: known.bass, midDB: known.mid, trebleDB: known.treble)
            _ = bass.feed([frame], now: now)
            level = bass.level
            feedBands(mid: known.mid, treble: known.treble, at: now)
        }
        // «Авто» меряет плотность по живым ударам баса, а без живого звука — по долям сетки.
        let liveOnsets = fresh
        if let t = trackTime, scheduler != nil {
            // Доли — из сетки: удары живого звука тогда не нужны.
            fresh = scheduler?.advance(to: t) ?? []
        }
        auto.feed(now: now, dt: dt, accents: hasLevels ? liveOnsets : fresh)
        accents = fresh
        for accent in fresh {
            serial += 1
            recent.append((now, accent, serial))
        }
        recent.removeAll { now - $0.at > Self.rippleLife }
        if recent.count > 8 { recent.removeFirst(recent.count - 8) }
        if dt > 0 {
            let tau = level > calm ? 0.25 : 0.8
            calm += (level - calm) * (1 - exp(-dt / tau))
        }
        let (_, _, drive, glow) = drives(now: now)
        if settings.style == .wave, !reduceMotion {
            // Лента — светлая полоса: по битам растёт только на долях с правом на вспышку (≤ 3/с).
            sampleWave(glow, now: now)
        } else if waveSampledAt != nil {
            clearWave()
        }
        if settings.style == .aura, !reduceMotion { auraPhase += dt * Self.auraSpeed * drive }
        guard let spinning else { return pose(now: now) }
        return spin(pose(now: now), playhead: spinning, now: now)
    }

    /// «Винил»: угол диска поверх позы (тряска, если есть, добавляется к нему).
    private mutating func spin(_ pose: LiveCoverPose, playhead: Double, now: Double) -> LiveCoverPose {
        var pose = pose
        pose.rotation += disc.turn(playhead: playhead, now: now)
        return pose
    }

    /// Покой: состояние движения сбрасывается, сетка, диск и «Авто» остаются.
    private mutating func stand() -> LiveCoverPose {
        signal = .none
        quiet()
        return .rest
    }

    /// Музыкального сигнала нет: бас, полосы, лента и удары — с нуля (пятна «Ауры» стоят где стояли).
    private mutating func quiet() {
        bass = BassFollower()
        lastLevelsAt = nil
        recent = []
        level = 0
        calm = 0
        midFollower = LevelFollower()
        trebleFollower = LevelFollower()
        bands = Spectrum(bass: 0, mid: 0, treble: 0)
        clearWave()
        if let timeline { scheduler = timeline.hasBeats ? AccentScheduler(timeline: timeline) : nil }
    }

    /// Середина и верх «Спектра» — каждая со своей автоподстройкой: полосы ходят за своей музыкой, а не тонут под
    /// басом. Бас — тот же, что двигает всё остальное.
    private mutating func feedBands(mid: Float, treble: Float, at now: Double) {
        bands.mid = midFollower.feed(dB: mid, at: now)
        bands.treble = trebleFollower.feed(dB: treble, at: now)
    }

    /// Отсчёт ленты каждые `waveSpan / waveCount` с часов экрана; пропущенные отсчёты — тем же значением.
    private mutating func sampleWave(_ value: Double, now: Double) {
        let interval = Self.waveSpan / Double(Self.waveCount)
        guard let last = waveSampledAt, now >= last else {
            waveSampledAt = now
            return
        }
        let due = Int((now - last) / interval)
        guard due > 0 else { return }
        let count = min(due, Self.waveCount)
        waveHistory.removeFirst(count)
        waveHistory.append(contentsOf: repeatElement(value, count: count))
        waveSampledAt = last + Double(due) * interval
    }

    private mutating func clearWave() {
        waveHistory = [Double](repeating: 0, count: Self.waveCount)
        waveSampledAt = nil
    }

    /// Огибающие ударов: punch — толчок «Бита», flash — вспышка ореола (только доли с правом на вспышку),
    /// pulse/glow — «По битам» для геометрии и для яркости (яркость — только от долей с правом на вспышку).
    /// drive и glow — чему следует движение и яркость в выбранном режиме.
    private func drives(now: Double) -> (punch: Double, flash: Double, drive: Double, glow: Double) {
        var punch = 0.0, flash = 0.0, pulse = 0.0, glowPulse = 0.0
        for item in recent {
            let age = max(0, now - item.at)
            let strength = Double(item.accent.strength)
            punch += strength * (item.accent.isDownbeat ? 1 : 0.6) * exp(-age / 0.11)
            let beat = strength * (item.accent.isDownbeat ? 1 : 0.75) * exp(-age / Self.pulseDecay)
            pulse = max(pulse, beat)
            if item.accent.flashes {
                flash += strength * exp(-age / 0.18)
                glowPulse = max(glowPulse, beat)
            }
        }
        let beats = settings.motion == .beats
        return (min(punch, 1), min(flash, 1), beats ? min(pulse, 1) : level, beats ? min(glowPulse, 1) : level)
    }

    private func pose(now: Double) -> LiveCoverPose {
        let amp = settings.intensity * 2
        guard amp > 0 else { return .rest }
        var pose = LiveCoverPose()
        let background = settings.background ? min(1, 0.6 * amp * calm) : 0
        if reduceMotion {
            let gentle = min(amp, 1)
            pose.scale = 1 + 0.01 * gentle * calm
            pose.halo = min(1, 0.3 * gentle * calm)
            pose.background = background
            return pose
        }
        let (punch, flash, drive, glow) = drives(now: now)
        let breathe = (scale: 1 + 0.04 * amp * drive, halo: 0.4 * amp * glow)
        let beat = (scale: 1 + 0.015 * amp * drive + 0.06 * amp * punch, halo: 0.2 * amp * glow + 0.3 * amp * flash)
        switch settings.style {
        case .breathe:
            pose.scale = breathe.scale
            pose.halo = breathe.halo
        case .halo:
            pose.scale = 1 + 0.012 * amp * drive
            pose.halo = 0.35 * amp * glow + 0.65 * amp * flash
            pose.flash = flash
        case .beat:
            pose.scale = beat.scale
            pose.halo = beat.halo
            pose.flash = flash
        case .auto:
            let mix = auto.mix
            pose.scale = breathe.scale + (beat.scale - breathe.scale) * mix
            pose.halo = breathe.halo + (beat.halo - breathe.halo) * mix
            pose.flash = flash * mix
        case .vinyl:
            // Пластинка не пульсирует: только ореол от баса, ход — в `spin`.
            pose.halo = 0.3 * amp * glow
        case .ripples:
            pose.scale = 1 + 0.015 * amp * drive
            pose.halo = 0.25 * amp * glow
            pose.ripples = recent.reversed()
                .filter { $0.accent.strength >= 0.3 }
                .prefix(Self.maxRipples)
                .map { .init(progress: min(1, (now - $0.at) / Self.rippleLife), strength: Double($0.accent.strength)) }
        case .spectrum:
            pose.scale = 1 + 0.01 * amp * drive
            pose.halo = 0.15 * amp * glow
            // «По битам» полосы вспыхивают формой спектра на доле и опадают до следующей — только на долях с правом
            // на вспышку (≤ 3/с): кольцо полос — светлое пятно.
            let gate = settings.motion == .beats ? glow : 1
            pose.spectrum = Spectrum(bass: min(1, amp * gate * level), mid: min(1, amp * gate * bands.mid),
                                     treble: min(1, amp * gate * bands.treble))
        case .wave:
            pose.scale = 1 + 0.01 * amp * drive
            pose.halo = 0.15 * amp * glow
            pose.wave = waveHistory.map { min(1, amp * $0) }
            if let sampled = waveSampledAt {
                let interval = Self.waveSpan / Double(Self.waveCount)
                pose.waveShift = min(max((now - sampled) / interval, 0), 1)
            }
        case .aura:
            pose.scale = 1 + 0.02 * amp * drive
            pose.aura = min(1, amp * (0.35 * calm + 0.65 * glow))
            pose.auraPhase = auraPhase
        }
        pose.scale = min(pose.scale, 1.15)
        pose.halo = min(pose.halo, 1)
        pose.background = background
        if settings.shake > 0, let strong = recent.last(where: { $0.accent.isStrong }), now - strong.at < 0.4 {
            let age = now - strong.at
            // Середина ползунка (0,5) — прежняя тряска старого тумблера.
            let envelope = amp * 2 * settings.shake * exp(-age / 0.1)
            let phase = Double(strong.serial % 4) * .pi / 2
            pose.offsetX = 6 * envelope * sin(2 * .pi * 16 * age + phase)
            pose.offsetY = 4 * envelope * sin(2 * .pi * 13 * age + phase + 1)
            pose.rotation = 1.2 * envelope * sin(2 * .pi * 11 * age + phase + 2)
        }
        return pose
    }
}
