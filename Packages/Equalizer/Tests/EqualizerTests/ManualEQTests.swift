import CEQ
import Core
@testable import Equalizer
import Foundation
import Testing

/// Ручной эквалайзер (план 10, часть 2): 10 полос 31…16k, ±12 дБ шагом 0,5, «Расширенно» — частота ±½ октавы и Q.
struct ManualEQTests {
    @Test func bandsAndDefaults() {
        #expect(ManualEQ.nominalHz == [31.5, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16_000])
        #expect(ManualEQ.labels == ["31", "63", "125", "250", "500", "1к", "2к", "4к", "8к", "16к"])
        #expect(ManualEQ.kind(0) == .lowShelf && ManualEQ.kind(9) == .highShelf)
        #expect((1...8).allSatisfy { ManualEQ.kind($0) == .peak })
        // Углы полок — на ½ октавы внутрь от крайних полос: на подписанной частоте полка даёт почти всё усиление.
        #expect(abs(ManualEQ.defaultHz(0) - 31.5 * 2.0.squareRoot()) < 1e-9)
        #expect(abs(ManualEQ.defaultHz(9) - 16_000 / 2.0.squareRoot()) < 1e-9)
        #expect(ManualEQ.defaultHz(5) == 1000)
        #expect(ManualEQ.defaultQ(0) == 0.71 && ManualEQ.defaultQ(9) == 0.71 && ManualEQ.defaultQ(4) == 1.41)
        #expect(ManualEQ.qRange(4) == 0.3...8 && ManualEQ.qRange(0) == 0.3...1.41)
        let range = ManualEQ.hzRange(5)
        #expect(abs(range.lowerBound - 1000 / 2.0.squareRoot()) < 1e-9 && abs(range.upperBound - 1000 * 2.0.squareRoot()) < 1e-9)
        #expect(abs(ManualEQ.hzRange(0).lowerBound - 31.5) < 1e-9 && abs(ManualEQ.hzRange(0).upperBound - 63) < 1e-9)
        #expect(abs(ManualEQ.hzRange(9).lowerBound - 8000) < 1e-9 && abs(ManualEQ.hzRange(9).upperBound - 16_000) < 1e-9)
        #expect(ManualEQ.flat.isFlat && ManualEQ.flat.bands.count == 10)
        #expect(ManualEQ.flat.sections.allSatisfy { $0 == .identity })
    }

    /// Пик на подписанной частоте — ровно ползунок; полка — не меньше 79 % (угол на ½ октавы внутрь; у угла было бы 50 %).
    @Test func labelFrequencyGetsTheSliderGain() {
        for band in 0..<10 {
            var manual = ManualEQ.flat
            manual.bands[band].gainDB = 6
            let db = Section.responseDB(manual.sections, at: ManualEQ.nominalHz[band])
            if ManualEQ.kind(band) == .peak {
                #expect(abs(db - 6) < 0.01, "полоса \(band): \(db)")
            } else {
                #expect(db >= 4.7 && db <= 6.01, "полоса \(band): \(db)")
            }
        }
    }

    /// Значения из файла режутся: усиление ±12 (NaN — 0), частота в ±½ октавы, Q по виду полосы; ноль — тождество.
    @Test func sectionsAreClampedAndFinite() {
        var manual = ManualEQ.flat
        manual.bands[0] = ManualBand(gainDB: 20, freqHz: 5, q: 5)
        manual.bands[3] = ManualBand(gainDB: -30, freqHz: 10_000, q: 0.01)
        manual.bands[5] = ManualBand(gainDB: .nan, freqHz: .nan, q: .nan)
        manual.bands[7] = ManualBand(gainDB: 3, freqHz: .infinity, q: 50)
        let s = manual.sections
        #expect(s.count == 10)
        #expect(s[0] == Section(.lowShelf, 31.5, 12, q: 1.41))
        #expect(s[3] == Section(.peak, 250 * 2.0.squareRoot(), -12, q: 0.3))
        #expect(s[5] == .identity)
        #expect(s[7] == Section(.peak, 4000, 3, q: 8))
        #expect(s.allSatisfy { $0.freqHz.isFinite && $0.gainDB.isFinite && $0.q.isFinite })
        #expect(manual.resolvedHz(7) == 4000 && manual.resolvedQ(7) == 8)
    }

