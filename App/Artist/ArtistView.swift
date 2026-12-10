import SwiftUI
import Library
import Presentation
import Sourcing

/// Страница исполнителя: живая шапка, «Слушать» и «Скачать всё», «Радио исполнителя» и «Следить», «Главное»
/// (Популярное, Альбомы, Синглы и EP) и «Все треки» (треклисты всех релизов без дублей по популярности, собираются при
/// первом показе). У строк «Популярного» и «Всех треков» — прослушивания и, со второго дня, стрелки мест ▲▼.
struct ArtistView: View {
    let route: Route
    let model: ArtistModel
    /// Имя в навигации появляется, когда шапка уехала под неё.
    @State private var headerHidden = false

    var body: some View {
        Group {
            switch model.state {
            case .loading:
                ScrollView {
                    VStack(spacing: 28) {
                        ArtistHeader(name: model.title, audience: nil, covers: [])
                        ProgressView()
                    }
                }
                .ignoresSafeArea(.container, edges: .top)
                .scrollDisabled(true)
            case .notFound:
                ContentUnavailableView("Исполнитель не найден на YouTube Music", systemImage: "music.microphone",
                                       description: Text(model.title))
            case .failed(let message):
                ContentUnavailableView {
                    Label(message, systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Повторить") { route.retry() }
                        .buttonStyle(.bordered)
                }
            case .loaded(let page):
                ArtistPageView(route: route, model: model, page: page, headerHidden: $headerHidden)
            }
        }
        .navigationTitle(headerHidden ? model.title : "")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private enum ArtistSection: String, CaseIterable, Identifiable {
    case main, tracks

    var id: String { rawValue }

    var title: String {
        switch self {
        case .main: "Главное"
        case .tracks: "Все треки"
        }
    }
}

private struct ArtistPageView: View {
    let route: Route
    let model: ArtistModel
    let page: ArtistPage
    @Binding var headerHidden: Bool
    @State private var section = ArtistSection.main
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ArtistHeader(name: page.name, audience: page.audience, covers: model.collage)
                ArtistActions(route: route, model: model)
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                Picker("Раздел", selection: $section) {
                    ForEach(ArtistSection.allCases) { section in
                        Text(section.title).tag(section)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20)
                .padding(.top, 22)
                switch section {
                case .main: main
                case .tracks: ArtistAllTracks(route: route, model: model)
                }
            }
            .padding(.bottom, 32)
        }
        .ignoresSafeArea(.container, edges: .top)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top > ArtistHeader.height - 120
        } action: { _, hidden in
            headerHidden = hidden
        }
        // План 28: «Поделиться» — канал YouTube Music, «Популярное» списком, карточка-коллаж.
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareToolbarButton { CollectionShareRequest(.artist(page, collage: model.collage)) }
            }
        }
    }

    @ViewBuilder private var main: some View {
        if !page.topTracks.isEmpty {
            SectionTitle("Популярное")
            LazyVStack(spacing: 0) {
                ForEach(page.topTracks) { candidate in
                    SearchRow(candidate: candidate, popularity: model.popularity(ofTop: candidate)) {
                        app.listen(candidate)
                    }
                }
            }
        }
        if !page.albums.isEmpty {
            SectionTitle("Альбомы")
            ReleaseCarousel(releases: page.albums)
        }
        if !page.singles.isEmpty {
            SectionTitle("Синглы и EP")
            ReleaseCarousel(releases: page.singles)
        }
        if page.topTracks.isEmpty && page.albums.isEmpty && page.singles.isEmpty {
            Text("На YouTube Music у исполнителя пока нет треков и релизов")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 32)
        }
    }
}

private struct SectionTitle: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.title3.weight(.bold))
            .padding(.horizontal, 20)
            .padding(.top, 28)
            .padding(.bottom, 10)
            .accessibilityAddTraits(.isHeader)
    }
}

