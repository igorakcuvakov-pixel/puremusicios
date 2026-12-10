import Equalizer
import Foundation
import Testing

@MainActor
@Suite(.cleansTemp)
struct StoreTests {
    static func tempURL() -> URL {
        TempFiles.url("eq").appending(path: "equalizer.json")
    }

    @Test func missingFileGivesBuiltins() {
        let store = EQStore(url: Self.tempURL())
        #expect(store.document == .initial)
        #expect(store.issue == nil)
    }

    @Test func writesImmediatelyAndReadsBack() throws {
        let url = Self.tempURL()
        let store = EQStore(url: url)
        store.update(immediately: true) { $0.profiles.append(ExampleA.profile) }
        let again = EQStore(url: url)
        #expect(again.document == store.document)
        #expect(again.document.profile("p-5c1e0a7e")?.taste == Taste(bassDB: 4, trebleDB: -1))
    }

    /// План 10b: первый запуск — эквалайзер включён. Файл версии на tap (выключен по умолчанию, пользователь не трогал,
    /// `enabledByUser` нет) читается включённым; выбор пользователя — как записан.
    @Test func firstRunDefaultIsOnUnlessUserChose() throws {
        #expect(EQStore(url: Self.tempURL()).document.enabled)
        func stored(_ enabled: Bool, byUser: Bool?) throws -> Bool {
            let url = Self.tempURL()
            var document = EQDocument.initial
            document.enabled = enabled
            document.enabledByUser = byUser
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(document).write(to: url)
            return EQStore(url: url).document.enabled
        }
        #expect(try stored(false, byUser: nil))                       // tap-версия, не трогал — теперь включён
        #expect(try !stored(false, byUser: true))                     // выключил сам — остаётся выключенным
        #expect(try stored(true, byUser: true))
    }

