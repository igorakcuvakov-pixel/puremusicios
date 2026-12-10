import Foundation
import Testing
import Library
@testable import Presentation

/// Память сортировки (план 27): выбор и фильтры помнятся по экрану, переживают «перезапуск» (новый SortMemory на тех
/// же UserDefaults), чужое значение — выбор по умолчанию.
@MainActor
struct SortMemoryTests {
    /// Свой набор UserDefaults на тест; удаляется после.
    func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
        let name = "sort-memory-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @Test func defaultsWhenNothingStored() {
        withDefaults { defaults in
            let memory = SortMemory(defaults: defaults)
            #expect(memory.choice(for: .tracks) == SortChoice(.dateAdded, .descending))
            #expect(memory.choice(for: .albums) == SortChoice(.dateAdded, .descending))
            #expect(memory.choice(for: .artists) == SortChoice(.name, .ascending))
            #expect(memory.choice(for: .playlists) == SortChoice(.dateCreated, .descending))
            #expect(memory.choice(for: .playlist("p1")) == SortChoice(.manual, .ascending))
            #expect(memory.choice(for: .liked) == SortChoice(.dateLiked, .descending))
            #expect(memory.filters(for: "tracks", as: TrackFilter.self).isEmpty)
        }
    }

    @Test func choicePersistsPerScreen() {
        withDefaults { defaults in
            let memory = SortMemory(defaults: defaults)
            memory.set(SortChoice(.tempo, .descending), for: .tracks)
            memory.set(SortChoice(.year), for: .albums)
            memory.set(SortChoice(.title), for: .playlist("p1"))
            #expect(defaults.string(forKey: "plastinka.sort.tracks") == "tempo.desc")
            #expect(defaults.string(forKey: "plastinka.sort.playlist.p1") == "title.asc")

            let reopened = SortMemory(defaults: defaults)                  // перезапуск приложения
            #expect(reopened.choice(for: .tracks) == SortChoice(.tempo, .descending))
            #expect(reopened.choice(for: .albums) == SortChoice(.year, .descending))
            #expect(reopened.choice(for: .playlist("p1")) == SortChoice(.title, .ascending))
            #expect(reopened.choice(for: .playlist("p2")) == SortChoice(.manual, .ascending))   // у каждого свой
            #expect(reopened.choice(for: .artists) == SortChoice(.name))
        }
    }

    /// Выбор по умолчанию не хранится: ключ удаляется.
    @Test func defaultChoiceClearsTheKey() {
        withDefaults { defaults in
            let memory = SortMemory(defaults: defaults)
            memory.set(SortChoice(.title), for: .tracks)
            memory.set(SortChoice(.dateAdded), for: .tracks)
            #expect(defaults.object(forKey: "plastinka.sort.tracks") == nil)
            #expect(memory.choice(for: .tracks) == SortChoice(.dateAdded))
        }
    }

    /// Испорченное значение и ключ, которого у экрана нет («Мой порядок» у «Мне нравится»), — по умолчанию.
    @Test func foreignValuesFallBackToTheDefault() {
        withDefaults { defaults in
            defaults.set("bpm.desc", forKey: "plastinka.sort.tracks")
            defaults.set("manual.asc", forKey: "plastinka.sort.liked")
            defaults.set(42, forKey: "plastinka.sort.albums")
            let memory = SortMemory(defaults: defaults)
            #expect(memory.choice(for: .tracks) == SortChoice(.dateAdded))
            #expect(memory.choice(for: .liked) == SortChoice(.dateLiked))
            #expect(memory.choice(for: .albums) == SortChoice(.dateAdded))
        }
    }

    @Test func filtersPersistAndForget() {
        withDefaults { defaults in
            let memory = SortMemory(defaults: defaults)
            memory.set(filters: [TrackFilter.unplayed, .liked], for: "tracks")
            #expect(defaults.string(forKey: "plastinka.sort.tracks.filter") == "liked,unplayed")
            defaults.set("liked,bogus", forKey: "plastinka.sort.other.filter")
            let reopened = SortMemory(defaults: defaults)
            #expect(reopened.filters(for: "tracks", as: TrackFilter.self) == [.liked, .unplayed])
            #expect(reopened.filters(for: "other", as: TrackFilter.self) == [.liked])
            reopened.set(filters: Set<TrackFilter>(), for: "tracks")
            #expect(defaults.object(forKey: "plastinka.sort.tracks.filter") == nil)

            reopened.set(SortChoice(.duration), for: .playlist("gone"))
            reopened.set(filters: [TrackFilter.liked], for: "playlist.gone")
            reopened.forget(screenID: "playlist.gone")
            #expect(defaults.object(forKey: "plastinka.sort.playlist.gone") == nil)
            #expect(defaults.object(forKey: "plastinka.sort.playlist.gone.filter") == nil)
        }
    }
}

