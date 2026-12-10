import Equalizer
import Foundation
import Testing

struct DocumentTests {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Пример §4.1 (с null и без встроенного «Наушники»).
    static let specJSON = """
    {"schemaVersion": 1, "enabled": true, "pin": null,
     "profiles": [
      {"id": "flat", "name": "Без обработки", "kind": "flat", "builtin": true, "correction": null,
       "taste": {"bassDB": 0, "trebleDB": 0}, "loudness": false, "lastTest": null},
      {"id": "car", "name": "Машина", "kind": "car", "builtin": true, "correction": null,
       "taste": {"bassDB": 0, "trebleDB": 0}, "loudness": false, "lastTest": null},
      {"id": "p-5c1e0a7e", "name": "AirPods Pro 2", "kind": "headphones", "builtin": false,
       "correction": {"source": {"builtin": {"id": "airpods-pro-2"}}, "declaredPreampDB": -3.3, "clampNotes": [],
                      "filters": [{"kind": "LSC", "freqHz": 105, "gainDB": 0.5, "q": 0.7}]},
       "taste": {"bassDB": 3, "trebleDB": 1}, "loudness": true,
       "lastTest": {"at": "2026-12-07T19:40:00Z", "axes": "headphones2", "controlsInconsistent": 0,
                    "confirmScore": 2, "result": {"bassDB": 3, "trebleDB": 1},
                    "trials": [{"a": [0, 0], "b": [8, -4], "answer": -2, "excerpt": 0, "control": false}]}}],
     "bindings": [
      {"key": {"portType": "BluetoothA2DPOutput", "uid": "AA:BB:CC:DD:EE:FF-tacl"}, "label": "AirPods Pro",
       "kind": "headphones", "profileID": "p-5c1e0a7e", "modelHint": "airpods-pro-2",
       "referenceVolume": 0.625, "lastSeen": "2026-12-07T19:41:02Z"},
      {"key": {"portType": "CarAudio", "uid": "CarAudio-7F3A"}, "label": "CarPlay",
       "kind": "car", "profileID": "car", "modelHint": null, "referenceVolume": null, "lastSeen": "2026-12-08T08:12:40Z"}]}
    """

    @Test func specExampleDecodes() throws {
        let document = try Self.decoder().decode(EQDocument.self, from: Data(Self.specJSON.utf8))
        #expect(document.profiles.count == 3)
        #expect(document.profile("p-5c1e0a7e")?.correction?.source == .builtin(id: "airpods-pro-2"))
        #expect(document.profile("p-5c1e0a7e")?.lastTest?.trials.first?.b == [8, -4])
        #expect(document.bindings[0].referenceVolume == 0.625)
        #expect(document.bindings[1].referenceVolume == nil)
        #expect(document.pin == nil)
    }

    /// Декод → энкод → декод даёт тот же документ, энкод стабилен по байтам (.sortedKeys).
    @Test func roundTripIsStable() throws {
        let document = try Self.decoder().decode(EQDocument.self, from: Data(Self.specJSON.utf8))
        let once = try Self.encoder().encode(document)
        let again = try Self.encoder().encode(try Self.decoder().decode(EQDocument.self, from: once))
        #expect(once == again)
        #expect(try Self.decoder().decode(EQDocument.self, from: once) == document)
        let text = String(decoding: once, as: UTF8.self)
        #expect(text.contains("\"builtin\" : {\n"))                      // источник коррекции — {"builtin": {"id": …}}
        #expect(!text.contains("null"))                                // пустые поля опускаются
    }

    @Test func builtinProfiles() {
        let document = EQDocument.initial
        #expect(document.schemaVersion == 1)
        #expect(document.enabled)                                      // план 10b: свой движок без пауз
        #expect(document.profiles.map(\.id) == ["flat", "headphones", "car"])
        #expect(document.profiles.map(\.name) == ["Без обработки", "Наушники", "Машина"])
        #expect(document.profiles.allSatisfy { $0.builtin && !$0.loudness && $0.taste == .neutral && $0.correction == nil })
    }
}
