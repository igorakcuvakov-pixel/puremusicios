import CEQ
import Core
@testable import Equalizer
import Foundation
import Testing

/// Применение, откат и «2 из 3» (спека 2026-12-07, §4.11, Example C, строки 6 и 8).
@MainActor @Suite(.serialized, .cleansTemp)
struct LineApplyTests {
    static let result = Taste(lineDB: [2.7, -1.2, 0.6, -1.2, 0.1])

    static func record(applied: Bool? = nil) -> TestRecord {
        TestRecord(at: Date(timeIntervalSince1970: 1_796_668_930), axes: "line5", trials: [], controlsInconsistent: 0,
                   confirmScore: nil, result: result, lineSteps: [], validation: [], applied: applied)
    }

    /// Профиль «AirPods Pro 2» с P = (бас +3, верх HSC 3000 +1, two) на выходе AirPods.
    static func controller() throws -> (EQController, StoragePaths) {
        let paths = try ControllerTests.paths(RouteTests.start)
        let eq = EQController(paths: paths, log: { _ in }, output: RouteTests.airPods, volume: 0.5)
        eq.setTaste(bass: 3, treble: 1)
        eq.flush()
        return (eq, paths)
    }

    @Test func applyAndRollback() throws {
        let (eq, paths) = try Self.controller()
        let before = eq.chain.specs
        eq.applyLineResult(Self.record(), apply: true)
        #expect(eq.activeProfile.taste == Self.result)
        #expect(eq.activeProfile.previousTaste == Taste(bassDB: 3, trebleDB: 1))
        #expect(eq.activeProfile.lastTest?.applied == true)
        #expect(eq.chain.slots[SectionSlot.treble] == .identity)
        #expect(eq.chain.slots[SectionSlot.warmth] == Section(.peak, 250, -1.2, q: 0.9))
        eq.applyLineResult(Self.record(), apply: true)                         // повтор не затирает previousTaste
        #expect(eq.activeProfile.previousTaste == Taste(bassDB: 3, trebleDB: 1))
        eq.flush()
        #expect(EQStore(url: paths.equalizerURL).document.profile(eq.activeProfileID) == eq.activeProfile)

        eq.rollbackTaste()
        #expect(eq.activeProfile.taste == Taste(bassDB: 3, trebleDB: 1))
        #expect(eq.activeProfile.previousTaste == nil)
        #expect(eq.activeProfile.lastTest?.applied == false)
        eq.flush()
        let reopened = EQController(paths: paths, log: { _ in }, output: RouteTests.airPods, volume: 0.5)
        #expect(LineChainTests.bytes(reopened.chain.specs) == LineChainTests.bytes(before))
        eq.rollbackTaste()                                                       // откатывать нечего
        #expect(eq.activeProfile.taste == Taste(bassDB: 3, trebleDB: 1))
    }

    /// «2 из 3»: только запись (applied false), звук — P; «Поставить новый всё равно» — как строка 6.
    @Test func failedThenApplyAnyway() throws {
        let (eq, _) = try Self.controller()
        let before = eq.chain
        eq.applyLineResult(Self.record(), apply: false)
        #expect(eq.activeProfile.taste == Taste(bassDB: 3, trebleDB: 1))
        #expect(eq.activeProfile.previousTaste == nil && eq.activeProfile.lastTest?.applied == false)
        #expect(eq.chain == before)
        eq.applyLineResult(Self.record(), apply: true)
        #expect(eq.activeProfile.taste == Self.result && eq.activeProfile.lastTest?.applied == true)
        #expect(eq.activeProfile.previousTaste == Taste(bassDB: 3, trebleDB: 1))
    }

    /// «2 из 3» после принятого подбора: звучащий вкус и запись «Подобрано…» остаются; «Поставить новый всё равно» — ставит.
    @Test func failedKeepsAppliedRecord() throws {
        let (eq, _) = try Self.controller()
        let rec1 = Self.record()
        var rec2 = Self.record()
        rec2.at = rec1.at.addingTimeInterval(3600)
        rec2.result = Taste(lineDB: [-1, 0.5, 1, 0, 2])
        eq.applyLineResult(rec1, apply: true)
        eq.applyLineResult(rec2, apply: false)
        #expect(eq.activeProfile.lastTest?.at == rec1.at && eq.activeProfile.lastTest?.applied == true)
        #expect(eq.activeProfile.taste == rec1.result && eq.activeProfile.previousTaste == Taste(bassDB: 3, trebleDB: 1))
        eq.applyLineResult(rec2, apply: true)
        #expect(eq.activeProfile.taste == rec2.result && eq.activeProfile.previousTaste == rec1.result)
        #expect(eq.activeProfile.lastTest?.at == rec2.at && eq.activeProfile.lastTest?.applied == true)
    }

    /// «Без обработки» вкус не принимает: ни apply, ни запись подбора.
    @Test func flatProfileRefusesResult() throws {
        let (eq, _) = try Self.controller()
        eq.routeChanged(RouteTests.speaker)
        #expect(eq.activeProfile.kind == .flat)
        let flat = eq.activeProfile
        eq.applyLineResult(Self.record(), apply: true)
        eq.applyLineResult(Self.record(), apply: false)
        #expect(eq.activeProfile == flat)
    }

    /// Ползунки схемы five: оси режутся по диапазонам, схема и previousTaste не меняются.
    @Test func setTasteKeepsScheme() throws {
        let (eq, _) = try Self.controller()
        eq.applyLineResult(Self.record(), apply: true)
        var taste = eq.activeProfile.taste
        taste.airDB = 9
        eq.setTaste(taste)
        #expect(eq.activeProfile.taste.airDB == 3 && eq.activeProfile.taste.scheme == .five)
        #expect(eq.activeProfile.previousTaste == Taste(bassDB: 3, trebleDB: 1))
    }
}
