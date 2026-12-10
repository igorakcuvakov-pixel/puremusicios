import CEQ

/// Цепочка (§3.2): секции по фиксированным слотам, оценки преампа и bypass, авто-громкость. Чистая логика.
/// Порядок слоёв: вкус → тонкомпенсация → коррекция AutoEQ → ручные полосы → авто-громкость → лимитер
/// (линейные секции коммутируют, порядок в каскаде на звук не влияет).
public struct Chain: Sendable, Equatable {
    public var correction: [Section]
    /// Вкус по слотам 0, 1, 23–26 (`Taste.sections(car:)`): [«Бас» LSC 105, «Верх» HSC 3000, тепло PK 250,
    /// присутствие PK 2500, верх PK 6000, воздух HSC 12 000]; нулевая новая ось и верх 3 k схемы five — тождество.
    public var taste: [Section]
    /// LS1 130 Hz; 0 dB, если тонкомпенсация не действует.
    public var loudness: Section
    /// Ручные полосы: 10 секций, ровная полоса — тождество.
    public var manual: [Section]
    /// Честный преамп (−подъём): только оценка; звучит авто-громкость (`autoGain`).
    public var preampDB: Double
    public var bypassDB: Double
    /// Громкость как без эквалайзера: подъём кривой и оценка до замера для tap.
    public var autoGain: AutoGain

    public var loudnessDB: Double { loudness.gainDB }

    /// Собрать цепочку профиля. deltaL — ΔL тонкомпенсации (0, если она не действует).
    /// Значения из файла режутся здесь же (M3): вкус — в диапазоны вида профиля, нечисловые фильтры отбрасываются.
    public static func build(profile: EQProfile, deltaL: Double) -> Chain {
        let finite = (profile.correction?.filters ?? []).filter { $0.freqHz.isFinite && $0.gainDB.isFinite && $0.q.isFinite }
        let correction = finite.prefix(SectionSlot.correction.count).map(Section.init)
        let taste = profile.taste.sections(car: profile.kind == .car)
        let loudness = LoudnessComp.section(gainDB: LoudnessComp.gain(deltaL: deltaL))
        let manual = (profile.manual ?? .flat).sections
        let all = Array(correction) + taste + [loudness] + manual
        return Chain(correction: Array(correction), taste: taste, loudness: loudness, manual: manual,
                     preampDB: Preamp.compute(all), bypassDB: Preamp.bypassGain(all),
                     autoGain: AutoGain(maxBoostDB: max(0, Preamp.maxBoost(all)), priorDB: -Preamp.bypassOffset(all)))
    }

    /// Слоты: 0 — бас, 1 — верх, 2 — тонкомпенсация, 3…12 — коррекция, 13…22 — ручные полосы, 23…26 — тепло,
    /// присутствие, верх 6 k, воздух; остальное — тождество.
    public var slots: [Section] {
        var slots = Array(repeating: Section.identity, count: SectionSlot.count)
        slots[SectionSlot.bass] = taste[0]
        slots[SectionSlot.treble] = taste[1]
        slots[SectionSlot.warmth] = taste[2]
        slots[SectionSlot.presence] = taste[3]
        slots[SectionSlot.high] = taste[4]
        slots[SectionSlot.air] = taste[5]
        slots[SectionSlot.loudness] = loudness
        for (i, section) in correction.enumerated() { slots[SectionSlot.correction.lowerBound + i] = section }
        for (i, section) in manual.prefix(SectionSlot.manual.count).enumerated() {
            slots[SectionSlot.manual.lowerBound + i] = section
        }
        return slots
    }

    /// Блок для `eq_publish` (оба канала одинаково).
    public var specs: [eq_section_spec] { Section.channelSpecs(slots) }

    /// Все секции тождественны: эквалайзер выключен или «Сравнить».
    public static let identitySpecs: [eq_section_spec] = Section.channelSpecs([])

    /// График: «Коррекция», «Вкус», «Ручная», «Итог».
    public var curve: [Curve.Point] {
        Curve.layers(correction: correction, taste: taste, loudness: [loudness], manual: manual)
    }
}

extension Taste {
    /// Секции вкуса по слотам 0, 1, 23–26: [бас LSC 105, верх HSC 3000, тепло, присутствие, верх PK 6000, воздух].
    /// Бас и верх 3 k — своим типом и при 0 dB (решение 9 плана 10); схема five — верх 3 k тождество; новые оси при 0 dB —
    /// тождество (старые профили публикуют те же байты). Значения из файла режутся: бас и верх 3 k — по виду профиля,
    /// новые оси — по `EQConstants.lineAxes`, NaN → 0.
    public func sections(car: Bool) -> [Section] {
        let axes = EQConstants.lineAxes
        let bass = bassDB.finiteClamped(to: car ? EQConstants.carBass : EQConstants.headphonesBass)
        let treble = trebleDB.finiteClamped(to: car ? EQConstants.carTreble : EQConstants.headphonesTreble)
        return [Section(.lowShelf, EQConstants.bassFreqHz, bass, q: EQConstants.tasteQ),
                scheme == .five ? .identity : Section(.highShelf, EQConstants.trebleFreqHz, treble, q: EQConstants.tasteQ),
                axes[1].section(warmthDB.finiteClamped(to: axes[1].range)),
                axes[2].section(presenceDB.finiteClamped(to: axes[2].range)),
                axes[3].section(highDB.finiteClamped(to: axes[3].range)),
                axes[4].section(airDB.finiteClamped(to: axes[4].range))]
    }
}

extension Double {
    /// В диапазон; NaN — 0 (тождество), если 0 в диапазоне, иначе нижняя граница.
    func finiteClamped(to range: ClosedRange<Double>) -> Double {
        guard !isNaN else { return range.contains(0) ? 0 : range.lowerBound }
        return Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