    /// Отложенная запись: не раньше 0,5 с после изменения — и в итоге случается. MainActor делят параллельные тесты
    /// (синхронные рендеры стендов в отладочной сборке держат его десятки секунд, запись опаздывала на 60+ с), поэтому
    /// потолка по часам в цикле нет — его заменяет `.timeLimit`; проверка «не раньше задержки» — та же.
    @Test(.timeLimit(.minutes(3))) func debounceWritesAfterDelay() async throws {
        let url = Self.tempURL()
        let store = EQStore(url: url)
        let start = ContinuousClock.now
        store.update(immediately: false) {
            $0.enabled = false
            $0.enabledByUser = true
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        while !FileManager.default.fileExists(atPath: url.path) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let written = ContinuousClock.now - start
        #expect(written >= .seconds(EQConstants.saveDelaySeconds), "файл появился через \(written)")
        #expect(EQStore(url: url).document.enabled == false)
    }

    @Test func flushWritesPending() {
        let url = Self.tempURL()
        let store = EQStore(url: url)
        store.update(immediately: false) {
            $0.enabled = false
            $0.enabledByUser = true
        }
        store.flush()
        #expect(EQStore(url: url).document.enabled == false)
    }

    @Test func corruptFileIsRenamed() throws {
        let url = Self.tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ не json".utf8).write(to: url)
        var logged: [String] = []
        let store = EQStore(url: url, log: { logged.append($0) },
                            now: { Date(timeIntervalSince1970: 1_796_000_000) })
        #expect(store.document == .initial)
        guard case .corrupt(let backup) = store.issue else { Issue.record("нет .corrupt"); return }
        #expect(backup.hasPrefix("equalizer.corrupt-") && backup.hasSuffix(".json") && !backup.contains(":"))
        #expect(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().appending(path: backup).path))
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(logged.count == 1)
    }

    @Test func newerSchemaIsNeverOverwritten() throws {
        let url = Self.tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data(#"{"schemaVersion": 2, "future": true}"#.utf8)
        try original.write(to: url)
        let store = EQStore(url: url)
        #expect(store.issue == .newerSchema(2))
        store.update(immediately: true) { $0.enabled = false }
        #expect(store.document.enabled == false)                     // в памяти меняется
        #expect(try Data(contentsOf: url) == original)                // файл не тронут
    }
}

struct RouteTests {
    static let t0 = Date(timeIntervalSince1970: 1_796_000_000)
    static let speaker = RouteOutput(portType: "Speaker", portName: "Динамик iPhone", uid: "Built-In Speaker")
    static let airPods = RouteOutput(portType: "BluetoothA2DPOutput", portName: "AirPods Pro", uid: "AA:BB:CC:DD:EE:FF-tacl")
    static let carPlay = RouteOutput(portType: "CarAudio", portName: "CarPlay", uid: "CarAudio-7F3A")
    static let kia = RouteOutput(portType: "BluetoothA2DPOutput", portName: "Kia Ceed", uid: "11:22:33:44:55:66-tacl")

    /// Документ Example D до шага 1: профиль «AirPods Pro 2» привязан к AirPods.
    static var start: EQDocument {
        var document = EQDocument.initial
        document.enabled = true                                      // пользователь включил эквалайзер и настроил AirPods
        var profile = ExampleA.profile
        profile.name = "AirPods Pro 2"
        document.profiles.append(profile)
        document.bindings = [RouteBinding(key: airPods.key, label: "AirPods Pro", kind: .headphones,
                                          profileID: profile.id, modelHint: "airpods-pro-2",
                                          referenceVolume: 0.625, lastSeen: t0)]
        return document
    }

    @Test func exampleDSteps1to7() {
        var document = Self.start
        // 1. Динамик → правило 6, flat.
        var d = RouteResolver.resolve(Self.speaker, in: document, now: Self.t0)
        #expect((d.profileID, d.rule, d.prompt) == ("flat", 6, nil))
        document = d.document
        // 2. AirPods → правило 2, профиль привязки.
        d = RouteResolver.resolve(Self.airPods, in: document, now: Self.t0)
        #expect((d.profileID, d.rule) == ("p-5c1e0a7e", 2))
        document = d.document
        // 3. CarPlay → правило 3, создана привязка kind car.
        d = RouteResolver.resolve(Self.carPlay, in: document, now: Self.t0)
        #expect((d.profileID, d.rule) == ("car", 3))
        #expect(d.document.binding(Self.carPlay.key)?.kind == .car)
        document = d.document
        // 4. Kia Ceed по Bluetooth → правило 5, «Наушники» + вопрос.
        d = RouteResolver.resolve(Self.kia, in: document, now: Self.t0)
        #expect((d.profileID, d.rule) == ("headphones", 5))
        #expect(d.prompt == .newDevice(label: "Kia Ceed", key: Self.kia.key))
        document = d.document
        // 5. «Это машина» → в следующий раз правило 2 сразу «Машина».
        document = RouteResolver.markCar(Self.kia.key, isCar: true, in: document)
        d = RouteResolver.resolve(Self.kia, in: document, now: Self.t0)
        #expect((d.profileID, d.rule, d.prompt) == ("car", 2, nil))
        document = d.document
        // 6. Закрепление flat на AirPods → правило 1.
        document = RouteResolver.pin("flat", for: Self.airPods, in: document)
        d = RouteResolver.resolve(Self.airPods, in: document, now: Self.t0)
        #expect((d.profileID, d.rule) == ("flat", 1))
        document = d.document
        // 7. Динамик: закрепление другого ключа снято → правило 6; AirPods снова свой профиль.
        d = RouteResolver.resolve(Self.speaker, in: document, now: Self.t0)
        #expect((d.profileID, d.rule) == ("flat", 6))
        #expect(d.document.pin == nil)
        d = RouteResolver.resolve(Self.airPods, in: d.document, now: Self.t0)
        #expect((d.profileID, d.rule) == ("p-5c1e0a7e", 2))
    }

    @Test func uidChangeAsksAndConfirms() {
        let changed = RouteOutput(portType: "BluetoothA2DPOutput", portName: "AirPods Pro", uid: "AA:BB:CC:DD:EE:00-tacl")
        let d = RouteResolver.resolve(changed, in: Self.start, now: Self.t0)
        #expect((d.profileID, d.rule) == ("p-5c1e0a7e", 4))
        #expect(d.prompt == .sameDevice(label: "AirPods Pro", newKey: changed.key, oldKey: Self.airPods.key))
        #expect(d.document.bindings.count == 1)                       // молча ничего не перепривязано
        let yes = RouteResolver.confirmSameDevice(newKey: changed.key, oldKey: Self.airPods.key, in: d.document, now: Self.t0)
        #expect(yes.bindings.map(\.key) == [changed.key])
        let no = RouteResolver.rejectSameDevice(changed, in: d.document, now: Self.t0)
        #expect(no.bindings.count == 2)
        #expect(no.binding(changed.key)?.profileID == "headphones")
    }

    @Test func otherOutputsAreFlat() {
        let airPlay = RouteOutput(portType: "AirPlay", portName: "Гостиная", uid: "ap-1")
        let d = RouteResolver.resolve(airPlay, in: .initial, now: Self.t0)
        #expect((d.profileID, d.rule, d.prompt) == ("flat", 7, nil))
        #expect(d.document.bindings.isEmpty)
    }

    @Test func deletingProfileMovesBindings() {
        let result = RouteResolver.deleteProfile("p-5c1e0a7e", in: RouteResolver.pin("p-5c1e0a7e", for: Self.airPods, in: Self.start))
        #expect(result.moved == ["AirPods Pro"])
        #expect(result.document.binding(Self.airPods.key)?.profileID == "headphones")
        #expect(result.document.pin == nil)
        #expect(RouteResolver.deleteProfile("flat", in: Self.start).document == Self.start)   // встроенный не удаляется
    }
}