    /// Слой цепочки: после коррекции, до авто-громкости; подъём и оценка учитывают ручные полосы; со вкусом и
    /// тонкомпенсацией складывается.
    @Test func chainStacksManualWithTasteAndLoudness() {
        var profile = ExampleA.profile
        profile.taste = Taste(bassDB: 4, trebleDB: -1)
        let before = Chain.build(profile: profile, deltaL: 12)
        var manual = ManualEQ.flat
        manual.bands[5].gainDB = 6
        manual.bands[0].gainDB = 3
        profile.manual = manual
        let chain = Chain.build(profile: profile, deltaL: 12)
        #expect(SectionSlot.manual == 13..<23)
        #expect(chain.slots[SectionSlot.manual.lowerBound + 5] == Section(.peak, 1000, 6, q: 1.41))
        #expect(chain.slots[SectionSlot.manual.lowerBound] == Section(.lowShelf, ManualEQ.defaultHz(0), 3, q: 0.71))
        #expect(chain.slots[SectionSlot.manual.lowerBound + 1] == .identity)
        #expect(chain.slots[SectionSlot.bass] == before.slots[SectionSlot.bass])
        #expect(chain.slots[SectionSlot.loudness] == before.slots[SectionSlot.loudness])
        #expect(chain.manual == manual.sections)
        let all = chain.correction + chain.taste + [chain.loudness] + chain.manual
        #expect(chain.autoGain.maxBoostDB == max(0, Preamp.maxBoost(all)))
        #expect(chain.autoGain.maxBoostDB > before.autoGain.maxBoostDB)
        #expect(chain.autoGain.priorDB == -Preamp.bypassOffset(all))
        let at1k = chain.curve.min { abs($0.hz - 1000) < abs($1.hz - 1000) }!
        let old1k = before.curve.min { abs($0.hz - 1000) < abs($1.hz - 1000) }!
        #expect(abs(at1k.manual - Section.responseDB(manual.sections, at: at1k.hz)) < 1e-9)
        #expect(abs(at1k.total - (old1k.total + at1k.manual)) < 1e-9)
    }

    /// Старый формат (без `manual`) читается; полоса только с усилением — тоже; запись и чтение без потерь.
    @Test func oldFormatDecodesAndManualRoundTrips() throws {
        let old = #"{"id":"car","name":"Машина","kind":"car","builtin":true,"taste":{"bassDB":9,"trebleDB":-2},"loudness":false}"#
        let profile = try JSONDecoder().decode(EQProfile.self, from: Data(old.utf8))
        #expect(profile.manual == nil)
        #expect(Chain.build(profile: profile, deltaL: 0).manual.allSatisfy { $0 == .identity })
        let partial = #"{"bands":[{"gainDB":3},{"gainDB":-1.5,"freqHz":70,"q":2}]}"#
        let manual = try JSONDecoder().decode(ManualEQ.self, from: Data(partial.utf8))
        #expect(manual.band(0) == ManualBand(gainDB: 3))
        #expect(manual.band(1) == ManualBand(gainDB: -1.5, freqHz: 70, q: 2))
        #expect(manual.band(9) == ManualBand())                     // полос в файле меньше — недостающие ровные
        #expect(manual.sections.count == 10)
        var full = profile
        full.manual = manual
        let back = try JSONDecoder().decode(EQProfile.self, from: JSONEncoder().encode(full))
        #expect(back == full)
    }
}

/// Подписи и VoiceOver ручных полос: «125 герц, плюс 3 децибела».
struct ManualFormatTests {
    @Test func spokenBand() {
        #expect(EQFormat.spokenBand(hz: 125, gainDB: 3) == "125 герц, плюс 3 децибела")
        #expect(EQFormat.spokenBand(hz: 1000, gainDB: -2.5) == "1 килогерц, минус 2,5 децибела")
        #expect(EQFormat.spokenBand(hz: 31.5, gainDB: 0) == "31,5 герца, 0 децибел")
        #expect(EQFormat.spokenBand(hz: 16_000, gainDB: 12) == "16 килогерц, плюс 12 децибел")
        #expect(EQFormat.spokenBand(hz: 2000, gainDB: 1) == "2 килогерца, плюс 1 децибел")
        #expect(EQFormat.spokenBand(hz: 11_313.7, gainDB: 0.5) == "11,3 килогерца, плюс 0,5 децибела")
        #expect(EQFormat.spokenHz(63) == "63 герца")
        #expect(EQFormat.spokenHz(250) == "250 герц")
        #expect(EQFormat.spokenHz(4000) == "4 килогерца")
        #expect(EQFormat.spokenDB(-11) == "минус 11 децибел")
        #expect(EQFormat.spokenDB(4) == "плюс 4 децибела")
    }

