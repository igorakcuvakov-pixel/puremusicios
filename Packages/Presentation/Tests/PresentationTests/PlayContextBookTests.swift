import Foundation
import Testing
import Library
@testable import Presentation

/// План 21: откуда начато — первое появление места решает, правила экрана, радио и миксапа, выход по порту.
@MainActor
struct PlayContextBookTests {
    @Test func firstSightingDecidesAndRepeatDoesNotOverwrite() {
        let book = PlayContextBook()
        book.note(["s1", "s2"], context: .album)
        book.note(["s1", "s2", "s3"], context: .search)                 // ушёл в поиск, альбом доигрывает
        #expect(book.context(for: "s1") == .album)
        #expect(book.context(for: "s3") == .search)
        book.note(["s4"], context: nil)                                   // «не понять» — тоже запомнено
        #expect(book.knows("s4") && book.context(for: "s4") == nil)
        book.note(["s4"], context: .library)
        #expect(book.context(for: "s4") == nil)
        #expect(!book.knows("s5") && book.context(for: "s5") == nil)
    }

    @Test func listenStreamIsRewrittenOnNewListen() {
        let book = PlayContextBook()
        book.note(["youtube:a"], context: .search, overwrite: true)
        book.note(["youtube:a"], context: .album, overwrite: true)
        #expect(book.context(for: "youtube:a") == .album)
    }

    @Test func oldKeysAreForgotten() {
        let book = PlayContextBook(limit: 3)
        book.note(["a", "b", "c"], context: .library)
        book.note(["d"], context: .search)
        #expect(!book.knows("a") && book.context(for: "a") == nil)
        #expect(book.knows("b") && book.knows("d"))
        book.note(["b"], context: .radio, overwrite: true)               // переписанный — снова свежий
        book.note(["e"], context: .search)
        #expect(book.knows("b") && !book.knows("c"))
    }

    @Test func screenRules() {
        typealias R = PlayContextRules
        #expect(R.screenContext(tab: .search, page: nil, nowPlaying: false, shuffled: false) == .search)
        #expect(R.screenContext(tab: .search, page: .album, nowPlaying: false, shuffled: false) == .album)
        #expect(R.screenContext(tab: .mine, page: .playlist, nowPlaying: false, shuffled: true) == .playlist)
        #expect(R.screenContext(tab: .mine, page: nil, nowPlaying: false, shuffled: true) == .shuffle)
        #expect(R.screenContext(tab: .mine, page: .liked, nowPlaying: true, shuffled: false) == .nowPlaying)
        #expect(R.screenContext(tab: .home, page: nil, nowPlaying: false, shuffled: false) == .recent)
        #expect(R.screenContext(tab: .home, page: nil, nowPlaying: false, shuffled: true) == .shuffle)
        #expect(R.screenContext(tab: .mine, page: nil, nowPlaying: false, shuffled: false) == .library)
        #expect(R.screenContext(tab: .other, page: nil, nowPlaying: false, shuffled: false) == nil)
    }

    @Test func shuffledLibraryIsAPermutationOfTheWholeLibrary() {
        typealias R = PlayContextRules
        #expect(R.isShuffledLibrary(queue: ["b", "a", "c"], library: ["a", "b", "c"]))
        #expect(!R.isShuffledLibrary(queue: ["a", "b", "c"], library: ["a", "b", "c"]))   // по порядку
        #expect(!R.isShuffledLibrary(queue: ["b", "a"], library: ["a", "b", "c"]))        // не вся
        #expect(!R.isShuffledLibrary(queue: ["a"], library: ["a"]))
    }

    @Test func radioWaveAndMashupOverrideTheScreen() {
        typealias R = PlayContextRules
        #expect(R.playContext(noted: .album, radio: true, wave: false, mashup: false) == .radio)
        #expect(R.playContext(noted: .recent, radio: true, wave: true, mashup: false) == .wave)
        #expect(R.playContext(noted: .library, radio: false, wave: true, mashup: true) == .mashup)
        #expect(R.playContext(noted: .search, radio: false, wave: false, mashup: false) == .search)
        #expect(R.playContext(noted: nil, radio: false, wave: false, mashup: false) == nil)
    }

    /// «Плейлист дня»: пометка книги доходит до журнала как есть; радио и миксап по-прежнему важнее.
    @Test func dailyContextSurvivesTheRules() {
        typealias R = PlayContextRules
        #expect(R.playContext(noted: .daily, radio: false, wave: false, mashup: false) == .daily)
        #expect(R.playContext(noted: .daily, radio: true, wave: false, mashup: false) == .radio)
        #expect(R.playContext(noted: .daily, radio: false, wave: false, mashup: true) == .mashup)
        #expect(PlayContext(rawValue: "daily") == .daily)
        let book = PlayContextBook()
        book.note(["slot-1"], context: .daily, overwrite: true)
        #expect(book.context(for: "slot-1") == .daily)
    }

    @Test func routeByPortAndCarBinding() {
        typealias R = PlayContextRules
        #expect(R.route(portType: "BluetoothA2DPOutput", isCar: false) == .bluetooth)
        #expect(R.route(portType: "BluetoothA2DPOutput", isCar: true) == .car)            // привязан как машина
        #expect(R.route(portType: "CarAudio", isCar: false) == .car)
        #expect(R.route(portType: "Headphones", isCar: false) == .headphones)
        #expect(R.route(portType: "USBAudio", isCar: false) == .headphones)
        #expect(R.route(portType: "AirPlay", isCar: false) == .airplay)
        #expect(R.route(portType: "Speaker", isCar: false) == .speaker)
        #expect(R.route(portType: "HDMIOutput", isCar: false) == .other)
    }
}