/// «Альбомы» и «Синглы и EP»: лента обложек, тап — страница релиза.
private struct ReleaseCarousel: View {
    let releases: [AlbumRef]
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(releases) { release in
                    Button {
                        app.openAlbum(.ref(release))
                    } label: {
                        ReleaseTile(release: release)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
    }
}

private struct ReleaseTile: View {
    let release: AlbumRef

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ArtworkSquare(artwork: release.thumbnailURL.map { .remote($0) }, variant: .thumbnail)
                .frame(width: 148)
                .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
            Text(release.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .padding(.top, 8)
            Text(caption)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.top, 1)
        }
        .frame(width: 148, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Открыть релиз")
    }

    private var caption: String {
        let kind = switch release.kind {
        case .album: "Альбом"
        case .single: "Сингл"
        case .ep: "EP"
        }
        return [release.year.map(String.init), kind].compactMap { $0 }.joined(separator: " · ")
    }
}

/// «Слушать» (скачанные треки исполнителя) и «Скачать всё» / «Остановить» с ходом «Скачано N из M».
private struct ArtistActions: View {
    let route: Route
    let model: ArtistModel
    @Environment(AppModel.self) private var app
    /// «Скачать всё» нажато, «Все треки» ещё собираются.
    @State private var collecting = false

    var body: some View {
        // ✓ — по всей библиотеке, «Слушать» — только музыка (план 26: подкасты канала сюда не попадают).
        let library = model.libraryTracks(in: app.tracks)
        let progress = AlbumProgress(tracks: model.tracks.map(\.track),
                                     saved: saved(model.libraryTracks(in: app.libraryTracks)),
                                     status: { app.board.status(of: $0) })
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    app.play(library, startAt: 0)
                } label: {
                    Label("Слушать", systemImage: "play.fill")
                        .font(.callout.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(.white)
                .foregroundStyle(.black)
                .disabled(library.isEmpty)
                .accessibilityHint(library.isEmpty ? "Сначала скачай треки исполнителя" : "Играть скачанные треки")

                Button {
                    if progress.active > 0 {
                        stop()
                    } else {
                        downloadAll()
                    }
                } label: {
                    mainLabel(progress)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .disabled(collecting || (progress.active == 0 && model.tracksState == .loaded && progress.isComplete))
            }
            .controlSize(.large)
            if let page = model.page {
                HStack(spacing: 12) {
                    // План 14: волна канала (кнопка «Радио» YouTube Music) или, без неё, — от первого трека «Популярного».
                    Button {
                        app.startArtistRadio(page)
                    } label: {
                        Label("Радио исполнителя", systemImage: "dot.radiowaves.left.and.right")
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    // План 20: новые релизы исполнителя — на Главной.
                    FollowButton(browseID: page.browseID, name: page.name)
                }
            }
            statusLine(progress)
        }
        .animation(.default, value: progress.action)
    }

    private var group: String { "artist:" + (model.page?.browseID ?? model.title) }

    /// Скачан: в библиотеке тем же видео или тем же названием у этого исполнителя (скачан раньше другим видео).
    private func saved(_ library: [LibraryTrack]) -> (AlbumTrack) -> Bool {
        let titles = Set(library.map { TitleMatching.normalized($0.title) })
        let board = app.board
        return { track in
            (track.candidate.map(board.isSaved) ?? false) || titles.contains(TitleMatching.normalized(track.title))
        }
    }

    /// Собрать «Все треки» (если ещё не собраны) и поставить всё недостающее одной группой.
    private func downloadAll() {
        collecting = true
        Task {
            await route.loadTracks()
            collecting = false
            // Ушли со страницы — сбор отменён, качать нечего.
            if model.tracksState == .idle { return }
            let tracks = model.tracks.map(\.track)
            let missing = AlbumProgress.missing(tracks, saved: saved(model.libraryTracks(in: app.libraryTracks)),
                                                status: { app.board.status(of: $0) })
            app.board.saveAll(missing, group: group)
        }
    }

    private func stop() {
        let board = app.board
        board.stop(group: group)
        for candidate in model.tracks.compactMap(\.track.candidate) where board.isActive(candidate) {
            board.stop(candidate)
        }
    }

    @ViewBuilder private func mainLabel(_ progress: AlbumProgress) -> some View {
        if collecting {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Собираю \(model.releasesLoaded) из \(model.releasesTotal)").monospacedDigit()
            }
        } else if progress.active > 0 {
            Label("Остановить", systemImage: "stop.fill")
        } else if model.tracksState == .loaded && progress.isComplete {
            Label("Всё скачано", systemImage: "checkmark.circle.fill")
        } else {
            Label("Скачать всё", systemImage: "arrow.down.circle")
        }
    }