    @Test func shortValues() {
        #expect(EQFormat.gain(3) == "+3")
        #expect(EQFormat.gain(-2.5) == "−2,5")
        #expect(EQFormat.gain(0) == "0")
        #expect(EQFormat.q(1.41) == "Q 1,41")
        #expect(EQFormat.q(8) == "Q 8")
    }
}

@MainActor
@Suite(.cleansTemp)
struct ManualControllerTests {
    static func controller(enabled: Bool = true) throws -> (EQController, StoragePaths) {
        var document = RouteTests.start
        document.enabled = enabled
        if !enabled { document.enabledByUser = true }                // выключил сам
        let paths = try ControllerTests.paths(document)
        return (EQController(paths: paths, log: { _ in }, output: RouteTests.airPods, volume: 0.625), paths)
    }

    static func saved(_ paths: StoragePaths) throws -> EQDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(EQDocument.self, from: Data(contentsOf: paths.equalizerURL))
    }

    @Test func gainIsSnappedClampedSavedAndPublished() throws {
        let (eq, paths) = try Self.controller()
        #expect(eq.manual == .flat)
        eq.setManualGain(4, 3.3)
        #expect(eq.manual.bands[4].gainDB == 3.5)
        eq.setManualGain(2, 40)
        #expect(eq.manual.bands[2].gainDB == 12)
        eq.setManualGain(2, .nan)
        #expect(eq.manual.bands[2].gainDB == 0)
        eq.setManualGain(11, 3)                                      // нет такой полосы — ничего
        #expect(eq.activeProfile.manual?.bands.count == 10)
        let params = ControllerTests.params(eq)
        let specs = withUnsafeBytes(of: params.specs) { Array($0.bindMemory(to: eq_section_spec.self)) }
        let slot = specs[SectionSlot.manual.lowerBound + 4]
        #expect(slot.kind == EQ_PK.rawValue && slot.freq_hz == 500 && slot.gain_db == 3.5)
        #expect(params.transition == EQ_SMOOTH.rawValue)
        eq.flush()
        #expect(try Self.saved(paths).profile(eq.activeProfileID)?.manual?.bands[4].gainDB == 3.5)
    }

    @Test func advancedFrequencyAndQAreClamped() throws {
        let (eq, _) = try Self.controller()
        eq.setManualHz(5, 5000)
        #expect(abs(eq.manual.resolvedHz(5) - 1000 * 2.0.squareRoot()) < 1e-9)
        eq.setManualQ(5, 0.1)
        #expect(eq.manual.resolvedQ(5) == 0.3)
        eq.setManualQ(0, 4)
        #expect(eq.manual.resolvedQ(0) == 1.41)
        #expect(eq.manual.isAdvanced)
    }

    /// «Сбросить» — ровно, провалом (скачок до ±12 дБ сразу в нескольких полосах), запись сразу.
    @Test func resetIsFlatWithDip() throws {
        let (eq, paths) = try Self.controller()
        eq.setManualGain(0, 12)
        eq.setManualHz(3, 300)
        _ = ControllerTests.params(eq)
        eq.resetManual()
        #expect(eq.manual == .flat && eq.activeProfile.manual == nil)
        let params = ControllerTests.params(eq)
        #expect(params.transition == EQ_DIP.rawValue)
        #expect(try Self.saved(paths).profile(eq.activeProfileID)?.manual == nil)
    }

    /// Выключенный эквалайзер: правка сохраняется и объясняется; «Без обработки» не правится.
    @Test func editsWhileOffAreExplainedAndFlatIsLocked() throws {
        let (off, _) = try Self.controller(enabled: false)
        off.setManualGain(5, 4)
        #expect(off.manual.bands[5].gainDB == 4)
        #expect(off.showsOffNote)
        let speaker = EQController(paths: try ControllerTests.paths(), log: { _ in }, output: RouteTests.speaker, volume: 0.5)
        #expect(speaker.activeProfileID == "flat")
        speaker.setManualGain(5, 4)
        #expect(speaker.manual == .flat)
    }
}
