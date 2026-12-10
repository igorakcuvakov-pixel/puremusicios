import Core
@testable import Equalizer
import Foundation
import Testing

/// Свои профили эквалайзера (план 10, часть 3): создать, переименовать, дублировать, сбросить, удалить;
/// у каждого выхода — свой запомненный профиль.
struct ProfileEditorTests {
    @Test func uniqueNames() {
        var document = EQDocument.initial
        #expect(ProfileEditor.uniqueName("Мой профиль", in: document) == "Мой профиль")
        document.profiles.append(EQProfile(id: "p-1", name: "Мой профиль", kind: .headphones, builtin: false))
        #expect(ProfileEditor.uniqueName("Мой профиль", in: document) == "Мой профиль 2")
        #expect(ProfileEditor.uniqueName("  мой ПРОФИЛЬ ", in: document) == "мой ПРОФИЛЬ 2")
        document.profiles.append(EQProfile(id: "p-2", name: "Мой профиль 2", kind: .headphones, builtin: false))
        #expect(ProfileEditor.uniqueName("Мой профиль", in: document) == "Мой профиль 3")
        #expect(ProfileEditor.uniqueName("Машина", in: document) == "Машина 2")             // встроенные тоже заняты
        #expect(ProfileEditor.uniqueName("Мой профиль", in: document, excluding: "p-1") == "Мой профиль")
        #expect(ProfileEditor.uniqueName("   ", in: document) == "Мой профиль 3")            // пустое — имя по умолчанию
    }

    /// Новый профиль: «Копия текущего» берёт вкус, ручные полосы, коррекцию и тонкомпенсацию; «Ровный» — ничего.
    /// Копия «Без обработки» правится: вид — по выходу.
    @Test func newProfileStarts() {
        var source = ExampleA.profile
        source.manual = ManualEQ(bands: [ManualBand(gainDB: 3, freqHz: 40, q: 1)])
        source.lastTest = nil
        let copy = ProfileEditor.make(id: "p-x", name: "Вечер", start: .copyOfCurrent, current: source, output: .headphones)
        #expect(copy.id == "p-x" && copy.name == "Вечер" && !copy.builtin && copy.kind == .headphones)
        #expect(copy.taste == source.taste && copy.correction == source.correction)
        #expect(copy.manual == source.manual && copy.loudness == source.loudness)
        let flat = ProfileEditor.make(id: "p-y", name: "Ровно", start: .flat, current: source, output: .car)
        #expect(flat.kind == .car && flat.taste == .neutral && flat.correction == nil && flat.manual == nil && !flat.loudness)
        let fromBypass = ProfileEditor.make(id: "p-z", name: "Колонка", start: .copyOfCurrent, current: .flat, output: .speaker)
        #expect(fromBypass.kind == .speaker)
        #expect(ProfileEditor.make(id: "p-w", name: "AirPlay", start: .flat, current: .flat, output: .other).kind == .speaker)
    }

