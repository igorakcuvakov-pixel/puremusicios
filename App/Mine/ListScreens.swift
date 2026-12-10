import SwiftUI
import PhotosUI
import Library
import Presentation
import Sourcing

/// «Мне нравится» (решение 1): новые лайки сверху. Снять ♥ — свайп от левого края или меню трека.
struct LikedScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ListScreen(title: "Мне нравится", items: app.lists.shelf.liked, playlistID: nil)
            .navigationTitle("Мне нравится")
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// «Плейлисты» (решение 5): «Новый плейлист» сверху, плейлисты — новые сверху. Тап — экран плейлиста.
/// План 27: «Сортировка» — дата создания, название, «Недавно слушал» (любой трек плейлиста), число треков.
struct PlaylistsScreen: View {
    @Environment(AppModel.self) private var app
    @State private var naming = false
    @State private var name = ""
    @State private var plays: [String: TrackPlays] = [:]
    @State private var playsError: String?

    var body: some View {
        let lists = app.lists
        let choice = app.sorting.choice(for: .playlists)
        let playlists = LibrarySorting.playlists(lists.shelf.playlists, plays: plays, by: choice)
        List {
            if let error = lists.readError ?? playsError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            Section {
                Button {
                    name = ""
                    naming = true
                } label: {
                    Label("Новый плейлист", systemImage: "plus")
                }
            }
            Section {
                if lists.shelf.playlists.isEmpty {
                    Text("Плейлистов пока нет. Создай первый или добавь трек через «⋯» → «Добавить в плейлист…»")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                ForEach(playlists) { playlist in
                    Button {
                        app.openPlaylist(playlist.id)
                    } label: {
                        PlaylistRow(playlist: playlist)
                    }
                }
            }
        }
        .navigationTitle("Плейлисты")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SortMenu(screen: .playlists,
                         note: choice.key == .recentlyPlayed ? "По последнему прослушиванию любого трека плейлиста" : nil)
            }
        }
        .task(id: choice.key == .recentlyPlayed) {
            guard choice.key == .recentlyPlayed else { return }
            let store = app.store
            await RetryingObservation.run({ store.observeTrackPlays() },
                                          onValue: { plays = $0 },
                                          onError: { error in
                                              playsError = error.map {
                                                  ErrorText.describe($0, failed: "Прослушивания не читаются")
                                              }
                                          })
        }
        .alert("Новый плейлист", isPresented: $naming) {
            TextField("Название", text: $name)
            Button("Создать") {
                let name = self.name
                Task {
                    if let id = await lists.createPlaylist(named: name) { app.openPlaylist(id) }
                }
            }
            Button("Отмена", role: .cancel) {}
        }
    }
}

/// Строка плейлиста: коллаж, имя, «N треков».
struct PlaylistRow: View {
    let playlist: PlaylistSummary
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 12) {
            CollageView(covers: Collage.covers(playlist.items), custom: app.lists.customArtwork(playlist.id),
                        cornerRadius: 6)
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name).foregroundStyle(Color.primary).lineLimit(1)
                Text(Formatting.trackCount(playlist.items.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Открыть плейлист")
    }
}

/// Плейлист (решения 5–7): шапка и строки; «Править» — перетаскивание; «⋯» — переименовать, удалить.
struct PlaylistScreen: View {
    let playlistID: String
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var name = ""
    @State private var deleting = false
    @State private var pickingCover = false
    @State private var pickedCover: PhotosPickerItem?

