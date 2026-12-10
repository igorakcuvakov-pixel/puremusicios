import SwiftUI
import Library
import Presentation

/// Лупа «Моё»: поиск по библиотеке своим экраном — поле сразу в фокусе; пустой запрос — история выбранных
/// в поиске треков или подсказка, что ищется.
struct MineSearchScreen: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var active = true
    @State private var controller = LibrarySearchController()

    var body: some View {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let libraryRevision = LibraryRevision(tracks: app.tracks, albums: app.albums, artists: app.artists,
                                              playlists: app.lists.shelf.playlists)
        Group {
            if trimmed.isEmpty {
                MineSearchHistoryView()
            } else {
                MineSearchResults(query: query, controller: controller)
            }
        }
        .background(Color.black)
        .searchable(text: $query, isPresented: $active, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Поиск в «Моё»")
        .navigationTitle("Поиск")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: libraryRevision) {
            controller.updateLibrary(tracks: app.tracks, albums: app.albums, artists: app.artists,
                                     playlists: app.lists.shelf.playlists)
        }
        .onChange(of: query) { _, now in
            controller.type(now)
        }
    }

    private struct LibraryRevision: Equatable {
        let tracks: [LibraryTrack]
        let albums: [LibraryAlbum]
        let artists: [LibraryArtist]
        let playlists: [PlaylistSummary]
    }
}

