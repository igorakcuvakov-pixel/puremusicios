import Equalizer
import Foundation
import Testing

struct AutoEQTests {
    static let exampleC = """
    Preamp: -6,2 dB
    Filter 1: ON LSC Fc 105 Hz Gain 12.7 dB Q 0.70
    Filter 2: ON PK Fc 49 Hz Gain -13.2 dB Q 0.44
    Filter 3: ON LP Fc 18000 Hz Gain 0 dB Q 0.71
    Filter 4: OFF PK Fc 3000 Hz Gain 2.0 dB Q 1.00
    """

    /// M3: «nan», «inf», переполнение — честная ошибка по-русски с номером строки; в фильтры ничего не уходит.
    @Test func nonNumbersAreRejected() {
        for token in ["nan", "NaN", "inf", "-inf", "infinity", "1e999"] {
            let text = "Preamp: -3 dB\nFilter 1: ON PK Fc 1000 Hz Gain \(token) dB Q 1.0"
            #expect(throws: AutoEQError.notANumber(line: 2, token: token)) { try AutoEQ.parse(text) }
        }
        #expect(throws: AutoEQError.notANumber(line: 1, token: "nan")) {
            try AutoEQ.parse("Preamp: nan dB\nFilter 1: ON PK Fc 1000 Hz Gain 1 dB Q 1")
        }
        #expect(throws: AutoEQError.notANumber(line: 1, token: "inf")) {
            try AutoEQ.parse("Filter 1: ON PK Fc inf Hz Gain 1 dB Q 1")
        }
        #expect(AutoEQError.notANumber(line: 3, token: "nan").errorDescription
            == "Строка 3: «nan» — не число. Поправь текст и вставь снова")
    }

    /// Example A, шаг 2: 6 фильтров без изменений, Preamp −3,3 только для показа.
    @Test func exampleA() throws {
        let correction = try AutoEQ.imported(text: ExampleA.autoEQ, name: "AirPods Pro 2")
        #expect(correction.filters == ExampleA.filters)
        #expect(correction.declaredPreampDB == -3.3)
        #expect(correction.clampNotes.isEmpty)
        #expect(correction.source == .imported(name: "AirPods Pro 2", text: ExampleA.autoEQ))
    }

    /// Example C: «,» → «.», LP с заметкой, OFF молча, C3 сохраняет пропорцию 12,7 : 13,2.
    @Test func exampleC() throws {
        let correction = try AutoEQ.imported(text: Self.exampleC, name: "AirPods 4 (ANC on)")
        #expect(correction.declaredPreampDB == -6.2)
        #expect(correction.filters.count == 2)
        #expect(abs(correction.filters[0].gainDB - 7.697) <= 0.01)
        #expect(abs(correction.filters[1].gainDB - -8.0) <= 0.01)
        #expect(correction.clampNotes == [
            "Фильтр 3: тип LP не поддерживается",
            "Фильтры 1 и 2 (+12,7 / −13,2 дБ) — противонаправленная пара, ослаблены ×0,61",
        ])
        let before = [Section(.lowShelf, 105, 12.7, q: 0.7), Section(.peak, 49, -13.2, q: 0.44)]
        let after = correction.filters.map(Section.init)
        #expect(abs(Preamp.maxBoost(before) - 5.4715) <= 0.01)
        #expect(abs(Preamp.maxBoost(after) - 3.2803) <= 0.01)
        for (hz, was, now) in [(49.0, -1.309, -0.721), (150, -2.676, -1.697), (400, -1.174, -0.606)] {
            #expect(abs(Section.responseDB(before, at: hz) - was) <= 0.01, "\(hz) Hz")
            #expect(abs(Section.responseDB(after, at: hz) - now) <= 0.01, "\(hz) Hz")
        }
    }

    /// Другой формат AutoEQ — ошибка с подсказкой, ничего не сохраняется.
    @Test func graphicEQIsRejected() {
        #expect(throws: AutoEQError.noFilters) { try AutoEQ.parse("GraphicEQ: 20 -3.1; 21 -3.0; 22 -2.9") }
        #expect(AutoEQError.noFilters.localizedDescription
            == "Не нашёл ни одного фильтра в формате AutoEQ ParametricEQ. На autoeq.app выбери «Parametric EQ» (Equalizer APO)")
    }

    /// C5: из 12 включённых остаются 10 с наибольшим |g|, порядок файла сохраняется.
    @Test func keepsTenLargest() throws {
        let gains = [0.5, 3, 1, 3.5, 1.5, 4, 2, 4.5, 2.5, 5, 0.75, 5.5]
        let text = gains.enumerated().map { i, g in
            "Filter \(i + 1): ON PK Fc \(200 * (i + 1)) Hz Gain \(g) dB Q 8.00"
        }.joined(separator: "\n")
        let correction = try AutoEQ.imported(text: text, name: "12")
        #expect(correction.filters.map(\.gainDB) == [3, 1, 3.5, 1.5, 4, 2, 4.5, 2.5, 5, 5.5])
        #expect(correction.clampNotes == ["Оставлено 10 фильтров из 12 — с наибольшим усилением"])
    }

    /// C2 и C4: Fc 25 000 → 20 000, Q 0,05 → 0,2, одиночный +9,5 → +8,0.
    @Test func rangesAndSingleFilter() throws {
        let text = """
        Filter 1: ON PK Fc 25000 Hz Gain 1.0 dB Q 1.00
        Filter 2: ON PK Fc 1000 Hz Gain 1.0 dB Q 0.05
        Filter 3: ON PK Fc 3000 Hz Gain 9.5 dB Q 2.00
        """
        let correction = try AutoEQ.imported(text: text, name: "ranges")
        #expect(correction.filters[0].freqHz == 20_000)
        #expect(correction.filters[1].q == 0.2)
        #expect(correction.filters[2].gainDB == 8)
        #expect(correction.clampNotes == [
            "Фильтр 1: частота 25000 → 20000 Гц",
            "Фильтр 2: Q 0,05 → 0,2",
            "Фильтр 3: +9,5 → +8,0 дБ",
        ])
    }

    /// C6: собственный подъём коррекции больше 10 dB — все усиления × (10 / подъём).
    @Test func correctionBoostIsCapped() throws {
        let text = """
        Filter 1: ON LSC Fc 105 Hz Gain 7.5 dB Q 0.70
        Filter 2: ON PK Fc 60 Hz Gain 7.5 dB Q 0.70
        """
        let correction = try AutoEQ.imported(text: text, name: "boost")
        let before = Preamp.maxBoost([Section(.lowShelf, 105, 7.5, q: 0.7), Section(.peak, 60, 7.5, q: 0.7)])
        #expect(before > 10)
        #expect(correction.filters[0].gainDB < 7.5 * 10 / before + 1e-9)
        #expect(Preamp.maxBoost(correction.filters.map(Section.init)) <= 10 + 1e-6)
        #expect(abs(correction.filters[0].gainDB / correction.filters[1].gainDB - 1) <= 1e-9)   // форма сохранена
        #expect(correction.clampNotes.count == 1)
        #expect(correction.clampNotes[0].hasPrefix("Коррекция ослаблена ×0,"))
    }

    @Test func caseCommaAndUnknownLines() throws {
        let parsed = try AutoEQ.parse("Hello\npreamp: -3,3 db\nfilter 1: on pk fc 1000 hz gain 2,5 db q 1,41")
        #expect(parsed.declaredPreampDB == -3.3)
        #expect(parsed.filters == [NumberedFilter(number: 1, spec: FilterSpec(kind: .peak, freqHz: 1000, gainDB: 2.5, q: 1.41))])
        #expect(parsed.notes == ["Строка 1 не распознана"])
    }

    /// Встроенные: каждый разбирается, ≤ 10 фильтров, подъём ≤ 10; Preamp из файла — как в таблице §4.3.
    @Test func builtins() throws {
        for id in AutoEQ.builtinIDs {
            let correction = try AutoEQ.builtin(id)
            #expect(!correction.filters.isEmpty && correction.filters.count <= 10, "\(id)")
            #expect(correction.declaredPreampDB != nil, "\(id)")
            #expect(Preamp.maxBoost(correction.filters.map(Section.init)) <= 10.01, "\(id)")
            #expect(correction.source == .builtin(id: id))
        }
        #expect(try AutoEQ.builtin("airpods-pro-2").declaredPreampDB == -3.3)
        #expect(try AutoEQ.builtin("airpods-max").declaredPreampDB == -4.7)   // файл AutoEq 7ae0f56; в спеке −4,9 из ресерча
        #expect(try AutoEQ.builtin("airpods-4-anc").declaredPreampDB == -6.2)
        #expect(try AutoEQ.builtin("airpods-4-anc").clampNotes.contains { $0.contains("противонаправленная пара") })
    }

    @Test func fileDecoding() throws {
        #expect(try AutoEQ.decodeFile(Data("Filter 1: ON PK".utf8)) == "Filter 1: ON PK")
        let cp1251 = Data([0x23, 0x20, 0xD4, 0xE8, 0xEB, 0xFC, 0xF2, 0xF0])          // "# Фильтр" в Windows-1251
        #expect(try AutoEQ.decodeFile(cp1251) == "# Фильтр")
        #expect(throws: AutoEQError.notText) { try AutoEQ.decodeFile(Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00])) }
    }

    @Test func modelHints() {
        #expect(AutoEQ.modelHint(portName: "AirPods Pro") == "airpods-pro-2")
        #expect(AutoEQ.modelHint(portName: "AirPods Max Ника") == "airpods-max")
        #expect(AutoEQ.modelHint(portName: "AirPods") == "airpods-4")
        #expect(AutoEQ.modelHint(portName: "Kia Ceed") == nil)
    }
}
