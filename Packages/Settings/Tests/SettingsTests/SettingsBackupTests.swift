import Foundation
import Observation
import Synchronization
import Testing
@testable import Settings

/// Настройки в резервной копии (план 23): все «plastinka.*», кроме состояния работы (`repack.*`).
@MainActor
@Suite struct SettingsBackupTests {
    private func withDefaults(_ body: (UserDefaults, UserDefaults) throws -> Void) rethrows {
        let first = "plastinka.tests.\(UUID().uuidString)"
        let second = "plastinka.tests.\(UUID().uuidString)"
        let a = UserDefaults(suiteName: first)!
        let b = UserDefaults(suiteName: second)!
        defer {
            a.removePersistentDomain(forName: first)
            b.removePersistentDomain(forName: second)
        }
        try body(a, b)
    }

    /// Настройки всех видов: Bool, Int, Double, String, массив, JSON-значение (живая обложка), просто байты.
    private func fill(_ store: SettingsStore) {
        store[.liveCover] = false
        store[.volume] = 11
        store[.order] = ["jamendo", "archive"]
        store[.layout] = .cover
        store[.testLiveCover] = LiveCoverSettings(isOn: true, style: .spectrum, intensity: 0.75, shake: 0.2,
                                                  background: false, haptics: .light, motion: .smooth, tint: .cover)
        store.defaults.set(0.35, forKey: "plastinka.test.gain")
        store.defaults.set(Data([0, 159, 146, 150]), forKey: "plastinka.test.bytes")
        store.defaults.set(["a": 1, "b": "два"], forKey: "plastinka.test.dict")
        // Состояние перепаковки — не настройка, в копию не идёт.
        store.defaults.set(true, forKey: "plastinka.repack.intent")
        // Чужой ключ — не наш.
        store.defaults.set("x", forKey: "other.key")
    }

    @Test func roundTripsEveryKind() throws {
        try withDefaults { a, b in
            let source = SettingsStore(defaults: a)
            fill(source)
            let data = try source.exportBackup()
            let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(json["repack.intent"] == nil && json["other.key"] == nil)
            #expect((json["test.liveCover"] as? [String: Any])?["bool"] as? Bool == false)
            #expect((json["test.volume"] as? [String: Any])?["int"] as? Int == 11)
            #expect((json["test.gain"] as? [String: Any])?["double"] as? Double == 0.35)
            #expect((json["test.liveCoverSettings"] as? [String: Any])?["json"] is [String: Any])

            let target = SettingsStore(defaults: b)
            let diff = try target.restore(data, replacing: false)
            #expect(diff.added.count == 8 && diff.changed.isEmpty && diff.removed.isEmpty)
            #expect(target[.liveCover] == false)
            #expect(target[.volume] == 11)
            #expect(target[.order] == ["jamendo", "archive"])
            #expect(target[.layout] == .cover)
            #expect(target[.testLiveCover] == source[.testLiveCover])
            #expect(b.double(forKey: "plastinka.test.gain") == 0.35)
            #expect(b.data(forKey: "plastinka.test.bytes") == Data([0, 159, 146, 150]))
            #expect(b.dictionary(forKey: "plastinka.test.dict")?["b"] as? String == "два")
            #expect(b.object(forKey: "plastinka.repack.intent") == nil)
            // Экспорт восстановленного — тот же документ.
            #expect(try SettingsBackup.decode(target.exportBackup()).keys.sorted()
                        == SettingsBackup.decode(data).keys.sorted())
            #expect(try target.restoreDiff(data, replacing: true).count == 0)
        }
    }

    @Test func mergeAddsOnlyMissingReplaceTakesAll() throws {
        try withDefaults { a, b in
            let source = SettingsStore(defaults: a)
            fill(source)
            let data = try source.exportBackup()
            let target = SettingsStore(defaults: b)
            target[.volume] = 3                                    // есть у нас, другое
            b.set("моё", forKey: "plastinka.test.onlyMine")         // нет в копии
            b.set(true, forKey: "plastinka.repack.stopped")         // состояние работы — не трогается
            let merge = try target.restoreDiff(data, replacing: false)
            #expect(!merge.added.contains("test.volume") && merge.changed.isEmpty && merge.removed.isEmpty)
            let replace = try target.restoreDiff(data, replacing: true)
            #expect(replace.changed == ["test.volume"])
            #expect(replace.removed == ["test.onlyMine"])

            try target.restore(data, replacing: false)
            #expect(target[.volume] == 3)
            #expect(b.string(forKey: "plastinka.test.onlyMine") == "моё")
            try target.restore(data, replacing: true)
            #expect(target[.volume] == 11)
            #expect(b.object(forKey: "plastinka.test.onlyMine") == nil)
            #expect(b.bool(forKey: "plastinka.repack.stopped"))
            #expect(b.string(forKey: "other.key") == nil)
        }
    }

    @Test func unknownTagsAndExcludedKeysAreSkipped() throws {
        try withDefaults { _, b in
            let data = Data(#"""
                {"test.volume": {"int": 4}, "test.future": {"quaternion": [1, 2, 3, 4]}, "repack.intent": {"bool": true},
                 "test.broken": "не объект"}
                """#.utf8)
            let target = SettingsStore(defaults: b)
            let diff = try target.restore(data, replacing: false)
            #expect(diff.added == ["test.volume"])
            #expect(target[.volume] == 4)
            #expect(b.object(forKey: "plastinka.repack.intent") == nil)
        }
    }

    @Test func restoreRedrawsObservers() throws {
        try withDefaults { a, b in
            let source = SettingsStore(defaults: a)
            fill(source)
            let target = SettingsStore(defaults: b)
            let fired = Fired()
            withObservationTracking { _ = target[.volume] } onChange: { fired.set() }
            try target.restore(try source.exportBackup(), replacing: false)
            #expect(fired.value)
        }
    }
}

private final class Fired: Sendable {
    private let flag = Mutex(false)
    func set() { flag.withLock { $0 = true } }
    var value: Bool { flag.withLock { $0 } }
}
