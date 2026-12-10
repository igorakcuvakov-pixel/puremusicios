import Foundation
import Observation
import Synchronization
import Testing
@testable import Settings

/// Ключи только для тестов (так же объявляют свои ключи секции настроек).
extension SettingsKey where Value == Bool {
    static var liveCover: Self { .init("test.liveCover", default: true) }
}

extension SettingsKey where Value == Int {
    static var volume: Self { .init("test.volume", default: 7) }
}

extension SettingsKey where Value == String? {
    static var clientID: Self { .init("test.clientID", default: nil) }
}

extension SettingsKey where Value == [String] {
    static var order: Self { .init("test.order", default: ["youtube", "jamendo"]) }
}

enum Layout: String, SettingsValue {
    case classic, cover
}

extension SettingsKey where Value == Layout {
    static var layout: Self { .init("test.layout", default: .classic) }
}

/// Каждый тест — в своём домене UserDefaults, домен стирается в конце.
@MainActor
private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
    let suite = "plastinka.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    try body(defaults)
}

@MainActor
@Suite struct SettingsStoreTests {
    @Test func missingKeyReadsTheDefault() {
        withDefaults { defaults in
            let store = SettingsStore(defaults: defaults)
            #expect(store[.liveCover] == true)
            #expect(store[.volume] == 7)
            #expect(store[.clientID] == nil)
            #expect(store[.order] == ["youtube", "jamendo"])
            #expect(store[.layout] == .classic)
        }
    }

    @Test func writeIsStoredUnderThePrefixedKeyAndSurvivesANewStore() {
        withDefaults { defaults in
            let store = SettingsStore(defaults: defaults)
            store[.liveCover] = false
            store[.volume] = 3
            store[.clientID] = "abc123"
            store[.order] = ["jamendo", "youtube"]
            store[.layout] = .cover

            #expect(defaults.object(forKey: "plastinka.test.liveCover") as? Bool == false)
            #expect(defaults.object(forKey: "plastinka.test.volume") as? Int == 3)
            #expect(defaults.object(forKey: "plastinka.test.clientID") as? String == "abc123")
            #expect(defaults.object(forKey: "plastinka.test.order") as? [String] == ["jamendo", "youtube"])
            #expect(defaults.object(forKey: "plastinka.test.layout") as? String == "cover")
            #expect(defaults.object(forKey: "test.volume") == nil)

            let reopened = SettingsStore(defaults: defaults)
            #expect(reopened[.liveCover] == false)
            #expect(reopened[.volume] == 3)
            #expect(reopened[.clientID] == "abc123")
            #expect(reopened[.order] == ["jamendo", "youtube"])
            #expect(reopened[.layout] == .cover)
        }
    }

    @Test func nilOptionalRemovesTheKey() {
        withDefaults { defaults in
            let store = SettingsStore(defaults: defaults)
            store[.clientID] = "abc123"
            store[.clientID] = nil
            #expect(defaults.object(forKey: "plastinka.test.clientID") == nil)
            #expect(store[.clientID] == nil)
        }
    }

    @Test func valueOfAnotherTypeFallsBackToTheDefault() {
        withDefaults { defaults in
            defaults.set("громко", forKey: "plastinka.test.volume")
            defaults.set("mosaic", forKey: "plastinka.test.layout")
            defaults.set([1, 2], forKey: "plastinka.test.order")
            let store = SettingsStore(defaults: defaults)
            #expect(store[.volume] == 7)
            #expect(store[.layout] == .classic)
            #expect(store[.order] == ["youtube", "jamendo"])
        }
    }

    @Test func resetReturnsTheDefault() {
        withDefaults { defaults in
            let store = SettingsStore(defaults: defaults)
            store[.volume] = 3
            store.reset(.volume)
            #expect(store[.volume] == 7)
            #expect(defaults.object(forKey: "plastinka.test.volume") == nil)
        }
    }

    @Test func readersAreNotifiedOfAWrite() {
        withDefaults { defaults in
            let store = SettingsStore(defaults: defaults)
            let changed = Flag()
            withObservationTracking {
                _ = store[.liveCover]
            } onChange: {
                changed.set()
            }
            #expect(!changed.value)
            store[.liveCover] = false
            #expect(changed.value)
        }
    }

    @Test func readersAreNotifiedOfAReset() {
        withDefaults { defaults in
            let store = SettingsStore(defaults: defaults)
            store[.volume] = 3
            let changed = Flag()
            withObservationTracking {
                _ = store[.volume]
            } onChange: {
                changed.set()
            }
            store.reset(.volume)
            #expect(changed.value)
        }
    }

    @Test func keysAreEqualByName() {
        #expect(SettingsKey<Int>("a", default: 1) == SettingsKey<Int>("a", default: 2))
        #expect(SettingsKey<Int>("a", default: 1) != SettingsKey<Int>("b", default: 1))
    }
}

/// Флажок, который можно взвести из onChange (замыкание @Sendable).
private final class Flag: Sendable {
    private let raised = Mutex(false)
    var value: Bool { raised.withLock { $0 } }
    func set() { raised.withLock { $0 = true } }
}