/// Подписи меню и строк (план 27).
struct SortTextTests {
    @Test func directionsAreWords() {
        #expect(TrackSortKey.dateAdded.directionTitle(.descending) == "Сначала новые")
        #expect(TrackSortKey.title.directionTitle(.ascending) == "А → Я")
        #expect(TrackSortKey.key.directionTitle(.ascending) == "1A → 12B")
        #expect(TrackSortKey.tempo.directionTitle(.descending) == "Сначала быстрые")
        #expect(ListSortKey.manual.directionTitle(.descending) == "В обратном порядке")
        #expect(AlbumSortKey.trackCount.directionTitle(.descending) == "Сначала больше")
    }

    @Test func analysisNoteIsHonest() {
        let some = AnalysisCoverage(total: 2500, withTempo: 120, withKey: 0)
        #expect(SortText.analysisNote(some, key: .tempo) == "Темп есть у 120 из 2500 треков — остальные в конце списка")
        #expect(SortText.analysisNote(some, key: .key)
                == "Тональность пока не известна ни у одного трека — анализ идёт сам, пока приложение открыто")
        #expect(SortText.analysisNote(some, key: .title) == nil)
        #expect(SortText.analysisNote(AnalysisCoverage(total: 3, withTempo: 3, withKey: 3), key: .tempo) == nil)
        #expect(SortText.analysisNote(AnalysisCoverage(total: 0, withTempo: 0, withKey: 0), key: .tempo) == nil)
    }

    @Test func rowDetailShowsTheSortValue() {
        let now = Date(timeIntervalSince1970: 1_796_493_700)          // 2026-12-05T18:01:40Z
        let track = LibraryTrack(id: "t", title: "Airbag", artistName: "Radiohead", albumTitle: "OK Computer",
                                 durationMs: 284_000, gainDB: 0, createdAt: "2026-12-01T10:00:00Z", provider: .youtube,
                                 providerID: "t", fileRelativePath: "Music/t.webm", codec: .opus, kbps: 137,
                                 sizeBytes: 1, coverSHA256: nil, coverTintHex: nil)
        var sorted = SortedTrack(track: track, listens: 12, lastPlayedAt: "2026-12-02T18:01:40.000Z", tempoBPM: 127.6,
                                 keyPitchClass: 9, keyMinor: true)
        #expect(SortText.detail(sorted, key: .title) == nil)
        #expect(SortText.detail(sorted, key: .album) == "OK Computer")
        #expect(SortText.detail(sorted, key: .duration) == "4:44")
        #expect(SortText.detail(sorted, key: .mostPlayed) == "12 прослушиваний")
        #expect(SortText.detail(sorted, key: .recentlyPlayed, now: now) == "слушал 3 дня назад")
        #expect(SortText.detail(sorted, key: .tempo) == "128 BPM")
        #expect(SortText.detail(sorted, key: .key) == "8A")
        sorted = SortedTrack(track: track, listens: 0)
        #expect(SortText.detail(sorted, key: .mostPlayed) == "не слушал")
        #expect(SortText.detail(sorted, key: .recentlyPlayed) == "не слушал")
        #expect(SortText.detail(sorted, key: .tempo) == "темп не известен")
        #expect(SortText.detail(sorted, key: .key) == "тональность не известна")
        #expect(SortText.listens(1) == "1 прослушивание" && SortText.listens(3) == "3 прослушивания")
    }
}
