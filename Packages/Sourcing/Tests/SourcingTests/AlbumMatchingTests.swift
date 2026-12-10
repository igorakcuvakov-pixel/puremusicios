import Foundation
import Testing
@testable import Sourcing

struct AlbumMatchingTests {
    @Test func normalizedTitles() {
        #expect(AlbumMatching.normalized("OK Computer") == "ok computer")
        #expect(AlbumMatching.normalized("  Let   Down ") == "let down")
        #expect(AlbumMatching.normalized("Ёлка") == "елка")
        #expect(AlbumMatching.normalized("Let Down (Remastered 2009)") == "let down")
        #expect(AlbumMatching.normalized("Let Down [2017 Remaster]") == "let down")
        #expect(AlbumMatching.normalized("Karma Police - 2017 Remaster") == "karma police")
        #expect(AlbumMatching.normalized("Karma Police - Remastered") == "karma police")
        // Остальные скобки — часть названия: «(For A Film)» и «(Piano Version)» не отбрасываются.
        #expect(AlbumMatching.normalized("Exit Music (For A Film)") == "exit music (for a film)")
        #expect(AlbumMatching.normalized("Let Down (Piano Version)") != AlbumMatching.normalized("Let Down"))
    }

    /// Быстрый путь (без регулярок, пока нет «remaster») даёт ровно то же, что прежние литеральные Swift Regex.
    @Test func normalizedMatchesRegexReference() {
        func reference(_ title: String) -> String {
            var text = title.lowercased().replacingOccurrences(of: "ё", with: "е")
            text = text.replacing(#/\s*[\(\[][^\)\]]*(remaster|ремастер)[^\)\]]*[\)\]]/#, with: "")
            text = text.replacing(#/\s+[-–—]\s+[^-–—]*(remaster|ремастер).*$/#, with: "")
            return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let titles = [
            "OK Computer", "Ёлка", "Звезда по имени Солнце", "Paranoid Android (Remastered 2009)",
            "Hey Jude - 2015 Remaster", "Песня (Ремастер 2020)", "A - b - 2009 remaster [x]", "x [Remaster] y (remaster)",
            "Exit Music (For A Film)", "Song – Remastered Version", "Song — ремастеринг 2001", "Live (Remaster",
            "Remaster", "  Пробелы   и\tтабы ", "(Remastered) Intro", "Track - Live - 2011 Remaster", "",
        ]
        for title in titles {
            #expect(AlbumMatching.normalized(title) == reference(title), "\(title)")
        }
    }

    @Test func artistsMatch() {
        #expect(AlbumMatching.artistsMatch("Radiohead", "radiohead"))
        #expect(AlbumMatching.artistsMatch("Radiohead", "Radiohead & Thom Yorke"))
        #expect(AlbumMatching.artistsMatch("fedo DJ", "eibell, Odd Era. и fedo DJ"))
        #expect(!AlbumMatching.artistsMatch("Radiohead", "Vitamin String Quartet"))
        #expect(!AlbumMatching.artistsMatch("Radiohead", nil))
    }

    static func ref(_ id: String, _ title: String, _ artist: String?, _ kind: AlbumKind) -> AlbumRef {
        AlbumRef(browseID: id, title: title, artist: artist, year: nil, kind: kind, thumbnailURL: nil)
    }

    @Test func albumBeatsSingleOnATie() {
        let refs = [Self.ref("MPREb_single", "Creep", "Radiohead", .single),
                    Self.ref("MPREb_ep", "Creep", "Radiohead", .ep),
                    Self.ref("MPREb_album", "Creep", "Radiohead", .album)]
        #expect(AlbumMatching.pickAlbum(refs, artist: "Radiohead", title: "creep")?.browseID == "MPREb_album")
        #expect(AlbumMatching.pickAlbum(Array(refs.prefix(2)), artist: "Radiohead", title: "Creep")?.browseID == "MPREb_single")
        #expect(AlbumMatching.pickAlbum(refs, artist: "Radiohead", title: "Pablo Honey") == nil)
    }

    /// Поправка 1: без артиста альбом не ищем — одно название слишком часто совпадает с чужим релизом.
    @Test func noArtistNoAlbum() {
        let refs = [Self.ref("MPREb_album", "Creep", "Radiohead", .album)]
        #expect(AlbumMatching.pickAlbum(refs, artist: nil, title: "Creep") == nil)
        #expect(AlbumMatching.pickAlbum(refs, artist: "", title: "Creep") == nil)
    }

    static let album = AlbumDetails(
        ref: AlbumRef(browseID: "MPREb_yXhSI4FCUo6", title: "OK Computer", artist: "Radiohead", year: 1997, kind: .album,
                      thumbnailURL: nil),
        artist: "Radiohead", year: 1997, trackCount: 12, totalSeconds: nil, coverURL: nil, tracks: [])

    static func song(_ id: String, _ title: String, _ artist: String, album: String?, albumID: String?,
                     _ seconds: Int?) -> Candidate {
        Candidate(provider: .youtube, providerID: id, title: title, artist: artist, album: album,
                  durationSeconds: seconds, thumbnailURL: nil, albumBrowseID: albumID)
    }

    @Test func sameAlbumWinsOverServerOrder() {
        let track = AlbumTrack(number: 7, title: "Fitter Happier", durationSeconds: 118, candidate: nil, matchedBySearch: false)
        let songs = [
            Self.song("hOYzfLS0dg0", "Fitter Happier", "Radiohead", album: "OK Computer OKNOTOK 1997 2017",
                      albumID: "MPREb_b9Yfli6Cg79", 118),
            Self.song("O4SzvsMFaek", "Fitter Happier", "Radiohead", album: "OK Computer", albumID: "MPREb_yXhSI4FCUo6", 118),
        ]
        #expect(AlbumMatching.bestMatch(for: track, in: Self.album, among: songs)?.providerID == "O4SzvsMFaek")
    }

    /// Свой videoId серого трека (он не играет) правило 2 не возвращает обратно.
    @Test func ownVideoOfAGreyTrackIsExcluded() {
        let track = AlbumTrack(number: 7, title: "Fitter Happier", durationSeconds: 118, candidate: nil, matchedBySearch: false)
        let songs = [
            Self.song("O4SzvsMFaek", "Fitter Happier", "Radiohead", album: "OK Computer", albumID: "MPREb_yXhSI4FCUo6", 118),
            Self.song("hOYzfLS0dg0", "Fitter Happier", "Radiohead", album: "OK Computer OKNOTOK 1997 2017",
                      albumID: "MPREb_b9Yfli6Cg79", 118),
        ]
        #expect(AlbumMatching.bestMatch(for: track, in: Self.album, among: songs, excluding: "O4SzvsMFaek")?.providerID
                == "hOYzfLS0dg0")
        #expect(AlbumMatching.bestMatch(for: track, in: Self.album, among: Array(songs.prefix(1)), excluding: "O4SzvsMFaek")
                == nil)
    }

    /// Сборник: обязателен артист ТРЕКА, а не «Various Artists».
    @Test func compilationTrackMatchesByItsOwnArtist() {
        var compilation = Self.album
        compilation.artist = "Various Artists"
        let track = AlbumTrack(number: 7, title: "Fitter Happier", artist: "Radiohead", durationSeconds: 118, candidate: nil,
                               matchedBySearch: false)
        let songs = [Self.song("hOYzfLS0dg0", "Fitter Happier", "Radiohead", album: nil, albumID: nil, 118)]
        #expect(AlbumMatching.bestMatch(for: track, in: compilation, among: songs)?.providerID == "hOYzfLS0dg0")
        var noArtist = track
        noArtist.artist = nil
        #expect(AlbumMatching.bestMatch(for: noArtist, in: compilation, among: songs) == nil)
    }

    @Test func closeDurationWinsAndMandatoryRulesFilter() {
        let track = AlbumTrack(number: 5, title: "Let Down", durationSeconds: 300, candidate: nil, matchedBySearch: false)
        let songs = [
            Self.song("mpkPE9HWX_Y", "Let Down (Piano Version)", "Radiohead", album: nil, albumID: nil, 300),   // не то название
            Self.song("EhMGvcM1pyg", "Let Down", "eibell, Odd Era. и fedo DJ", album: nil, albumID: nil, 300),   // не тот артист
            Self.song("live0000001", "Let Down", "Radiohead", album: "Live", albumID: "MPREb_live", 330),         // 30 с разницы
            Self.song("EgkI1zI61bQ", "Let Down", "Radiohead", album: "Paranoid Android", albumID: "MPREb_qcBQFrhPGhz", 303),
        ]
        #expect(AlbumMatching.bestMatch(for: track, in: Self.album, among: songs)?.providerID == "EgkI1zI61bQ")
        #expect(AlbumMatching.bestMatch(for: track, in: Self.album, among: Array(songs.prefix(2))) == nil)
        #expect(AlbumMatching.bestMatch(for: track, in: Self.album, among: Array(songs.prefix(3)))?.providerID == "live0000001")
    }
}
