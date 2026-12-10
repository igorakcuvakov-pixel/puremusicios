import Foundation
import Testing
import Core
@testable import Library

/// План 26: подкасты — свой раздел, в музыкальные списки «Моё» не протекают: «Треки» (`kind: .music`), «Альбомы»
/// (оба запроса — по дате и отсортированный), покрытие анализом «Треков»; `kind: .podcast` — только подкасты.
@Suite(.serialized, .cleansTemp)
struct PodcastListsTests {
    /// Песня и интервью в одном «альбоме» (распознанное видео), отдельный альбом из одного подкаста, песня без альбома.
    func fixture() throws -> SortFixture {
        let f = try SortFixture()
        try f.track("song", "Песня", artist: "Кино", album: "Группа крови", created: "2026-12-01T10:00:00Z")
        try f.track("talk", "Интервью", artist: "Кино", album: "Группа крови", durationMs: 4_350_000,
                    created: "2026-12-02T10:00:00Z")
        try f.track("lecture", "Лекция", artist: "Канал", album: "Лекции", durationMs: 3_600_000,
                    created: "2026-12-03T10:00:00Z")
        try f.track("single", "Сингл", artist: "Кино", created: "2026-12-04T10:00:00Z")
        try f.store.setKind(trackID: "talk", .podcast)
        try f.store.setKind(trackID: "lecture", .podcast)
        return f
    }

    @Test func tracksScreenShowsOnlyMusic() throws {
        let store = try fixture().store
        let music = try store.sortedTracks(TrackQuery(kind: .music)).map(\.track.id)
        #expect(music == ["single", "song"])
        let podcasts = try store.sortedTracks(TrackQuery(kind: .podcast)).map(\.track.id)
        #expect(podcasts == ["lecture", "talk"])
        #expect(try store.sortedTracks(TrackQuery()).count == 4)            // nil — все виды
        // Поиск в «Треках» подкаст тоже не находит.
        #expect(try store.sortedTracks(TrackQuery(search: "интервью", kind: .music)).isEmpty)
    }

    @Test func albumsCountOnlyMusicAndHidePodcastOnlyAlbums() throws {
        let store = try fixture().store
        for albums in [try store.albums(), try store.sortedAlbums(SortChoice(.dateAdded))] {
            #expect(albums.map(\.title) == ["Группа крови"])
            #expect(albums.first?.trackCount == 1)
            #expect(albums.first?.totalDurationMs == 200_000)
        }
        // Вернули в музыку — альбом снова в списке.
        try store.setKind(trackID: "lecture", .music)
        #expect(Set(try store.albums().map(\.title)) == ["Группа крови", "Лекции"])
    }

    @Test func analysisCoverageCountsOnlyMusic() throws {
        let store = try fixture().store
        #expect(try store.analysisCoverage().total == 2)
    }
}