    var body: some View {
        let lists = app.lists
        if let playlist = lists.shelf.playlist(playlistID) {
            ListScreen(title: playlist.name, items: playlist.items, playlistID: playlist.id)
                .navigationTitle(playlist.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        // План 27: перетаскивание — только в «Моём порядке» без фильтра.
                        if ListScreen.canReorder(app, playlistID: playlistID) {
                            EditButton()
                        }
                        Menu {
                            Button {
                                name = playlist.name
                                renaming = true
                            } label: {
                                Label("Переименовать", systemImage: "pencil")
                            }
                            Button {
                                pickingCover = true
                            } label: {
                                Label("Обложка…", systemImage: "photo")
                            }
                            if lists.customCovers[playlistID] != nil {
                                Button {
                                    Task { await lists.removeCover(of: playlistID) }
                                } label: {
                                    Label("Убрать свою обложку", systemImage: "photo.badge.minus")
                                }
                            }
                            // План 28: «Поделиться» — список текстом со ссылками на треки и карточка.
                            ShareMenuItem {
                                CollectionShareRequest(.playlist(name: playlist.name, items: playlist.items),
                                                       custom: lists.customArtwork(playlistID))
                            }
                            Button(role: .destructive) {
                                deleting = true
                            } label: {
                                Label("Удалить плейлист", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("Ещё")
                    }
                }
                .photosPicker(isPresented: $pickingCover, selection: $pickedCover, matching: .images)
                .onChange(of: pickedCover) { _, item in
                    guard let item else { return }
                    pickedCover = nil
                    Task {
                        // Фото любого формата: квадрат и JPEG делает PlaylistCovers.
                        guard let data = try? await item.loadTransferable(type: Data.self) else {
                            lists.actionError = "Не удалось прочитать выбранное фото"
                            return
                        }
                        await lists.setCover(data, for: playlistID)
                    }
                }
                .alert("Переименовать плейлист", isPresented: $renaming) {
                    TextField("Название", text: $name)
                    Button("Готово") {
                        let name = self.name
                        Task { await lists.renamePlaylist(playlistID, to: name) }
                    }
                    Button("Отмена", role: .cancel) {}
                }
                .confirmationDialog("Удалить плейлист «\(playlist.name)»?", isPresented: $deleting,
                                    titleVisibility: .visible) {
                    Button("Удалить", role: .destructive) {
                        Task {
                            await lists.deletePlaylist(playlistID)
                            if lists.actionError == nil {
                                app.sorting.forget(screenID: SortScreen<ListSortKey>.playlist(playlistID).id)
                                dismiss()
                            }
                        }
                    }
                    Button("Отмена", role: .cancel) {}
                } message: {
                    Text("Треки останутся в библиотеке.")
                }
        } else {
            ContentUnavailableView("Плейлиста больше нет", systemImage: "music.note.list")
        }
    }
}

/// Экран списка: шапка и строки. У плейлиста (playlistID) — свайп «Убрать» и перетаскивание в «Править»;
/// у «Мне нравится» — нет. Свайп от левого края — ♥ у обоих.
/// План 27: «Сортировка» (у плейлиста — «Мой порядок» по умолчанию, у «Мне нравится» — дата ♥) и чипы «Скачано» /
/// «Потоком», если в списке есть и те и другие. Сортировка показывает, но не переписывает порядок плейлиста — это
/// делает только «Сохранить этот порядок» (с подтверждением). Перетаскивание — только в «Моём порядке» без фильтра.
/// У «Мне нравится» — лупа рядом с «Сортировкой» (как у Яндекс Музыки): поле над списком, список сужается по мере
/// ввода (`ListSearch`: название, исполнители, альбом; регистр, ё = е, «lsp» = «ЛСП»), в той же сортировке и с теми же
/// чипами; тап по найденному играет найденные по порядку. Шапка на время поиска убрана.
struct ListScreen: View {
    let title: String
    let items: [ListedTrack]
    let playlistID: String?
    @Environment(AppModel.self) private var app
    @Environment(\.editMode) private var editMode
    @State private var confirmingSave = false
    @State private var search = ListSearch()
    @State private var searching = false
    @State private var cache = ListSnapshotCache()
    /// Клавиатура поиска: тап по найденному её убирает — видно, что заиграло.
    @FocusState private var searchFocused: Bool

    /// Экран сортировки: свой у каждого плейлиста, общий у «Мне нравится».
    static func screen(_ playlistID: String?) -> SortScreen<ListSortKey> {
        playlistID.map(SortScreen.playlist) ?? .liked
    }

    /// Перетаскивать можно: плейлист, «Мой порядок» по возрастанию, без фильтра.
    @MainActor static func canReorder(_ app: AppModel, playlistID: String?) -> Bool {
        guard let playlistID else { return false }
        let screen = Self.screen(playlistID)
        return app.sorting.choice(for: screen) == SortChoice(.manual)
            && app.sorting.filters(for: screen.id, as: ListFilter.self).isEmpty
    }

    var body: some View {
        let lists = app.lists
        let screen = Self.screen(playlistID)
        let choice = app.sorting.choice(for: screen)
        let filters = app.sorting.filters(for: screen.id, as: ListFilter.self)
        let snapshot = cache.resolve(items: items, choice: choice, filters: filters,
                                     searching: searching, foundOrder: search.foundOrder) { filtered in
            searching ? search.narrow(filtered) : filtered
        }
        let shown = snapshot.shown
        let saved = snapshot.saved
        let savedIndex = snapshot.savedIndex
        let reorder = Self.canReorder(app, playlistID: playlistID)
        let chips = snapshot.hasMix || !filters.isEmpty
        let nothingFound = searching && search.foundOrder != nil && shown.isEmpty
        ScrollViewReader { proxy in
            List {
                if !searching {
                    ListHeader(title: title, items: items, saved: saved, playlistID: playlistID)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                if let error = lists.readError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .trackListItem()
                        .id(ListTop.error)
                }
                if chips {
                    FilterChips(all: ListFilter.allCases, selected: filters, title: \.title) { filter in
                        // «Скачано» и «Потоком» — одно из двух: второе нажатие снимает.
                        app.sorting.set(filters: filters.contains(filter) ? [] : [filter], for: screen.id)
                    }
                    .id(ListTop.chips)
                }
                Section {
                    if items.isEmpty {
                        Text(playlistID == nil
                             ? "Здесь будут треки с ♥ — на «Сейчас играет», в меню трека или свайпом вправо"
                             : "Плейлист пуст — добавь трек через «⋯» → «Добавить в плейлист…»")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .trackListItem()
                    } else if nothingFound {
                        Text(Self.nothingFound(filters))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .trackListItem()
                            .id(ListTop.nothing)
                    } else if shown.isEmpty {
                        Text(filters.contains(.saved) ? "Скачанных здесь пока нет" : "Все треки здесь уже скачаны")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .trackListItem()
                    }
                    ForEach(shown) { item in
                        row(item, saved: saved, savedIndex: savedIndex)
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                LikeSwipe(target: .track(item.id))
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                if let playlistID {
                                    Button(role: .destructive) {
                                        Task { await lists.remove(trackID: item.id, from: playlistID) }
                                    } label: {
                                        Label("Убрать", systemImage: "minus.circle")
                                    }
                                }
                            }
                    }
                    .onMove(perform: reorder ? playlistID.map(mover) : nil)
                }
            }
            .trackListStyle()
            .scrollDismissesKeyboard(.immediately)
            .safeAreaBar(edge: .top) {
                if searching {
                    ListSearchField(prompt: "Поиск в «\(title)»", search: search, focused: $searchFocused) {
                        searching = false
                        search.close()
                    }
                }
            }
            .onChange(of: search.foundOrder) {
                // Новый ответ — с начала: найденное сверху, а не где-то под прокруткой полного списка.
                guard searching else { return }
                let top: String? = lists.readError != nil ? ListTop.error : chips ? ListTop.chips
                    : nothingFound ? ListTop.nothing : shown.first?.id
                if let top { proxy.scrollTo(top, anchor: .top) }
            }
        }
        .onChange(of: searching) { _, now in
            if now { search.index(items) }
        }
        .onChange(of: items) { _, now in
            // Снятый ♥ или докачанный трек — индекс заново, найденное пересчитывается сразу.
            if searching { search.index(now) }
        }
        .toolbar {
            if playlistID == nil, !items.isEmpty, !searching {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        searching = true
                    } label: {
                        Label("Поиск", systemImage: "magnifyingglass")
                    }
                    .accessibilityLabel("Поиск в «\(title)»")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                SortMenu(screen: screen) {
                    if playlistID != nil, choice != SortChoice(.manual), !items.isEmpty {
                        Section {
                            Button {
                                confirmingSave = true
                            } label: {
                                Label("Сохранить этот порядок", systemImage: "square.and.arrow.down")
                            }
                        }
                    }
                }
            }
        }
        .onChange(of: reorder) { _, now in
            // Ушли из «Моего порядка» посреди «Править» — правка закрывается (кнопки «Править» больше нет).
            if !now { editMode?.wrappedValue = .inactive }
        }
        .confirmationDialog("Сохранить этот порядок?", isPresented: $confirmingSave, titleVisibility: .visible) {
            Button("Сохранить") {
                guard let playlistID else { return }
                // Весь плейлист, а не только видимое под фильтром: сохранение ничего не убирает.
                let order = LibrarySorting.items(items, by: choice).map(\.id)
                Task {
                    if await lists.saveOrder(of: playlistID, trackIDs: order) {
                        app.sorting.set(SortChoice(.manual), for: screen)
                    }
                }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Порядок «\(choice.key.title): \(choice.key.directionTitle(choice.direction))» станет «Моим порядком» "
                 + "плейлиста, перетаскивать можно будет от него.")
        }
    }