    /// Старый файл (до ручных полос и enabledByUser) читается, и с ним работают все действия.
    @Test func oldFormatDocumentSupportsEditing() throws {
        let json = """
        {"schemaVersion": 1, "enabled": true, "pin": null,
         "profiles": [
           {"id": "flat", "name": "Без обработки", "kind": "flat", "builtin": true, "correction": null,
            "taste": {"bassDB": 0, "trebleDB": 0}, "loudness": false, "lastTest": null},
           {"id": "headphones", "name": "Наушники", "kind": "headphones", "builtin": true, "correction": null,
            "taste": {"bassDB": 0, "trebleDB": 0}, "loudness": false, "lastTest": null},
           {"id": "car", "name": "Машина", "kind": "car", "builtin": true, "correction": null,
            "taste": {"bassDB": 9, "trebleDB": -2}, "loudness": false, "lastTest": null},
           {"id": "p-5c1e0a7e", "name": "AirPods Pro 2", "kind": "headphones", "builtin": false, "correction": null,
            "taste": {"bassDB": 3, "trebleDB": 1}, "loudness": true, "lastTest": null}],
         "bindings": [
           {"key": {"portType": "BluetoothA2DPOutput", "uid": "AA:BB:CC:DD:EE:FF-tacl"}, "label": "AirPods Pro",
            "kind": "headphones", "profileID": "p-5c1e0a7e", "modelHint": "airpods-pro-2",
            "referenceVolume": 0.625, "lastSeen": "2026-12-07T19:41:02Z"}]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var document = try decoder.decode(EQDocument.self, from: Data(json.utf8))
        #expect(document.enabledByUser == nil && document.profiles.allSatisfy { $0.manual == nil })
        document = ProfileEditor.rename("p-5c1e0a7e", to: "AirPods дома", in: document)
        #expect(document.profile("p-5c1e0a7e")?.name == "AirPods дома")
        document = ProfileEditor.reset("car", in: document)
        #expect(document.profile("car")?.taste == .neutral)
        let (duplicated, id) = try #require(ProfileEditor.duplicate("p-5c1e0a7e", newID: "p-copy", in: document))
        #expect(id == "p-copy" && duplicated.profile("p-copy")?.name == "AirPods дома 2")
        #expect(duplicated.profile("p-copy")?.taste == Taste(bassDB: 3, trebleDB: 1))
    }

    /// Встроенные: не переименовываются и не удаляются, «Сбросить» возвращает исходное, имя и id сохраняются.
    @Test func builtinsResetButNeverRenameOrDelete() {
        var document = EQDocument.initial
        if let i = document.profiles.firstIndex(where: { $0.id == "car" }) {
            document.profiles[i].taste = Taste(bassDB: 9, trebleDB: -2)
            document.profiles[i].manual = ManualEQ(bands: [ManualBand(gainDB: 6)])
            document.profiles[i].loudness = true
        }
        #expect(ProfileEditor.rename("car", to: "Моя машина", in: document) == document)
        #expect(RouteResolver.deleteProfile("car", in: document).document == document)
        let reset = ProfileEditor.reset("car", in: document)
        #expect(reset.profile("car") == EQProfile.car)
        // Свой профиль «Сбросить» не трогает (у него есть «Удалить»).
        document.profiles.append(EQProfile(id: "p-1", name: "Мой", kind: .car, builtin: false, taste: Taste(bassDB: 5, trebleDB: 0)))
        #expect(ProfileEditor.reset("p-1", in: document) == document)
    }
}

@MainActor
@Suite(.cleansTemp)
struct ProfileControllerTests {
    static func controller(_ document: EQDocument = RouteTests.start, output: RouteOutput = RouteTests.airPods)
        throws -> (EQController, StoragePaths) {
        let paths = try ControllerTests.paths(document)
        return (EQController(paths: paths, log: { _ in }, output: output, volume: 0.625), paths)
    }

    static func saved(_ paths: StoragePaths) throws -> EQDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(EQDocument.self, from: Data(contentsOf: paths.equalizerURL))
    }

    /// «Для этого выхода»: профиль активен и запомнен выходом; запись сразу и целиком (atomic).
    @Test func createForThisOutput() throws {
        let (eq, paths) = try Self.controller()
        eq.setManualGain(5, 4)
        let original = eq.activeProfile
        let id = eq.createProfile(name: "Вечер", start: .copyOfCurrent, binding: .thisOutput)
        #expect(eq.activeProfileID == id && eq.activeProfile.name == "Вечер")
        #expect(eq.binding?.profileID == id && eq.document.pin == nil)
        #expect(eq.activeProfile.taste == original.taste && eq.activeProfile.manual == original.manual)
        #expect(eq.activeProfile.correction == original.correction && eq.activeProfile.loudness == original.loudness)
        #expect(eq.toast?.text == "Профиль «Вечер» создан")
        let saved = try Self.saved(paths)
        #expect(saved.profile(id)?.name == "Вечер" && saved.binding(RouteTests.airPods.key)?.profileID == id)
        #expect(saved.profile(original.id) == original)                    // исходный не тронут
    }

    /// «Вручную»: профиль активен до отключения, выход помнит прежний; пустое имя — «Мой профиль», повтор — «… 2».
    @Test func createManuallyAndDeduplicate() throws {
        let (eq, _) = try Self.controller()
        let first = eq.createProfile(name: "  ", start: .flat, binding: .manual)
        #expect(eq.activeProfile.name == "Мой профиль" && eq.activeProfile.taste == .neutral)
        #expect(eq.document.pin == Pin(key: RouteTests.airPods.key, profileID: first))
        #expect(eq.binding?.profileID == "p-5c1e0a7e")
        _ = eq.createProfile(name: "Мой профиль", start: .flat, binding: .manual)
        #expect(eq.activeProfile.name == "Мой профиль 2")
        #expect(eq.newProfileName == "Мой профиль 3")
    }

    /// Несколько профилей на выход; каждый выход помнит свой, автовыбор при смене выхода берёт запомненный.
    @Test func eachOutputRemembersItsProfile() throws {
        let (eq, _) = try Self.controller()
        let home = eq.createProfile(name: "AirPods дома", start: .copyOfCurrent, binding: .thisOutput)
        let street = eq.createProfile(name: "AirPods улица", start: .copyOfCurrent, binding: .thisOutput)
        #expect(eq.activeProfileID == street)
        eq.selectProfile(home, onlyUntilDisconnect: false)
        eq.routeChanged(RouteTests.speaker)
        #expect(eq.activeProfileID == "flat")
        let loud = eq.createProfile(name: "Динамик громче", start: .flat, binding: .thisOutput)
        #expect(eq.activeProfile.kind == .speaker && eq.isEditable)
        eq.routeChanged(RouteTests.airPods)
        #expect(eq.activeProfileID == home)
        eq.routeChanged(RouteTests.speaker)
        #expect(eq.activeProfileID == loud)
        let names = eq.document.profiles.map(\.name)
        #expect(names.contains("AirPods дома") && names.contains("AirPods улица") && names.contains("Динамик громче"))
    }

    @Test func renameDuplicateAndReset() throws {
        let (eq, paths) = try Self.controller()
        let id = eq.createProfile(name: "Вечер", start: .copyOfCurrent, binding: .thisOutput)
        eq.renameProfile(id, to: "AirPods Pro 2")                         // занято — с номером
        #expect(eq.activeProfile.name == "AirPods Pro 2 2")
        eq.renameProfile(id, to: " Ночь ")
        #expect(eq.activeProfile.name == "Ночь")
        eq.renameProfile(id, to: "")
        #expect(eq.activeProfile.name == "Ночь")
        eq.setManualGain(2, -3)
        let copy = eq.duplicateProfile(id)
        #expect(eq.activeProfileID == copy && eq.activeProfile.name == "Ночь 2")
        #expect(eq.activeProfile.manual == eq.document.profile(id)?.manual)
        #expect(eq.binding?.profileID == copy)
        eq.renameProfile("headphones", to: "Мои наушники")
        #expect(eq.document.profile("headphones")?.name == "Наушники")
        eq.selectProfile("headphones", onlyUntilDisconnect: false)
        eq.setTaste(bass: 5, treble: 2)
        eq.setManualGain(0, 6)
        eq.resetProfile("headphones")
        #expect(eq.activeProfile == EQProfile.headphones)
        #expect(try Self.saved(paths).profile("headphones") == EQProfile.headphones)
    }

    /// Удалить активный: выход возвращается к своему встроенному; закреплённый «вручную» — к запомненному.
    @Test func deletingActiveFallsBack() throws {
        let (eq, paths) = try Self.controller()
        let id = eq.createProfile(name: "Вечер", start: .copyOfCurrent, binding: .thisOutput)
        eq.deleteProfile(id)
        #expect(eq.activeProfileID == "headphones")
        #expect(eq.binding?.profileID == "headphones")
        #expect(eq.document.profile(id) == nil)
        #expect(try Self.saved(paths).profile(id) == nil)
        eq.selectProfile("p-5c1e0a7e", onlyUntilDisconnect: false)
        let pinned = eq.createProfile(name: "На сегодня", start: .flat, binding: .manual)
        eq.deleteProfile(pinned)
        #expect(eq.activeProfileID == "p-5c1e0a7e" && eq.document.pin == nil)
        eq.deleteProfile("car")                                            // встроенный — нет
        #expect(eq.document.profile("car") != nil)
    }
}