/// История выбранных треков при пустом запросе в поиске по библиотеке («Моё»).
private struct MineSearchHistoryView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let byID = Dictionary(app.libraryTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let historyTracks = app.searchHistory.libraryTrackIDs.compactMap { byID[$0] }
        if historyTracks.isEmpty {
            ContentUnavailableView("Поиск в «Моё»", systemImage: "magnifyingglass",
                                   description: Text("Треки, альбомы, исполнители и плейлисты библиотеки"))
        } else {
            List {
                Section {
                    ForEach(Array(historyTracks.enumerated()), id: \.element.id) { index, track in
                        TrackRow(track: track) {
                            app.play(historyTracks, startAt: index)
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            LikeSwipe(target: .track(track.id))
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                app.searchHistory.removeLibrary(trackID: track.id)
                            } label: {
                                Label("Удалить", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("История поиска")
                        Spacer()
                        Button("Очистить") {
                            app.searchHistory.clearLibrary()
                        }
                        .font(.footnote.weight(.semibold))
                        .textCase(nil)
                    }
                }
            }
            .trackListStyle()
        }
    }
}

/// Поиск в «Моё»: нечёткий поиск по библиотеке (`LibraryFuzzyIndex`: транслит, фонетика RU↔EN, опечатки,
/// раскладка) с ранжированием по релевантности; группы «Треки», «Альбомы», «Исполнители», «Плейлисты».
struct MineSearchResults: View {
    let query: String
    let controller: LibrarySearchController
    @Environment(AppModel.self) private var app

    var body: some View {
        let results = controller.results
        List {
            if !results.tracks.isEmpty {
                Section("Треки") {
                    ForEach(Array(results.tracks.enumerated()), id: \.element.id) { index, track in
                        TrackRow(track: track) {
                            app.searchHistory.recordLibrary(trackID: track.id)
                            app.play(results.tracks, startAt: index)
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            LikeSwipe(target: .track(track.id))
                        }
                    }
                }
            }
            if !results.albums.isEmpty {
                Section("Альбомы") {
                    ForEach(results.albums) { album in
                        Button {
                            app.openLibraryAlbum(album)
                        } label: {
                            SearchLinkRow(artwork: album.coverSHA256.map { .library(sha256: $0) }, title: album.title,
                                          subtitle: MineModel.caption(album), round: false)
                        }
                        .accessibilityHint("Открыть альбом")
                        .trackListItem()
                    }
                }
            }
            if !results.artists.isEmpty {
                Section("Исполнители") {
                    ForEach(results.artists) { artist in
                        ArtistRowButton(artist: artist)
                            .trackListItem()
                    }
                }
            }
            if !results.playlists.isEmpty {
                Section("Плейлисты") {
                    ForEach(results.playlists) { playlist in
                        Button {
                            app.openPlaylist(playlist.id)
                        } label: {
                            PlaylistRow(playlist: playlist)
                        }
                        .trackListItem()
                    }
                }
            }
        }
        .trackListStyle()
        .environment(\.onSearchInteract) { interaction in
            if case .library(let trackID) = interaction {
                app.searchHistory.recordLibrary(trackID: trackID)
            }
        }
        .overlay {
            if controller.hasSearched, results.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
    }
}

/// «Моё» → «Исполнители»: исполнители библиотеки по алфавиту; тап — страница исполнителя.
/// План 27: «Сортировка» в панели — имя, число треков, «Часто слушаю», «Недавно слушал» (прослушивания — из базы,
/// только пока выбран такой ключ). Отслеживаемые — как были, сверху.
struct MineArtists: View {
    @Environment(AppModel.self) private var app
    /// Прослушивания треков; nil — ещё не прочитаны (подписи «не слушал» до чтения не врут).
    @State private var plays: [String: TrackPlays]?
    @State private var playsError: String?

    var body: some View {
        let followed = app.follows.followed
        let choice = app.sorting.choice(for: .artists)
        let needsPlays = choice.key == .mostPlayed || choice.key == .recentlyPlayed
        let artists = LibrarySorting.artists(app.artists, tracks: app.tracks, plays: plays ?? [:], by: choice)
        let stats = needsPlays ? plays.map { LibrarySorting.artistPlays(tracks: app.tracks, plays: $0) } : nil
        List {
            if let playsError {
                Label(playsError, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            // План 20: отслеживаемые — сверху; свайп — «Не следить».
            if !followed.isEmpty {
                Section("Вы следите") {
                    ForEach(followed) { artist in
                        FollowedArtistRow(artist: artist)
                    }
                }
            }
            if followed.isEmpty {
                ForEach(artists) { artist in
                    ArtistRowButton(artist: artist, detail: stats.flatMap { detail($0[artist.id], key: choice.key) })
                }
            } else if !artists.isEmpty {
                Section("В библиотеке") {
                    ForEach(artists) { artist in
                        ArtistRowButton(artist: artist, detail: stats.flatMap { detail($0[artist.id], key: choice.key) })
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SortMenu(screen: .artists)
            }
        }
        .overlay {
            if app.artists.isEmpty && followed.isEmpty {
                ContentUnavailableView("Исполнителей пока нет", systemImage: "music.mic",
                                       description: Text("Скачай трек — его исполнитель появится здесь"))
            }
        }
        .task(id: needsPlays) {
            guard needsPlays else { return }
            let store = app.store
            await RetryingObservation.run({ store.observeTrackPlays() },
                                          onValue: { plays = $0 },
                                          onError: { error in
                                              playsError = error.map {
                                                  ErrorText.describe($0, failed: "Прослушивания не читаются")
                                              }
                                          })
        }
    }

    /// Подпись к «N треков в библиотеке» при сортировке по прослушиваниям.
    private func detail(_ plays: TrackPlays?, key: ArtistSortKey) -> String? {
        switch key {
        case .name, .trackCount: return nil
        case .mostPlayed:
            let listens = plays?.listens ?? 0
            return listens == 0 ? "не слушал" : SortText.listens(listens)
        case .recentlyPlayed:
            return plays?.lastPlayedAt.map { SortText.lastPlayed($0, now: .now) } ?? "не слушал"
        }
    }
}

/// Отслеживаемый исполнитель (план 20): тап — его страница; свайп — «Не следить». Проверка не вышла — причина.
private struct FollowedArtistRow: View {
    let artist: FollowedArtist
    @Environment(AppModel.self) private var app

    var body: some View {
        Button {
            app.openArtist(artist.browseID.map { .browseID($0, name: artist.name) } ?? .name(artist.name))
        } label: {
            SearchLinkRow(artwork: nil, title: artist.name, subtitle: subtitle, round: true)
        }
        .swipeActions(edge: .trailing) {
            Button("Не следить", role: .destructive) {
                let follows = app.follows
                Task { await follows.unfollow(artist) }
            }
        }
        .accessibilityHint("Открыть страницу исполнителя")
    }

    private var subtitle: String {
        if let error = artist.checkError { return error }
        return artist.checkedAt == nil ? "Ещё не проверялся" : "Новые релизы — на Главной"
    }
}

/// Исполнитель библиотеки: круглая обложка, имя, «N треков»; тап — его страница (`ArtistView`).
struct ArtistRowButton: View {
    let artist: LibraryArtist
    /// План 27: то, по чему отсортированы исполнители (прослушивания), — после числа треков.
    var detail: String?
    @Environment(AppModel.self) private var app

    var body: some View {
        Button {
            app.openArtist(ArtistModel.Target(artist.credit))
        } label: {
            SearchLinkRow(artwork: artist.coverSHA256.map { .library(sha256: $0) }, title: artist.name,
                          subtitle: [Formatting.trackCount(artist.trackCount) + " в библиотеке", detail]
                              .compactMap { $0 }.joined(separator: " · "),
                          round: true)
        }
        .accessibilityHint("Открыть страницу исполнителя")
    }
}

/// Строка-переход: обложка (круглая у исполнителя), название, подпись, шеврон.
struct SearchLinkRow: View {
    let artwork: Artwork?
    let title: String
    let subtitle: String
    let round: Bool

    var body: some View {
        HStack(spacing: 12) {
            CoverImage(artwork: artwork, size: TrackRowStyle.artwork, cornerRadius: TrackRowStyle.artworkRadius)
                .clipShape(round ? AnyShape(Circle()) : AnyShape(Rectangle()))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(TrackRowStyle.titleFont).foregroundStyle(Color.primary).lineLimit(1)
                Text(subtitle).font(TrackRowStyle.subtitleFont).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