    /// Честная строка «ничего»: с включённым чипом — и о нём (искали только среди скачанных или потоковых).
    static func nothingFound(_ filters: Set<ListFilter>) -> String {
        let base = "Ничего не нашлось в «Мне нравится»"
        guard filters.count == 1, let only = filters.first else { return base }
        return base + " (фильтр «\(only.title)»)"
    }

    /// Скачанный — `TrackRow` (тап играет скачанные списка с него); ожидающий — `PendingRow`.
    @ViewBuilder private func row(_ item: ListedTrack, saved: [LibraryTrack], savedIndex: [String: Int]) -> some View {
        switch item.content {
        case .saved(let track):
            TrackRow(track: track) {
                searchFocused = false
                if let index = savedIndex[track.id] {
                    app.play(saved, startAt: index)
                }
            }
        case .pending(let pending):
            PendingRow(pending: pending) { searchFocused = false }
        }
    }

    /// Перетаскивание строки плейлиста: экран — сразу, база — следом (`LibraryLists.move`).
    private func mover(_ playlistID: String) -> (IndexSet, Int) -> Void {
        let lists = app.lists
        return { source, destination in
            Task { await lists.move(in: playlistID, from: source, to: destination) }
        }
    }
}

/// Якоря прокрутки к началу списка при новом ответе поиска (строки треков — по своему id).
private enum ListTop {
    static let error = "list-top-error"
    static let chips = "list-top-chips"
    static let nothing = "list-top-nothing"
}