    @ViewBuilder private func statusLine(_ progress: AlbumProgress) -> some View {
        if progress.active > 0 {
            VStack(spacing: 6) {
                ProgressView(value: progress.fraction)
                    .tint(.white)
                    .animation(.linear(duration: 0.25), value: progress.fraction)
                Text("Скачано \(progress.saved) из \(progress.total)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
        } else if progress.failed > 0 {
            Text("Не скачалось: \(progress.failed) — нажми «Скачать всё» ещё раз")
                .font(.footnote)
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
        } else if progress.stopped > 0 {
            Text("Остановлено: \(progress.stopped) — «Скачать всё» продолжит")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }
}

/// «Все треки»: треклисты альбомов, EP и синглов без дублей (альбомная версия вместо сингла), по популярности —
/// самые слушаемые сверху, песни без счётчика — в конце, от новых релизов к старым. Собираются при первом показе,
/// по четыре релиза сразу, с честным счётчиком.
private struct ArtistAllTracks: View {
    let route: Route
    let model: ArtistModel
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 8)
            LazyVStack(spacing: 0) {
                ForEach(model.tracks) { item in
                    if let candidate = item.track.candidate {
                        SearchRow(candidate: candidate, popularity: model.popularity(of: item)) {
                            app.listen(candidate)
                        }
                    } else {
                        UnavailableTrackRow(item: item, popularity: model.popularity(of: item))
                    }
                }
            }
        }
        .task { await route.loadTracks() }
    }

    @ViewBuilder private var header: some View {
        let total = model.releasesTotal
        switch model.tracksState {
        case .idle, .loading:
            VStack(alignment: .leading, spacing: 8) {
                Text("Собираю треки: \(model.releasesLoaded) из \(total) \(releases(total))")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                ProgressView(value: Double(model.releasesLoaded), total: Double(max(total, 1)))
                    .tint(.white)
            }
        case .loaded:
            Text(total == 0 ? "У исполнителя нет релизов на YouTube Music"
                            : "\(Formatting.trackCount(model.tracks.count)) из \(total) \(releases(total))"
                                + (model.tracks.contains(where: \.isRanked) ? " · самые слушаемые сверху" : ""))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
        case .failed(let message):
            HStack(alignment: .top, spacing: 10) {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Повторить") {
                    Task { await route.loadTracks() }
                }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.borderless)
            }
        }
    }

    /// «из 1 релиза», «из 5 релизов».
    private func releases(_ count: Int) -> String {
        count % 10 == 1 && count % 100 != 11 ? "релиза" : "релизов"
    }
}

/// Трек релиза, которого нет на YouTube: бледный, без действий (прослушивания и стрелка — как у всех).
private struct UnavailableTrackRow: View {
    let item: ArtistTrack
    let popularity: TrackPopularity

    var body: some View {
        TrackListRow(leading: .artwork(item.release.thumbnailURL.map { .remote($0) }), title: item.track.title,
                     dimmed: true, action: nil) {
            PopularityLine(popularity: popularity, subtitle: "нет на YouTube · \(item.release.title)")
        }
    }
}
