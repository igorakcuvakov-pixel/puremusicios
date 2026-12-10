import Testing
@testable import Recognizer

struct TitleCleanerTests {
    @Test("пять заголовков из спеки", arguments: [
        ("КИНО – Звезда по имени Солнце (Official Video) [HD 1080p]", nil as String?, "КИНО", "Звезда по имени Солнце"),
        ("Radiohead - Weird Fishes/Arpeggi (Official Audio)", nil, "Radiohead", "Weird Fishes/Arpeggi"),
        ("Molchat Doma — Судно (Борис Рыжий) | Official Lyric Video", nil, "Molchat Doma", "Судно (Борис Рыжий)"),
        ("Kerala", "Bonobo - Topic", "Bonobo", "Kerala"),
        ("Boards of Canada | Roygbiv", nil, "Boards of Canada", "Roygbiv"),
    ])
    func cleans(raw: String, channel: String?, artist: String, title: String) {
        let r = TitleCleaner.clean(raw, channel: channel)
        #expect(r.artist == artist && r.title == title)
    }

    @Test func noSeparatorGivesNoArtistAndCleanTitle() {
        let r = TitleCleaner.clean("Звезда по имени Солнце (Official Video) [4K]")
        #expect(r == TitleCleaner.Result(artist: nil, title: "Звезда по имени Солнце"))
    }

    @Test func plainChannelIsNotTakenForArtist() {
        // канал может быть лейблом: без « - Topic» артистом его не делаем
        let r = TitleCleaner.clean("Звезда по имени Солнце [HD]", channel: "KINO official")
        #expect(r == TitleCleaner.Result(artist: nil, title: "Звезда по имени Солнце"))
    }

    @Test func splitsByFirstSeparatorAndDropsNoiseTail() {
        let r = TitleCleaner.clean("Ленинград - В Питере - пить - Official Video")
        #expect(r == TitleCleaner.Result(artist: "Ленинград", title: "В Питере - пить"))
    }

    @Test func meaningfulBracketsStay() {
        let r = TitleCleaner.clean("Radiohead - Creep (Acoustic) [Official Video]")
        #expect(r == TitleCleaner.Result(artist: "Radiohead", title: "Creep (Acoustic)"))
    }

    @Test func topicChannelWinsOverSeparatorInsideTitle() {
        // авто-видео канала «X - Topic» — это ровно название трека, дефис в нём — часть названия
        let r = TitleCleaner.clean("Weird Fishes - Arpeggi", channel: "Radiohead - Topic")
        #expect(r == TitleCleaner.Result(artist: "Radiohead", title: "Weird Fishes - Arpeggi"))
    }

    @Test func resolutionTokensAreNoise() {
        #expect(TitleCleaner.isAllNoise("2160p 8K"))
        #expect(TitleCleaner.isAllNoise("Официальное видео"))
        #expect(!TitleCleaner.isAllNoise("Борис Рыжий"))
        #expect(!TitleCleaner.isAllNoise(""))
    }

    @Test func emptyOrNoiseOnlyTitleIsKeptRatherThanEmptied() {
        // заголовок из одних слов-шума целиком не стираем: пустое название хуже шумного
        let r = TitleCleaner.clean("[Official Video]")
        #expect(r.title == "[Official Video]")
    }
}
