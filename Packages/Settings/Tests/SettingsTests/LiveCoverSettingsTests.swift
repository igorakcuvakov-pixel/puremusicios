import Foundation
import Testing
@testable import Settings

extension SettingsKey where Value == LiveCoverSettings {
    static var testLiveCover: Self { .init("test.liveCoverSettings", default: .standard) }
}

private func decode(_ json: String) throws -> LiveCoverSettings {
    try JSONDecoder().decode(LiveCoverSettings.self, from: Data(json.utf8))
}

@Suite struct LiveCoverSettingsTests {
    @Test func defaultsAreGentle() {
        let settings = LiveCoverSettings.standard
        #expect(settings.isOn)
        #expect(settings.style == .breathe)
        #expect(settings.intensity == 0.5)
        #expect(settings.shake == 0)
        #expect(settings.background)
        #expect(settings.haptics == .off)
        #expect(settings.motion == .smooth)
        #expect(settings.tint == .cover)
    }

    @Test func stylesInPickerOrder() {
        #expect(LiveCoverSettings.Style.allCases
            == [.breathe, .halo, .beat, .ripples, .spectrum, .wave, .aura, .vinyl, .auto])
        #expect(LiveCoverSettings.Haptics.allCases == [.off, .light, .strong])
        #expect(LiveCoverSettings.Motion.allCases == [.smooth, .beats])
        #expect(LiveCoverSettings.Tint.allCases.first == .cover)
    }

    @Test func everyChoiceHasRussianTitleAndCaption() {
        for style in LiveCoverSettings.Style.allCases {
            #expect(!style.title.isEmpty)
            #expect(!style.caption.isEmpty)
        }
        // Движение — от баса: подписи стилей больше не обещают «громкость».
        #expect(LiveCoverSettings.Style.allCases.allSatisfy { !$0.caption.contains("громкост") })
        for haptics in LiveCoverSettings.Haptics.allCases { #expect(!haptics.title.isEmpty) }
        for motion in LiveCoverSettings.Motion.allCases { #expect(!motion.title.isEmpty) }
        #expect(Set(LiveCoverSettings.Tint.allCases.map(\.title)).count == LiveCoverSettings.Tint.allCases.count)
    }

    @Test func paletteHasColorsAndCoverHasNone() {
        #expect(LiveCoverSettings.Tint.cover.rgb == nil)
        for tint in LiveCoverSettings.Tint.allCases where tint != .cover {
            let rgb = tint.rgb
            #expect(rgb != nil)
            if let rgb { #expect([rgb.red, rgb.green, rgb.blue].allSatisfy { (0...1).contains($0) }) }
        }
    }

    @Test func roundTripsThroughJSON() throws {
        var settings = LiveCoverSettings.standard
        settings.isOn = false
        settings.style = .ripples
        settings.intensity = 0.8
        settings.shake = 0.8
        settings.background = false
        settings.haptics = .strong
        settings.motion = .beats
        settings.tint = .azure
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(LiveCoverSettings.self, from: data) == settings)
    }

    @Test func missingFieldsReadTheirDefaults() throws {
        let settings = try decode(#"{"style": "beat"}"#)
        #expect(settings.style == .beat)
        #expect(settings.isOn)
        #expect(settings.intensity == 0.5)
        #expect(settings.shake == 0)
        #expect(settings.background)
        #expect(settings.motion == .smooth)
        #expect(settings.tint == .cover)
    }

    @Test func unknownChoicesReadTheirDefaults() throws {
        let settings = try decode(#"{"style": "lasers", "band": "ultrasound", "haptics": "earthquake", "motion": "warp", "tint": "plaid"}"#)
        #expect(settings.style == .breathe)
        #expect(settings.haptics == .off)
        #expect(settings.motion == .smooth)
        #expect(settings.tint == .cover)
        #expect(try decode(#"{"style": "vinyl", "haptics": "light"}"#).style == .vinyl)
        #expect(try decode(#"{"haptics": "light"}"#).haptics == .light)
        #expect(try decode(#"{"style": "aura", "motion": "beats", "tint": "mint"}"#)
            == LiveCoverSettings(isOn: true, style: .aura, intensity: 0.5, shake: 0, background: true,
                                 motion: .beats, tint: .mint))
    }

    /// Старые настройки (тумблер «Тряска») читаются ползунком: включён — середина, выключен — 0. Старое поле `band`
    /// («на что реагирует») молча пропускается.
    @Test func oldShakeToggleMigratesToTheSlider() throws {
        let old = #"{"background":true,"band":"bass","haptics":"light","intensity":0.7,"isOn":true,"shake":true,"style":"beat"}"#
        let on = try decode(old)
        #expect(on.shake == LiveCoverSettings.legacyShake)
        #expect(on.style == .beat && on.haptics == .light && on.intensity == 0.7)
        #expect(on.motion == .smooth && on.tint == .cover)
        #expect(try decode(#"{"shake": false, "style": "halo"}"#).shake == 0)
        // Ползунок важнее тумблера; мусор вместо значения — по умолчанию; за краями — к краю.
        #expect(try decode(#"{"shake": true, "shakeStrength": 0.2}"#).shake == 0.2)
        #expect(try decode(#"{"shake": "yes"}"#).shake == 0)
        #expect(try decode(#"{"shakeStrength": 3}"#).shake == 1)
        #expect(try decode(#"{"shakeStrength": -1}"#).shake == 0)
        // Записанное новое значение больше не пишет старый тумблер и читается как есть.
        var settings = on
        settings.shake = 0.35
        let json = try #require(String(data: try JSONEncoder().encode(settings), encoding: .utf8))
        #expect(!json.contains(#""shake":"#))
        #expect(!json.contains("band"))
        #expect(try decode(json).shake == 0.35)
        settings.shake = .nan
        #expect(settings.shake == 0)
    }

    @MainActor
    @Test func oldStoredValueMigratesInTheStore() {
        let suite = "plastinka.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data(#"{"isOn":true,"shake":true,"style":"ripples"}"#.utf8), forKey: "plastinka.test.liveCoverSettings")
        let value = SettingsStore(defaults: defaults)[.testLiveCover]
        #expect(value.style == .ripples)
        #expect(value.shake == LiveCoverSettings.legacyShake)
    }

    @Test func intensityIsClamped() throws {
        #expect(try decode(#"{"intensity": 7}"#).intensity == 1)
        #expect(try decode(#"{"intensity": -2}"#).intensity == 0)
        var settings = LiveCoverSettings.standard
        settings.intensity = 1.5
        #expect(settings.intensity == 1)
        settings.intensity = .nan
        #expect(settings.intensity == 0.5)
    }

    @MainActor
    @Test func storedInSettings() {
        let suite = "plastinka.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        #expect(store[.testLiveCover] == .standard)
        var settings = LiveCoverSettings.standard
        settings.style = .halo
        store[.testLiveCover] = settings
        #expect(SettingsStore(defaults: defaults)[.testLiveCover].style == .halo)
        defaults.set(Data("{".utf8), forKey: "plastinka.test.liveCoverSettings")
        #expect(SettingsStore(defaults: defaults)[.testLiveCover] == .standard)
    }
}
