import Testing
import Core
@testable import Recognizer

struct MatcherTests {
    static func kino(seconds: Int?) -> MetaCandidate {
        MetaCandidate(source: .itunes, title: "Звезда по имени Солнце", artist: "Кино",
                      album: "Звезда по имени Солнце", year: 1989, durationSeconds: seconds, coverURL: nil)
    }

    @Test func exampleAIsConfident() {
        let v = Matcher.score(title: "Звезда по имени Солнце", artist: "КИНО", seconds: 225, against: Self.kino(seconds: 225))
        #expect(v.titleSim == 1 && v.artistSim == 1 && v.durationDelta == 0 && v.isConfident)
    }

    @Test func threeSecondsIsAutoFourIsReview() {
        #expect(Matcher.score(title: "Звезда по имени Солнце", artist: "Кино", seconds: 228,
                              against: Self.kino(seconds: 225)).isConfident)
        let four = Matcher.score(title: "Звезда по имени Солнце", artist: "Кино", seconds: 221, against: Self.kino(seconds: 225))
        #expect(four.durationDelta == 4 && !four.isConfident)
    }

    @Test func caseYoAndPunctuationAreNormalized() {
        #expect(Matcher.similarity("Кино", "КИНО") == 1)
        #expect(Matcher.similarity("Ёлка", "елка") == 1)
        #expect(Matcher.normalize("  Weird   Fishes/Arpeggi!! ") == "weird fishes arpeggi")
        #expect(Matcher.similarity("Weird Fishes/Arpeggi", "Weird Fishes: Arpeggi") == 1)
    }

    @Test func cyrillicAndLatinSpellingsOfOneNameMatch() {
        // iTunes (US) пишет «Kino», Deezer и MusicBrainz — «Кино»: это один артист
        #expect(Matcher.similarity("Кино", "Kino") == 1)
        #expect(Matcher.similarity("Молчат Дома", "Molchat Doma") == 1)
        #expect(Matcher.similarity("Кино", "Radiohead") < 0.5)
        let v = Matcher.score(title: "Звезда по имени Солнце", artist: "КИНО", seconds: 225,
                              against: MetaCandidate(source: .itunes, title: "Звезда по имени Солнце", artist: "Kino",
                                                     album: nil, year: nil, durationSeconds: 226, coverURL: nil))
        #expect(v.isConfident)
    }

    @Test func emptyAgainstEmptyIsZero() {
        #expect(Matcher.similarity("", "") == 0)
        #expect(Matcher.similarity("!!!", "") == 0)
    }

    @Test func levenshteinDistances() {
        #expect(Matcher.levenshtein(Array("kitten"), Array("sitting")) == 3)
        #expect(Matcher.levenshtein(Array(""), Array("abc")) == 3)
        #expect(Matcher.levenshtein(Array("abc"), Array("")) == 3)
        // 1 − 1/10 = 0,9 — ровно на пороге, считается уверенным
        #expect(Matcher.similarity("abcdefghij", "abcdefghiX") >= 0.9)
    }

    @Test func titleThresholdBoundary() {
        // 10 символов, одна замена → 0,90: проходит; две → 0,80: нет
        let c = MetaCandidate(source: .deezer, title: "abcdefghij", artist: "Кино", album: nil, year: nil,
                              durationSeconds: 200, coverURL: nil)
        #expect(Matcher.score(title: "abcdefghiX", artist: "Кино", seconds: 200, against: c).isConfident)
        #expect(!Matcher.score(title: "abcdefghXX", artist: "Кино", seconds: 200, against: c).isConfident)
    }

    @Test func missingArtistOrDurationIsNeverConfident() {
        let noArtist = Matcher.score(title: "Звезда по имени Солнце", artist: nil, seconds: 225, against: Self.kino(seconds: 225))
        #expect(noArtist.artistSim == 0 && !noArtist.isConfident)
        let noDuration = Matcher.score(title: "Звезда по имени Солнце", artist: "Кино", seconds: 225, against: Self.kino(seconds: nil))
        #expect(noDuration.durationDelta == nil && !noDuration.isConfident)
        let noSource = Matcher.score(title: "Звезда по имени Солнце", artist: "Кино", seconds: nil, against: Self.kino(seconds: 225))
        #expect(!noSource.isConfident)
    }

    @Test func bestPrefersHigherSimilarityThenSmallerDelta() throws {
        let far = Self.kino(seconds: 260)
        var near = Self.kino(seconds: 226)
        near.source = .deezer
        let other = MetaCandidate(source: .musicbrainz, title: "Группа крови", artist: "Кино", album: nil, year: nil,
                                  durationSeconds: 225, coverURL: nil)
        let best = try #require(Matcher.best(of: [other, far, near], title: "Звезда по имени Солнце", artist: "Кино", seconds: 225))
        #expect(best.candidate.source == .deezer && best.verdict.durationDelta == 1 && best.verdict.isConfident)
        #expect(Matcher.best(of: [], title: "x", artist: nil, seconds: nil) == nil)
    }

    @Test func confidentBeatsATextTwinWithTheWrongDuration() throws {
        // концертная запись с тем же названием (Δ 40 с) не должна отнять авто-✓ у студийной с чуть другим названием
        let live = Self.kino(seconds: 265)
        let studio = MetaCandidate(source: .deezer, title: "Звезда по имени Солнце (Remastered)", artist: "Кино",
                                   album: nil, year: nil, durationSeconds: 226, coverURL: nil)
        // одна буква из 22 (0,95): уверенно, но по тексту чуть хуже концертной
        let short = MetaCandidate(source: .deezer, title: "Звезда по имени Солнца", artist: "Кино",
                                  album: nil, year: nil, durationSeconds: 226, coverURL: nil)
        let best = try #require(Matcher.best(of: [live, short, studio], title: "Звезда по имени Солнце", artist: "Кино", seconds: 225))
        #expect(best.verdict.isConfident && best.candidate == short)
        #expect(Matcher.ranked([live, studio, short], title: "Звезда по имени Солнце", artist: "Кино", seconds: 225).first == short)
    }

    @Test func sameScriptArtistWinsATie() throws {
        // «Kino» (iTunes) и «Кино» (Deezer) одинаково уверенны и с одной длительностью: берём написание как у видео
        let latin = MetaCandidate(source: .itunes, title: "Звезда по имени Солнце", artist: "Kino", album: nil, year: nil,
                                  durationSeconds: 225, coverURL: nil)
        let cyrillic = MetaCandidate(source: .deezer, title: "Звезда по имени Солнце", artist: "Кино", album: nil, year: nil,
                                     durationSeconds: 226, coverURL: nil)
        let best = try #require(Matcher.best(of: [latin, cyrillic], title: "Звезда по имени Солнце", artist: "КИНО", seconds: 225))
        #expect(best.candidate == cyrillic)
    }
}