/// Поле поиска над списком (лупа «Мне нравится»): сразу в фокусе; «×» — очистить (весь список сразу), «Отмена» —
/// закрыть поиск. Текст держит само поле: ввод не перерисовывает список — его перерисует ответ `ListSearch`
/// (через ~0,15 с после последней буквы, поиск вне главного потока).
private struct ListSearchField: View {
    let prompt: String
    let search: ListSearch
    let focused: FocusState<Bool>.Binding
    let onCancel: () -> Void
    @State private var text = ""

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(prompt, text: $text)
                    .focused(focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit { focused.wrappedValue = false }
                if !text.isEmpty {
                    Button {
                        text = ""
                        focused.wrappedValue = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Очистить")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .glassEffect(.regular, in: .capsule)
            Button("Отмена") {
                focused.wrappedValue = false
                onCancel()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .onChange(of: text) { _, now in search.type(now) }
        .task { focused.wrappedValue = true }
    }
}

/// Шапка списка (решение 7): коллаж, имя, «N треков», «Слушать» и «Перемешать» — по скачанным трекам.
private struct ListHeader: View {
    let title: String
    let items: [ListedTrack]
    let saved: [LibraryTrack]
    let playlistID: String?
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 10) {
            CollageView(covers: Collage.covers(items), custom: playlistID.flatMap { app.lists.customArtwork($0) })
                .frame(width: 200, height: 200)
                .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
            Text(title)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .lineLimit(2)
            Text(caption)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button {
                    play(shuffled: false)
                } label: {
                    Label("Слушать", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                Button {
                    play(shuffled: true)
                } label: {
                    Label("Перемешать", systemImage: "shuffle").frame(maxWidth: .infinity)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(saved.isEmpty)
            .padding(.top, 4)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
    }

    /// «12 треков» или «12 треков · не скачано 2».
    private var caption: String {
        let waiting = items.count - saved.count
        return [Formatting.trackCount(items.count), waiting > 0 ? "не скачано \(waiting)" : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    /// «Слушать» — с первого по порядку, «Перемешать» — со случайного, остальные вперемешку.
    private func play(shuffled: Bool) {
        guard !saved.isEmpty else { return }
        app.player.setShuffle(shuffled)
        app.play(saved, startAt: shuffled ? Int.random(in: saved.indices) : 0)
    }
}

/// Ожидающая строка (решение 3): бледная обложка, название серым, ход загрузки со «стопом»; сбой или «стоп» —
/// причина и «Повторить». Тап — слушать потоком, как строку поиска; долгое нажатие — меню строки (очередь, ♥,
/// плейлист, исполнители).
struct PendingRow: View {
    let pending: PendingTrack
    /// Перед «слушать потоком» (поиск в «Мне нравится» убирает клавиатуру).
    var willListen: () -> Void = {}
    @Environment(AppModel.self) private var app

    var body: some View {
        let lists = app.lists
        let status = lists.status(of: pending)
        let candidate = pending.candidate
        TrackListRow(leading: .artwork(pending.thumbnailURL.map { .remote($0) }), title: pending.title, muted: true,
                     action: {
                         willListen()
                         app.listen(candidate)
                     }) {
            Text(caption(status))
                .font(TrackRowStyle.subtitleFont)
                .foregroundStyle(isProblem(status) ? Color.red : Color.secondary)
                .lineLimit(2)
                .monospacedDigit()
        } trailing: {
            switch status {
            case .active(let state):
                StopRing(state: state) { lists.stopSaving(pending) }
            case .failed, .stopped:
                Button("Повторить") {
                    Task { await lists.retry(pending) }
                }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.borderless)
                .padding(.trailing, 11)
            case .done:
                EmptyView()
            }
        }
        .accessibilityHint("Слушать")
        .contextMenu {
            CandidateMenuItems(candidate: candidate)
            Divider()
            AltSourceMenuItem(subject: .pending(pending))
        }
    }

    private func caption(_ status: SaveStatus) -> String {
        let artist = pending.artistName ?? "Неизвестный исполнитель"
        switch status {
        case .active(let state): return "\(artist) · \(Formatting.stage(state))"
        case .failed(let reason): return reason
        case .stopped: return "\(artist) · остановлено"
        case .done: return "\(artist) · сохранено"
        }
    }

    private func isProblem(_ status: SaveStatus) -> Bool {
        if case .failed = status { true } else { false }
    }
}

/// Коллаж (решение 7): четыре обложки сеткой 2×2 или одна целиком; обложек нет — нота.
/// Своя обложка плейлиста (`custom`, план 19) заменяет коллаж целиком.
struct CollageView: View {
    let covers: [ListCover]
    var custom: Artwork?
    var cornerRadius: CGFloat = 12

    var body: some View {
        Group {
            if let custom {
                ArtworkSquare(artwork: custom, cornerRadius: 0)
            } else if covers.count == 4 {
                Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow {
                        tile(covers[0])
                        tile(covers[1])
                    }
                    GridRow {
                        tile(covers[2])
                        tile(covers[3])
                    }
                }
            } else {
                tile(covers.first)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }

    private func tile(_ cover: ListCover?) -> some View {
        ArtworkSquare(artwork: cover.map { Artwork($0) }, cornerRadius: 0)
    }
}

extension Artwork {
    /// Обложка строки списка: файл библиотеки или картинка из поиска.
    init(_ cover: ListCover) {
        switch cover {
        case .library(let sha256): self = .library(sha256: sha256)
        case .remote(let url): self = .remote(url)
        }
    }
}

extension LibraryLists {
    /// Своя обложка плейлиста для вида; nil — коллаж.
    func customArtwork(_ playlistID: String) -> Artwork? {
        customCovers[playlistID].map { .playlist(id: playlistID, revision: $0) }
    }
}

/// Кэш отфильтрованного и отсортированного снимка `ListScreen`: повторные перерисовки экрана не пересортируют
/// весь список на главном потоке.
@MainActor
private final class ListSnapshotCache {
    struct Snapshot {
        let shown: [ListedTrack]
        let saved: [LibraryTrack]
        let savedIndex: [String: Int]
        let hasMix: Bool
    }

    private struct Key: Equatable {
        let items: [ListedTrack]
        let choice: SortChoice<ListSortKey>
        let filters: Set<ListFilter>
        let searching: Bool
        let foundOrder: [String]?
    }

    private var lastKey: Key?
    private var lastSnapshot: Snapshot?

    func resolve(items: [ListedTrack], choice: SortChoice<ListSortKey>, filters: Set<ListFilter>,
                 searching: Bool, foundOrder: [String]?,
                 narrow: ([ListedTrack]) -> [ListedTrack]) -> Snapshot {
        let key = Key(items: items, choice: choice, filters: filters, searching: searching, foundOrder: foundOrder)
        if key == lastKey, let lastSnapshot { return lastSnapshot }
        let filtered = LibrarySorting.filter(items, filters)
        let shown: [ListedTrack]
        if searching, foundOrder != nil {
            shown = narrow(filtered)
        } else {
            shown = LibrarySorting.items(filtered, by: choice)
        }
        let saved = shown.compactMap(\.savedTrack)
        var savedIndex: [String: Int] = [:]
        savedIndex.reserveCapacity(saved.count)
        for (i, track) in saved.enumerated() {
            if savedIndex[track.id] == nil { savedIndex[track.id] = i }
        }
        let snapshot = Snapshot(shown: shown, saved: saved, savedIndex: savedIndex,
                                hasMix: LibrarySorting.mixes(items))
        lastKey = key
        lastSnapshot = snapshot
        return snapshot
    }
}
