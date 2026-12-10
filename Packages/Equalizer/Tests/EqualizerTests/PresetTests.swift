import Core
@testable import Equalizer
import Foundation
import Testing

/// Пресеты эквалайзера: шаблоны, из которых получается обычный свой профиль.
struct PresetTests {
    @Test func catalogIsValid() {
        #expect(EQPreset.all.count == 9)
        #expect(Set(EQPreset.all.map(\.id)).count == EQPreset.all.count)
        for preset in EQPreset.all {
            #expect(preset.gains.count == ManualEQ.bandCount, "\(preset.name)")
            for gain in preset.gains {
                #expect(gain.isFinite && ManualEQ.gainRange.contains(gain), "\(preset.name)")
                let steps = gain / ManualEQ.gainStep
                #expect(steps == steps.rounded(), "\(preset.name): \(gain) не на сетке 0,5")
            }
        }
    }

    @MainActor @Test func createFromPresetMakesActiveEditableProfile() throws {
        let eq = EQController(paths: try ControllerTests.paths(), log: { _ in }, output: ControllerTests.speaker, volume: 0.5)
        let preset = try #require(EQPreset.all.first { $0.id == "cayenne-bose" })
        let id = eq.createProfile(from: preset)
        let profile = try #require(eq.document.profile(id))
        #expect(id.hasPrefix("p-") && !profile.builtin)
        #expect(profile.name == preset.name && profile.kind == .car)
        #expect(profile.manual == preset.manual)
        #expect(eq.activeProfileID == id)
    }

    @Test func boseRoundTrips() throws {
        let preset = try #require(EQPreset.all.first { $0.id == "cayenne-bose" })
        let profile = ProfileEditor.make(id: "p-t", name: preset.name, start: .preset(preset), current: .flat, output: .car)
        let data = try JSONEncoder().encode(profile)
        let back = try JSONDecoder().decode(EQProfile.self, from: data)
        #expect(back.manual?.bands.map(\.gainDB) == [0, -1, -2.5, -2, -0.5, 0, 1, 0.5, 0, 1])
        #expect(back == profile)
    }
}
