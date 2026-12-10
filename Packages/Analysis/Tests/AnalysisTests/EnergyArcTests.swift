import Testing
@testable import Analysis

/// Дуга энергии «Плейлиста дня» (план 22): тихо → пик на 60 % → тихо; соседи — план 12 в полосах дуги.
struct EnergyArcTests {
    struct Item: Equatable, CustomStringConvertible {
        var name: String
        var traits: TransitionTraits?
        var description: String { name }
    }

    static func traits(_ db: Double, bpm: Double = 120, key: MusicalKey? = nil) -> TransitionTraits {
        TransitionTraits(bpm: bpm, meter: 4, key: key, introDB: db, outroDB: db)
    }

    static func item(_ name: String, _ db: Double, key: MusicalKey? = nil) -> Item {
        Item(name: name, traits: traits(db, key: key))
    }

    static func names(_ items: [Item]) -> [String] { items.map(\.name) }

    @Test func levelMixesLoudnessAndTempo() {
        #expect(abs(EnergyArc.level(Self.traits(-18)) - 0.5) < 1e-12)       // 0,7·0,5 + 0,3·0,5
        #expect(EnergyArc.level(Self.traits(-40, bpm: 50)) == 0)
        #expect(abs(EnergyArc.level(Self.traits(0, bpm: 200)) - 1) < 1e-12)
        // Энергии нет — только темп.
        let silent = TransitionTraits(bpm: 145, meter: 4, key: nil, introDB: nil, outroDB: nil)
        #expect(EnergyArc.level(silent) == 0.75)
    }

    @Test func targetPeaksAtSixtyPercent() {
        #expect(EnergyArc.target(slot: 0, of: 1) == 0)
        #expect(EnergyArc.target(slot: 3, of: 6) == 1)                       // x = 0,6
        #expect(EnergyArc.target(slot: 0, of: 6) == 0)
        #expect(EnergyArc.target(slot: 5, of: 6) == 0)
        #expect(abs(EnergyArc.target(slot: 1, of: 6) - 0.2 / 0.6) < 1e-12)
        #expect(abs(EnergyArc.target(slot: 4, of: 6) - 0.2 / 0.4) < 1e-12)
    }

    /// 7 треков от −30 до −6 дБ вперемешку: тихий в начале, второй тихий — в конце, пик — на пятом месте (x ≈ 0,67
    /// у 4-го и 5-го равны; раньший берёт меньший уровень).
    @Test func sevenTracksRiseToThePeakAndFall() {
        let levels = (0..<7).map { Self.item("L\($0)", -30 + 4 * Double($0)) }
        let input = [3, 0, 6, 1, 5, 2, 4].map { levels[$0] }
        let arranged = EnergyArc.arrange(input, traits: \.traits)
        #expect(Self.names(arranged) == ["L0", "L2", "L4", "L5", "L6", "L3", "L1"])
    }

    /// Внутри полосы решает план 12: от 8A к 9A (сосед по Камелоту), а 3B — после; на спуске после 3B — снова 3B.
    @Test func neighboursInsideABandFollowCamelot() {
        let a = Self.item("A", -30, key: MusicalKey(pitchClass: 9, mode: .minor))   // 8A
        let b = Self.item("B", -24, key: MusicalKey(pitchClass: 9, mode: .minor))   // 8A
        let c = Self.item("C", -18, key: MusicalKey(pitchClass: 1, mode: .major))   // 3B
        let d = Self.item("D", -12, key: MusicalKey(pitchClass: 1, mode: .major))   // 3B
        let e = Self.item("E", -6, key: MusicalKey(pitchClass: 4, mode: .minor))    // 9A
        // Дуга без соседей: A C E D B (подъём A C E, спуск D B).
        let arranged = EnergyArc.arrange([e, d, c, b, a], traits: \.traits)
        #expect(Self.names(arranged) == ["A", "E", "C", "D", "B"])
    }

    @Test func itemsWithoutTraitsKeepTheirPlaces() {
        let s1 = Item(name: "s1", traits: nil)
        let s2 = Item(name: "s2", traits: nil)
        let arranged = EnergyArc.arrange([s1, Self.item("L4", -14), s2, Self.item("L0", -30), Self.item("L2", -22)],
                                         traits: \.traits)
        #expect(Self.names(arranged) == ["s1", "L0", "s2", "L4", "L2"])
    }

    @Test func emptyAndSingleAreUnchanged() {
        #expect(EnergyArc.arrange([Item](), traits: \.traits).isEmpty)
        #expect(Self.names(EnergyArc.arrange([Self.item("x", -10)], traits: \.traits)) == ["x"])
    }
}
