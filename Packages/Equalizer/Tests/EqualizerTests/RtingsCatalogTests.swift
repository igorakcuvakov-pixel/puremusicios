import Equalizer
import Foundation
import Testing

struct RtingsCatalogTests {
    @Test func everyEntryDecodes() throws {
        let catalog = try RtingsCatalog.shared()
        #expect(catalog.entries.count > 700)
        #expect(Set(catalog.entries.map(\.id)).count == catalog.entries.count)
        #expect(catalog.attribution.contains("AutoEQ") && catalog.attribution.contains("RTINGS"))
        for e in catalog.entries {
            #expect(!e.brand.isEmpty && !e.name.isEmpty && e.id.hasPrefix("rtings-"))
            #expect(!e.filters.isEmpty && e.preamp.isFinite)
        }
    }

    @Test func onlySupportedFilterTypes() throws {
        for e in try RtingsCatalog.shared().entries {
            for f in e.filters {
                #expect(FilterKind(rawValue: f.kind) != nil, "\(e.id): \(f.kind)")
            }
        }
    }

    @Test func clampPolicyHolds() throws {
        for e in try RtingsCatalog.shared().entries {
            let c = try AutoEQ.builtin(e.id)
            #expect(c.source == .builtin(id: e.id))
            #expect(c.filters.count <= EQConstants.maxCorrectionFilters)
            for f in c.filters {
                #expect(abs(f.gainDB) <= EQConstants.singleFilterLimitDB + 1e-9, "\(e.id)")
                #expect(EQConstants.freqRange.contains(f.freqHz) && EQConstants.qRange.contains(f.q))
            }
            #expect(Preamp.maxBoost(c.filters.map { Section($0) }) <= EQConstants.correctionBoostLimitDB + 1e-3, "\(e.id)")
        }
    }

    /// Сверка с исходным файлом AutoEq 7ae0f56: results/Rtings/Bruel & Kjaer 5128 over-ear/AKG K361/AKG K361 ParametricEQ.txt
    @Test func knownModelMatchesSource() throws {
        let e = try #require(RtingsCatalog.entry(id: "rtings-akg-k361"))
        #expect(e.brand == "AKG" && e.name == "K361" && e.type == .overEar && e.rig == "5128")
        #expect(e.preamp == -4.7 && e.filters.count == 10)
        #expect(e.filters[0] == RtingsEntry.Filter(kind: "LSC", freqHz: 105, gainDB: -1.8, q: 0.70))
        #expect(e.filters[1] == RtingsEntry.Filter(kind: "PK", freqHz: 4459, gainDB: 4.9, q: 2.75))
        #expect(e.filters[5] == RtingsEntry.Filter(kind: "HSC", freqHz: 10000, gainDB: 4.7, q: 0.70))
        #expect(e.filters[9] == RtingsEntry.Filter(kind: "PK", freqHz: 1751, gainDB: 1.0, q: 3.45))
        #expect(try AutoEQ.builtin(e.id).declaredPreampDB == -4.7)
        #expect(AutoEQ.modelName(e.id) == "AKG K361")
    }

    @Test func oldAirPodsIDsStillResolve() throws {
        for id in ["airpods-pro-2", "airpods-max", "airpods-4", "airpods-4-anc"] {
            #expect(try AutoEQ.builtin(id).source == .builtin(id: id))
        }
        #expect(AutoEQ.modelName("airpods-max") == "AirPods Max")
        #expect(throws: AutoEQError.missingBuiltin("rtings-nope")) { try AutoEQ.builtin("rtings-nope") }
    }
}
