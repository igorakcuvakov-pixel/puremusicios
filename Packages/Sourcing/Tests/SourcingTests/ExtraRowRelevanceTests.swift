import Foundation
import Testing
import Core
@testable import Sourcing

/// Строки «только у другого источника» в едином списке (замер 2026-12-06): по запросу «radiohead true love waits»
/// Archive находит элемент `true-love-waits-mp-3-160-k`, подписанный «Radiohead & Arctic Monkeys», а внутри — песни
/// Arctic Monkeys. Все слова запроса есть в названии и авторе элемента, поэтому Archive отдаёт его первые треки.
/// Такая строка показывается, только если каждое значимое слово запроса есть в её собственных названии, артисте
/// и альбоме; название и описание элемента не в счёт.
struct ExtraRowRelevanceTests {
    static let query = "radiohead true love waits"
    static let known = ["A_Moon_Shaped_Pool", "pckt-single-radiohead-paranoid-android", "in-rainbows-disk-2",
                        "nineinchnails_ghosts_I_IV", "true-love-waits-mp-3-160-k"]

    /// Как в `ArchiveSourceTests`, но metadata элемента-путаницы — настоящая (урезанная копия).
    static func http() -> FakeHTTP {
        FakeHTTP { url in
            if url.path() == "/advancedsearch.php" {
                let name = switch FakeHTTP.query(url, "q") ?? "" {
                case ArchiveQuery.clause(["radiohead"]): "ia-search-radiohead.json"
                case ArchiveQuery.clause(["radiohead", "true", "love", "waits"]): "ia-search-radiohead-true-love-waits.json"
                default: "ia-search-no-results.json"
                }
                return ((try? SourceFixture.data(name)) ?? Data(), 200)
            }
            guard url.path().hasPrefix("/metadata/") else { return nil }
            let id = url.lastPathComponent
            let name = known.contains(id) ? "ia-metadata-\(id).json" : "ia-metadata-missing.json"
            return ((try? SourceFixture.data(name)) ?? Data(), 200)
        }
    }

    func search(youtube: [SourceOffer]) -> MultiSourceSearch {
        MultiSourceSearch(sources: [FakeOfferSource(provider: .youtube, offers: youtube),
                                    ArchiveSource(transport: Self.http().transport)],
                          preferences: SourcePreferencesBox(), book: OfferBook(), status: SourceStatusBoard())
    }

    @Test func mislabelledArchiveItemGivesNoJunkRows() async throws {
        // Сам Archive эти строки отдаёт: беда не в источнике, а в том, что они попадали в единый список.
        let archive = try await ArchiveSource(transport: Self.http().transport).searchOffers(Self.query)
        #expect(archive.filter { $0.candidate.artist == "Arctic Monkeys" }.map(\.candidate.title)
                == ["Arabella", "R U Mine?", "Snap Out Of It"])

        // У YouTube этой песни нет: строки Archive — только свои.
        let other = Candidate.make(.youtube, "v1", "Creep", "Radiohead", seconds: 238)
        let rows = try await search(youtube: [.youtube(other)]).searchTracks(Self.query)
        #expect(!rows.contains { $0.display.artist == "Arctic Monkeys" })
        let genuine = try #require(rows.first { $0.display.provider == .archive })
        #expect(genuine.display.title == "True Love Waits")
        #expect(genuine.display.artist == "Radiohead")
        #expect(genuine.display.providerID == "A_Moon_Shaped_Pool/A Moon Shaped Pool/11 True Love Waits.flac")
        #expect(rows.map(\.display.provider) == [.archive, .youtube])
    }

    @Test func offersAttachedToYouTubeRowsAreUnaffected() {
        // «2016» нет ни у строки Archive, ни у концертной записи: первая приклеивается к строке YouTube как раньше,
        // вторая (только у Archive) не показывается.
        let rows = SourceMerge.merge(query: "radiohead true love waits 2016",
                                     lists: [[.youtube(Tracks.yt)], [.flac(Tracks.ia), .flac(Tracks.iaLive)]])
        #expect(rows.map(\.display) == [Tracks.yt])
        #expect(rows[0].offers.map(\.provider) == [.archive, .youtube])
    }

    @Test func fillerWordsAreNotRequired() {
        // «live» и «the» не называют трек: концертная строка Archive остаётся.
        let rows = SourceMerge.merge(query: "the radiohead true love waits live",
                                     lists: [[.youtube(Tracks.yt)], [.flac(Tracks.iaLive)]])
        #expect(rows.map(\.display) == [Tracks.yt, Tracks.iaLive])
        #expect(TrackMatcher.significantWords("The Radiohead — True Love Waits (Live, ё)") == ["radiohead", "true", "love",
                                                                                             "waits", "е"])
    }

    @Test func droppedRowsDoNotTakeExtraSlots() {
        let junk = (1...8).map { SourceOffer.flac(.make(.archive, "junk/\($0).mp3", "Song \($0)", "Other Band", seconds: 100)) }
        let rows = SourceMerge.merge(query: "radiohead true love waits", lists: [[], junk + [.flac(Tracks.ia)]])
        #expect(rows.map(\.display) == [Tracks.ia])
    }
}
