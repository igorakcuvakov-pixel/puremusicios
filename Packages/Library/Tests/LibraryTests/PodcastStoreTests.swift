import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// План 26: вид записи, ручной выбор липкий, продолжение и «прослушано», подкасты вне анализа; «Итоги» и перепаковка
/// видят вид.
@Suite(.serialized)
struct PodcastStoreTests {
    static let t0 = Date(timeIntervalSince1970: 1_796_500_000)

    func commit(_ store: LibraryStore, videoID: String, kind: TrackKind, album: String? = nil) throws -> String {
        let url = try makeTemporaryFile(store, name: videoID)
        var track = NewTrack.kino(videoID: videoID, album: album, cover: nil)
        track.kind = kind
        track.durationMs = kind == .podcast ? 4_350_000 : 225_000
        return try store.commitVersion(.sample(id: videoID, temporaryURL: url), newTrack: track)
    }

    @Test func newTrackKeepsItsAutoKind() throws {
        let store = try makeStore()
        let talk = try commit(store, videoID: "talk", kind: .podcast)
        let song = try commit(store, videoID: "song", kind: .music, album: "Альбом")
        let byID = Dictionary(uniqueKeysWithValues: try store.allTracks().map { ($0.id, $0) })
        #expect(byID[talk]?.kind == .podcast && byID[talk]?.isPodcast == true && byID[talk]?.kindManual == false)
        #expect(byID[song]?.kind == .music && byID[song]?.kindManual == false)
        #expect(try store.trackKind(id: talk) == .podcast)
        #expect(try store.trackKind(id: "нет") == nil)
    }

    @Test func manualChoiceIsStickyAndAutoNeverFlipsIt() throws {
        let store = try makeStore()
        let talk = try commit(store, videoID: "talk", kind: .podcast)
        // Авто меняет авто-вид.
        #expect(try store.applyAutoKind(trackID: talk, .music))
        #expect(try store.trackKind(id: talk) == .music)
        #expect(try store.applyAutoKind(trackID: talk, .music) == false)      // уже такой — без записи
        // «Перевести в подкасты» — ручной; авто его больше не трогает.
        try store.setKind(trackID: talk, .podcast)
        #expect(try store.applyAutoKind(trackID: talk, .music) == false)
        #expect(try store.trackKind(id: talk) == .podcast)
        #expect(try store.allTracks().first { $0.id == talk }?.kindManual == true)
        // «Вернуть в музыку» — тоже ручной и тоже липкий.
        try store.setKind(trackID: talk, .music)
        #expect(try store.applyAutoKind(trackID: talk, .podcast) == false)
        #expect(try store.trackKind(id: talk) == .music)
        #expect(throws: LibraryError.trackNotFound("нет")) { try store.setKind(trackID: "нет", .podcast) }
    }

    @Test func positionAndPlayedRoundTrip() throws {
        let store = try makeStore()
        let talk = try commit(store, videoID: "talk", kind: .podcast)
        _ = try commit(store, videoID: "song", kind: .music)
        #expect(try store.podcastStates() == [talk: PodcastState(trackID: talk, resumeSeconds: nil, resumeAt: nil,
                                                                   played: false)])
        try store.savePodcastPosition(trackID: talk, seconds: 1_500, at: Self.t0)
        #expect(try store.podcastStates()[talk] == PodcastState(trackID: talk, resumeSeconds: 1_500, resumeAt: Self.t0,
                                                                  played: false))
        // Доиграл — «прослушано», дальше с начала.
        let later = Self.t0.addingTimeInterval(60)
        try store.setPlayed(trackID: talk, true, at: later)
        #expect(try store.podcastStates()[talk] == PodcastState(trackID: talk, resumeSeconds: nil, resumeAt: later,
                                                                  played: true))
        // Слушает снова — снова не «прослушано».
        try store.savePodcastPosition(trackID: talk, seconds: 30, at: later.addingTimeInterval(30))
        #expect(try store.podcastStates()[talk]?.played == false)
        try store.setPlayed(trackID: talk, false, at: later.addingTimeInterval(40))
        #expect(try store.podcastStates()[talk]?.resumeSeconds == nil)
        // Перевели в музыку — из состояний подкастов уходит.
        try store.setKind(trackID: talk, .music)
        #expect(try store.podcastStates().isEmpty)
    }

    @Test func podcastsSkipAnalysisBackfill() throws {
        let store = try makeStore()
        let talk = try commit(store, videoID: "talk", kind: .podcast)
        let song = try commit(store, videoID: "song", kind: .music)
        #expect(try store.filesNeedingAnalysis(limit: 10).map(\.trackID) == [song])
        #expect(try store.analysisBacklogCount() == 1)
        try store.setKind(trackID: talk, .music)
        #expect(try store.analysisBacklogCount() == 2)
    }

    @Test func statsAndRepackSeeTheKind() throws {
        let store = try makeStore()
        let talk = try commit(store, videoID: "talk", kind: .podcast)
        let song = try commit(store, videoID: "song", kind: .music)
        for (id, track) in [("p1", talk), ("p2", song)] {
            try store.beginPlay(PlayStart(id: id, trackID: track, streamID: nil, title: "x", artist: nil, album: nil,
                                          artworkURL: nil, durationSeconds: 100, startedAt: Self.t0, source: .library))
        }
        let plays = Dictionary(uniqueKeysWithValues: try store.statsJournal().plays.map { ($0.id, $0.isPodcast) })
        #expect(plays == ["p1": true, "p2": false])
        let candidates = Dictionary(uniqueKeysWithValues: try store.repackCandidates().map { ($0.trackID, $0.isPodcast) })
        #expect(candidates == [talk: true, song: false])
    }
}
