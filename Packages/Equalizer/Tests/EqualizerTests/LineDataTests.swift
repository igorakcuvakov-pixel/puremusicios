@testable import Equalizer
import Foundation
import Testing

/// Данные подбора поиском по линии (спека 2026-12-07, §4.1): ключи аддитивные, схема 1 без миграции.
struct LineDataTests {
    static func compact() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    /// Старый профиль: новых ключей нет → оси 0, схема two, previousTaste nil, у lastTest новые поля nil.
    @Test func tasteDecodesOldProfile() throws {
        let taste = try DocumentTests.decoder().decode(Taste.self, from: Data(#"{"bassDB": 3, "trebleDB": 1}"#.utf8))
        #expect(taste == Taste(bassDB: 3, trebleDB: 1))
        #expect(taste.warmthDB == 0 && taste.presenceDB == 0 && taste.highDB == 0 && taste.airDB == 0)
        #expect(taste.scheme == .two)
        let json = #"""
        {"id": "p-1", "name": "AirPods Pro 2", "kind": "headphones", "builtin": false, "loudness": false,
         "taste": {"bassDB": 3, "trebleDB": 1},
         "lastTest": {"at": "2026-12-06T10:00:00Z", "axes": "headphones2", "trials": [], "controlsInconsistent": 0,
                      "result": {"bassDB": 3, "trebleDB": 1}}}
        """#
        let profile = try DocumentTests.decoder().decode(EQProfile.self, from: Data(json.utf8))
        #expect(profile.previousTaste == nil)
        #expect(profile.lastTest?.lineSteps == nil && profile.lastTest?.validation == nil && profile.lastTest?.applied == nil)
    }

    /// Схема five туда и обратно; вывод `.sortedKeys` — как в §4.1.
    @Test func tasteRoundTripFive() throws {
        let taste = Taste(lineDB: [2.7, -1.2, 0.6, -1.2, 0.1])
        #expect(taste.scheme == .five && taste.trebleDB == 0 && taste.lineDB == [2.7, -1.2, 0.6, -1.2, 0.1])
        let data = try Self.compact().encode(taste)
        #expect(String(decoding: data, as: UTF8.self)
            == #"{"airDB":0.1,"bassDB":2.7,"highDB":-1.2,"presenceDB":0.6,"scheme":"five","trebleDB":0,"warmthDB":-1.2}"#)
        #expect(try DocumentTests.decoder().decode(Taste.self, from: data) == taste)
    }

    /// Неизвестная схема — ошибка декодирования (§6).
    @Test func unknownSchemeFails() {
        #expect(throws: DecodingError.self) {
            try DocumentTests.decoder().decode(Taste.self,
                                               from: Data(#"{"bassDB": 3, "trebleDB": 0, "scheme": "seven"}"#.utf8))
        }
    }

    /// TestRecord с lineSteps, validation, applied — равенство; у шага по оси ключа ei нет.
    @Test func lineStepRecordRoundTrip() throws {
        let step = LineStep(kind: "axis", from: [-4, 0, 0, 0, 0], to: [6, 0, 0, 0, 0], reversed: false, start: 0.46,
                            chosen: 0.675, excerpts: [0], seconds: 31.5, ei: nil)
        let record = TestRecord(at: Date(timeIntervalSince1970: 1_796_668_930), axes: "line5", trials: [],
                                controlsInconsistent: 0, confirmScore: nil,
                                result: Taste(lineDB: [2.7, -1.2, 0.6, -1.2, 0.1]), lineSteps: [step],
                                validation: [ValidationTrial(against: "neutral", excerpt: 0, newOnSide: 1, pickedNew: true)],
                                applied: true)
        let data = try Self.compact().encode(record)
        #expect(try DocumentTests.decoder().decode(TestRecord.self, from: data) == record)
        let stepJSON = String(decoding: try Self.compact().encode(step), as: UTF8.self)
        #expect(stepJSON == #"{"chosen":0.675,"excerpts":[0],"from":[-4,0,0,0,0],"kind":"axis","reversed":false,"#
            + #""seconds":31.5,"start":0.46,"to":[6,0,0,0,0]}"#)
        var profile = EQProfile.headphones
        profile.previousTaste = Taste(bassDB: 3, trebleDB: 1)
        #expect(try DocumentTests.decoder().decode(EQProfile.self, from: Self.compact().encode(profile)) == profile)
    }

    /// Подпись схемы five (§3.4): дата подбора и счёт проверки.
    @Test func lineTestCaption() {
        let utc = TimeZone(identifier: "UTC")!
        let trial = ValidationTrial(against: "neutral", excerpt: 0, newOnSide: 1, pickedNew: true)
        var record = TestRecord(at: Date(timeIntervalSince1970: 1_796_668_930), axes: "line5", trials: [],
                                controlsInconsistent: 0, confirmScore: nil, result: .neutral,
                                validation: [trial, trial, trial])
        #expect(EQFormat.lineTestCaption(record, timeZone: utc) == "Подобрано 7 дек: выбран в 3 из 3")
        record.validation = []
        #expect(EQFormat.lineTestCaption(record, timeZone: utc) == "Подобрано 7 дек")
        record.applied = false                                              // «Вернуть как было»: на ползунках прежний вкус
        #expect(EQFormat.lineTestCaption(record, timeZone: utc) == nil)
        record.applied = true
        #expect(EQFormat.lineTestCaption(record, timeZone: utc) == "Подобрано 7 дек")
        record.axes = "headphones2"
        #expect(EQFormat.lineTestCaption(record, timeZone: utc) == nil)
    }
}
