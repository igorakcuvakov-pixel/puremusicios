import Core
@testable import Equalizer
import Foundation
import Testing

/// Эквалайзер в резервной копии библиотеки (план 23): документ как есть, «Объединить» — своё важнее, «Заменить
/// всё» — документ копии; восстановление — через контроллер (единственный писатель `equalizer.json`).
@MainActor
@Suite(.cleansTemp)
struct EQBackupTests {
    @Test func documentRoundTrips() throws {
        var document = RouteTests.start
        document.enabledByUser = true
        document.pin = Pin(key: RouteTests.airPods.key, profileID: "p-5c1e0a7e")
        document.profiles[1].louder = Louder(on: true, amount: 0.75)    // «Громче» (план 25) едет в копии
        document.louderNoteShown = true
        let data = try EQStore.encodeBackup(document)
        #expect(try EQStore.decodeBackup(data) == document)
        // Тот же JSON, что пишет `equalizer.json`: даты ISO-8601.
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let binding = try #require((json["bindings"] as? [[String: Any]])?.first)
        #expect(binding["lastSeen"] is String)
    }

    @Test func newerSchemaIsRefused() throws {
        var json = try #require(try JSONSerialization.jsonObject(with: EQStore.encodeBackup(.initial)) as? [String: Any])
        json["schemaVersion"] = EQDocument.currentSchema + 1
        let data = try JSONSerialization.data(withJSONObject: json)
        #expect(throws: EQBackupError.newerSchema(EQDocument.currentSchema + 1)) { try EQStore.decodeBackup(data) }
    }

    /// Незнакомые поля профиля (поле будущей версии той же схемы) — пропускаются.
    @Test func unknownFieldsAreTolerated() throws {
        var json = try #require(try JSONSerialization.jsonObject(with: EQStore.encodeBackup(RouteTests.start)) as? [String: Any])
        var profiles = try #require(json["profiles"] as? [[String: Any]])
        profiles[0]["futureKnob"] = ["on": true, "db": 3]               // «louder» уже настоящее поле (план 25)
        json["profiles"] = profiles
        json["futureSection"] = [1, 2]
        let decoded = try EQStore.decodeBackup(JSONSerialization.data(withJSONObject: json))
        #expect(decoded == RouteTests.start)
    }

    /// Свежая установка (встроенные не трогали) + копия: профили, привязки, закрепление, включённость — из копии.
    @Test func mergeIntoFreshInstallTakesTheBackup() {
        var backup = RouteTests.start
        if let i = backup.profiles.firstIndex(where: { $0.id == "headphones" }) {
            backup.profiles[i].taste = Taste(bassDB: 3, trebleDB: 1)
        }
        backup.pin = Pin(key: RouteTests.airPods.key, profileID: "p-5c1e0a7e")
        backup.enabled = false
        backup.enabledByUser = true
        let merged = EQDocument.initial.merging(backup)
        #expect(merged.profile("headphones")?.taste == Taste(bassDB: 3, trebleDB: 1))
        #expect(merged.profile("p-5c1e0a7e")?.name == "AirPods Pro 2")
        #expect(merged.bindings == backup.bindings)
        #expect(merged.pin == backup.pin)
        #expect(merged.enabled == false && merged.enabledByUser == true)
        #expect(Set(merged.profiles.map(\.id)) == Set(backup.profiles.map(\.id)))
    }

    /// Своё важнее: тронутый встроенный профиль, своя привязка того же выхода, своя включённость — остаются.
    @Test func mergeKeepsWhatTheUserChanged() {
        var local = EQDocument.initial
        if let i = local.profiles.firstIndex(where: { $0.id == "headphones" }) {
            local.profiles[i].taste = Taste(bassDB: -2, trebleDB: 0)
        }
        local.bindings = [RouteBinding(key: RouteTests.airPods.key, label: "Мои", kind: .headphones, profileID: "headphones",
                                       lastSeen: RouteTests.t0)]
        local.enabled = true
        local.enabledByUser = true
        var backup = RouteTests.start
        if let i = backup.profiles.firstIndex(where: { $0.id == "headphones" }) {
            backup.profiles[i].taste = Taste(bassDB: 5, trebleDB: 0)
        }
        backup.enabled = false
        backup.enabledByUser = true
        let merged = local.merging(backup)
        #expect(merged.profile("headphones")?.taste == Taste(bassDB: -2, trebleDB: 0))
        #expect(merged.binding(RouteTests.airPods.key)?.label == "Мои")
        #expect(merged.enabled)
        #expect(merged.profile("p-5c1e0a7e") != nil, "новый профиль копии добавлен")
        #expect(local.merging(local) == local)
    }

    /// Контроллер: документ копии пишется сразу, выход выбирает свой профиль заново.
    @Test func restoreGoesThroughTheController() throws {
        let paths = StoragePaths(root: TempFiles.url("eq-restore"))
        let eq = EQController(paths: paths, log: { _ in }, output: RouteTests.airPods, volume: 0.625)
        #expect(eq.activeProfileID == "headphones")
        var backup = RouteTests.start
        backup.schemaVersion = 0
        eq.restore(backup)
        #expect(eq.activeProfileID == "p-5c1e0a7e")
        backup.schemaVersion = EQDocument.currentSchema
        let saved = EQStore(url: paths.equalizerURL).document
        #expect(saved.profiles == backup.profiles && saved.bindings.map(\.key) == backup.bindings.map(\.key))
        #expect(saved.schemaVersion == EQDocument.currentSchema)
    }
}
