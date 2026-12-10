import Foundation
import Testing
import Core

/// LRC → строки со временем; что показать; какая строка звучит; слова для поиска по строчке (план 13).
/// Все строки придуманы.
struct LyricsTests {
    @Test func parsesStampsSortsAndSkipsTags() {
        let text = """
            [ar:Проба]
            [offset:+500]
            [00:12.50]Вторая строка
            [00:01]Первая строка
            [00:05.123]   Между   ними
            [01:02.3]
            [00:20.00][00:40.00]Припев
            строка без времени
            [00:30.00]Слово <00:30.50>за <00:31.00>словом
            """
        #expect(LRC.parse(text) == [
            LyricLine(time: 1, text: "Первая строка"),
            LyricLine(time: 5.123, text: "Между ними"),
            LyricLine(time: 12.5, text: "Вторая строка"),
            LyricLine(time: 20, text: "Припев"),
            LyricLine(time: 30, text: "Слово за словом"),
            LyricLine(time: 40, text: "Припев"),
            LyricLine(time: 62.3, text: ""),
        ])
    }

    @Test func colonHundredthsLongMinutesAndCRLF() {
        #expect(LRC.parse("[00:07:25]Двоеточие\r\n[100:00.00]Сто минут\r\n") == [
            LyricLine(time: 7.25, text: "Двоеточие"), LyricLine(time: 6_000, text: "Сто минут"),
        ])
        #expect(LRC.parse("").isEmpty)
        #expect(LRC.parse("просто текст\nбез времени").isEmpty)
    }

    @Test func currentLineIsTheLastStartedOne() {
        let lines = [LyricLine(time: 1, text: "а"), LyricLine(time: 5, text: "б"), LyricLine(time: 5, text: "в"),
                     LyricLine(time: 9, text: "г")]
        #expect(lines.lineIndex(at: 0.5) == nil)          // до первой строки — ничего
        #expect(lines.lineIndex(at: 1) == 0)
        #expect(lines.lineIndex(at: 4.99) == 0)
        #expect(lines.lineIndex(at: 5) == 2)               // одинаковое время — последняя из них
        #expect(lines.lineIndex(at: 100) == 3)
        #expect([LyricLine]().lineIndex(at: 3) == nil)
    }

    @Test func contentPrefersSyncedThenPlainThenInstrumental() {
        let synced = LyricsRecord(lrclibID: 1, synced: "[00:01.00]Один\n[00:02.00]\n[00:03.00]Два", plain: "Один\nДва",
                                  instrumental: false)
        #expect(synced.content == .synced([LyricLine(time: 1, text: "Один"), LyricLine(time: 2, text: ""),
                                           LyricLine(time: 3, text: "Два")]))
        #expect(synced.textLines == ["Один", "Два"])
        #expect(synced.searchText == "Один\nДва")
        // Метки без слов — синхронного текста нет; простой: пробелы схлопнуты, пустые по краям убраны, подряд — одна.
        let stampsOnly = LyricsRecord(lrclibID: 2, synced: "[00:01.00]\n[00:02.00]", plain: "\n\nОдин\n\n\nДва  два\n\n",
                                      instrumental: false)
        #expect(stampsOnly.content == .plain(["Один", "", "Два два"]))
        #expect(stampsOnly.searchText == "Один\nДва два")
        #expect(LyricsRecord(lrclibID: 3, synced: nil, plain: nil, instrumental: true).content == .instrumental)
        #expect(LyricsRecord(lrclibID: 3, synced: nil, plain: "   ", instrumental: true).content == .instrumental)
        #expect(LyricsRecord.notFound.content == .notFound)
        #expect(LyricsRecord.notFound.searchText.isEmpty)
    }

    @Test func wordsIgnoreCaseYoAndPunctuation() {
        #expect(LyricsText.words("Don't  stop, ВЕРЬ — Ёлка!") == ["don", "t", "stop", "верь", "елка"])
        #expect(LyricsText.words(" ,, — ").isEmpty)
    }

    @Test func lineIsWhereThePhraseStarts() {
        let lines = ["Я иду по пустой дороге", "Ёлки горят, огни зовут"]
        #expect(LyricsText.line(in: lines, matching: "по пустой дор") == "Я иду по пустой дороге")
        #expect(LyricsText.line(in: lines, matching: "ОГНИ зов") == "Ёлки горят, огни зовут")
        #expect(LyricsText.line(in: lines, matching: "дороге елки") == "Я иду по пустой дороге")   // через границу строк
        #expect(LyricsText.line(in: lines, matching: "зовут огни") == nil)                        // не подряд
        #expect(LyricsText.line(in: lines, matching: "") == nil)
    }
}
