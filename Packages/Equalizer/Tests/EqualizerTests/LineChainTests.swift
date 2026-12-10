import CEQ
@testable import Equalizer
import Foundation
import Testing

/// Цепочка со схемой five (спека 2026-12-07, §4.3, §7.1): слоты 0, 1, 23–26; старые профили — те же байты.
struct LineChainTests {
    static func bytes(_ specs: [eq_section_spec]) -> Data { specs.withUnsafeBytes { Data($0) } }

    /// Example C, строка 6: слот 1 — тождество; 23 = PK 250 Q 0,9 −1,2; 24 = PK 2500 Q 1,2 +0,6;
    /// 25 = PK 6000 Q 1,2 −1,2; 26 = HSC 12 000 Q 0,7 +0,1.
    @Test func slotsForFive() {
        var profile = ExampleA.profile
        profile.taste = Taste(lineDB: [2.7, -1.2, 0.6, -1.2, 0.1])
        let slots = Chain.build(profile: profile, deltaL: 0).slots
        #expect(slots[SectionSlot.bass] == Section(.lowShelf, 105, 2.7, q: 0.7))
        #expect(slots[SectionSlot.treble] == .identity)
        #expect(slots[SectionSlot.warmth] == Section(.peak, 250, -1.2, q: 0.9))
        #expect(slots[SectionSlot.presence] == Section(.peak, 2_500, 0.6, q: 1.2))
        #expect(slots[SectionSlot.high] == Section(.peak, 6_000, -1.2, q: 1.2))
        #expect(slots[SectionSlot.air] == Section(.highShelf, 12_000, 0.1, q: 0.7))
        #expect(slots[27...].allSatisfy { $0 == .identity })
    }

    /// Профиль схемы two (бас +3, верх +1): слоты — как раскладка до спеки 2026-12-07 (`6f8c13b`), побайтно.
    @Test func oldSlotsUnchanged() {
        var profile = ExampleA.profile
        profile.taste = Taste(bassDB: 3, trebleDB: 1)
        let chain = Chain.build(profile: profile, deltaL: 12)
        var expected = Array(repeating: Section.identity, count: 32)
        expected[0] = Section(.lowShelf, 105, 3, q: 0.7)
        expected[1] = Section(.highShelf, 3_000, 1, q: 0.7)
        expected[2] = LoudnessComp.section(gainDB: LoudnessComp.gain(deltaL: 12))
        for (i, filter) in ExampleA.filters.enumerated() { expected[3 + i] = Section(filter) }
        for (i, section) in ManualEQ.flat.sections.enumerated() { expected[13 + i] = section }
        #expect(chain.slots == expected)
        #expect(Self.bytes(chain.specs) == Self.bytes(Section.channelSpecs(expected)))
    }

    /// Значения из файла режутся по диапазонам осей; NaN — тождество.
    @Test func clampsLineAxes() {
        var profile = ExampleA.profile
        profile.taste = Taste(bassDB: 2, trebleDB: 5, warmthDB: 9, presenceDB: -9, highDB: .nan, airDB: 4, scheme: .five)
        let slots = Chain.build(profile: profile, deltaL: 0).slots
        #expect(slots[SectionSlot.warmth].gainDB == 2.5 && slots[SectionSlot.presence].gainDB == -2.5)
        #expect(slots[SectionSlot.high] == .identity && slots[SectionSlot.air].gainDB == 3)
        #expect(slots[SectionSlot.treble] == .identity)                  // five: верх 3 k не звучит
    }
}
