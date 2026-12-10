import SwiftUI
import Library
import Presentation

/// Что открыто из меню трека: лист «Информация», лист «Добавить в плейлист…» или подтверждение удаления. Своё у каждого места, где есть меню
/// («Моё» и «Сейчас играет»): лист «Сейчас играет» не должен показывать то, что выбрано под ним.
@MainActor @Observable
final class TrackMenuState {
    var info: LibraryTrack?
    var deleting: LibraryTrack?
    /// Лист «Добавить в плейлист…» (план 16).
    var adding: PlaylistPick?
    /// Шторка «Обложка» (план 04).
    var coverPicking: LibraryTrack?
    /// Шторка «Сделать версию…» (план 24).
    var versioning: LibraryTrack?
    /// Лист «Скачать из другого источника…»: скачанный трек или ожидающая строка «Моё».
    var altSource: AltSubject?
}

/// Пункты меню трека библиотеки — одни и те же в «Моё» и в «Сейчас играет».
struct TrackMenuItems: View {
    let track: LibraryTrack
    /// «Играть следующим» / «В конец очереди»; на «Сейчас играет» для самого играющего трека — нет.
    var queues = true
    @Environment(AppModel.self) private var app
    @Environment(TrackMenuState.self) private var menu: TrackMenuState?

    var body: some View {
        if queues {
            QueueMenuItems(subject: .track(track))
        }
        if !track.isPodcast {
            RadioMenuItem(seed: .track(track))       // план 26: радио от подкаста не строится
        }
        Divider()
        LikeMenuItem(target: .track(track.id))
        AddToPlaylistMenuItem(target: .track(track.id), title: track.title)
        // План 28: «Поделиться» — ссылка, карточка, файл M4A.
        ShareMenuItem(track: track)
        Divider()
        Button {
            menu?.info = track
        } label: {
            Label("Информация", systemImage: "info.circle")
        }
        Button {
            menu?.coverPicking = track
        } label: {
            Label("Обложка…", systemImage: "photo")
        }
        Button {
            menu?.versioning = track
        } label: {
            Label("Сделать версию…", systemImage: "wand.and.stars")
        }
        if !track.isPodcast {
            AltSourceMenuItem(subject: .saved(track))
        }
        if let album = track.albumTitle, !album.isEmpty {
            Button {
                app.showAlbum(of: track)
            } label: {
                Label("Альбом «\(album)»", systemImage: "square.stack")
            }
        }
        ArtistMenuItems(artist: track.artistName, credits: track.artists)
        Divider()
        PodcastMenuItems(track: track)               // план 26: свой блок — вид записи и «прослушано»
        Divider()
        Button(role: .destructive) {
            menu?.deleting = track
        } label: {
            Label("Удалить из библиотеки", systemImage: "trash")
        }
    }
}

/// «Скачать из другого источника…»: тот же трек у других источников (например, без цензуры вместо версии Яндекса).
/// Его показывает место меню (`.trackMenu()`); без места пункта нет.
struct AltSourceMenuItem: View {
    let subject: AltSubject
    @Environment(TrackMenuState.self) private var menu: TrackMenuState?

    var body: some View {
        if let menu {
            Button {
                menu.altSource = subject
            } label: {
                Label("Скачать из другого источника…", systemImage: "arrow.triangle.2.circlepath")
            }
        }
    }
}

/// «⋯» в строке трека библиотеки.
struct TrackMenuButton: View {
    let track: LibraryTrack

    var body: some View {
        RowMenuButton {
            TrackMenuItems(track: track)
        }
    }
}

extension View {
    /// Место, где живёт меню трека: лист «Информация» и подтверждение удаления.
    func trackMenu() -> some View {
        modifier(TrackMenuHost())
            .shareHost()
    }
}

private struct TrackMenuHost: ViewModifier {
    @State private var menu = TrackMenuState()
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        @Bindable var menu = menu
        content
            .environment(menu)
            .sheet(item: $menu.info) { track in
                TrackInfoSheet(track: track)
            }
            .sheet(item: $menu.adding) { pick in
                AddToPlaylistSheet(pick: pick)
            }
            .sheet(item: $menu.coverPicking) { track in
                CoverPickerSheet(track: track)
            }
            .sheet(item: $menu.versioning) { track in
                TrackVersionSheet(track: track)
            }
            .sheet(item: $menu.altSource) { subject in
                AltSourceSheet(subject: subject)
            }
            .confirmationDialog(menu.deleting.map { "Удалить «\($0.title)» из библиотеки?" } ?? "",
                                isPresented: Binding(get: { menu.deleting != nil },
                                                     set: { if !$0 { menu.deleting = nil } }),
                                titleVisibility: .visible,
                                presenting: menu.deleting) { track in
                Button("Удалить", role: .destructive) {
                    app.delete(trackID: track.id)
                }
                Button("Отмена", role: .cancel) {}
            } message: { track in
                // Удалённый трек пропадает и из списков (строки playlist_item удаляет deleteTrack).
                Text(app.lists.isListed(trackID: track.id)
                     ? "Файл удалится с iPhone, трек пропадёт из «Мне нравится» и плейлистов. Скачать снова можно в «Поиске»."
                     : "Файл удалится с iPhone. Скачать снова можно в «Поиске».")
            }
    }
}

/// «Информация»: всё о треке из библиотеки — название, исполнитель, альбом, длительность, источник, файл, громкость.
/// «Изменить» — правка руками (`TrackEditForm`): она переживает обновления от источников; «Вернуть исходные данные»
/// снимает её.
struct TrackInfoSheet: View {
    let track: LibraryTrack
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [TrackInfoRow]?
    @State private var failure: String?
    /// Что у трека и что сказал источник; nil — править нельзя (трек ещё ждёт загрузки).
    @State private var editState: TrackEditState?
    @State private var editing: Editing?
    @State private var confirmsRestore = false
    @State private var restoreFailure: String?
    @State private var detent: PresentationDetent = .medium
    /// Растёт после сохранения и возврата: сведения перечитываются.
    @State private var revision = 0

    /// Открытая форма правки.
    struct Editing {
        let model: TrackEditModel
        let suggestions: ArtistSuggestions
        let albums: AlbumSuggestions
    }

    /// Строка библиотеки как сейчас: после правки шапка показывает новое.
    private var shown: LibraryTrack {
        app.libraryTracks.first { $0.id == track.id } ?? track
    }

    var body: some View {
        NavigationStack {
            Group {
                if let editing {
                    TrackEditForm(model: editing.model, suggestions: editing.suggestions, albums: editing.albums)
                } else {
                    details
                }
            }
            .navigationTitle(editing == nil ? "Информация" : "Изменить")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if let editing {
                        Button("Отмена") { stopEditing() }
                            .disabled(editing.model.isWorking)
                    } else if editState != nil {
                        Button("Изменить") { Task { await startEditing() } }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if let editing {
                        Button("Сохранить") { Task { await save(editing.model) } }
                            .disabled(!editing.model.canSave)
                    } else {
                        Button("Готово") { dismiss() }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .interactiveDismissDisabled(editing?.model.hasChanges == true)
        .task(id: Reload(id: track.id, revision: revision)) { await load() }
        .confirmationDialog("Вернуть исходные данные?", isPresented: $confirmsRestore, titleVisibility: .visible) {
            Button("Вернуть", role: .destructive) { Task { await restore() } }
            Button("Отмена", role: .cancel) {}
        } message: {
            if let source = editState?.source {
                Text("Правка уйдёт, у трека снова будет как у источника: \(TrackEditModel.sourceLine(source)).")
            }
        }
    }

    private var details: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    CoverImage(sha256: shown.coverSHA256, size: 64)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(shown.title).font(.headline).lineLimit(2)
                        Text(shown.artistName ?? "Неизвестный исполнитель")
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        if editState?.isEdited == true {
                            Label("Изменено вручную", systemImage: "pencil")
                                .font(.caption)
                                .foregroundStyle(.tint)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            if let rows {
                Section {
                    ForEach(rows) { row in
                        LabeledContent(row.title) {
                            Text(row.value)
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                        }
                    }
                }
            } else if let failure {
                Text(failure).foregroundStyle(.red)
            } else {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .listRowBackground(Color.clear)
            }
            if let source = editState?.source {
                Section {
                    Button("Вернуть исходные данные", role: .destructive) { confirmsRestore = true }
                } footer: {
                    if let restoreFailure {
                        Text(restoreFailure).foregroundStyle(.red)
                    } else {
                        Text("У источника: \(TrackEditModel.sourceLine(source))")
                    }
                }
            }
        }
    }

    private struct Reload: Hashable {
        let id: String
        let revision: Int
    }

    private func load() async {
        do {
            if let details = try await app.trackDetails(id: track.id) {
                rows = TrackInfo.rows(details)
                failure = nil
            } else {
                rows = nil
                failure = "Этого трека уже нет в библиотеке"
            }
            editState = try await app.trackEditState(id: track.id)
        } catch {
            failure = ErrorText.describe(error, failed: "Сведения не прочитались")
        }
        #if DEBUG
        if DemoEdit.shared.query != nil, editing == nil { await startEditing() }
        #endif
    }

    /// «Изменить»: свежие данные трека; индексы подсказок строятся вне главного потока.
    private func startEditing() async {
        do {
            guard let state = try await app.trackEditState(id: track.id) else { return }
            editState = state
            editing = Editing(model: app.trackEditModel(state: state), suggestions: app.artistSuggestions(),
                              albums: AlbumSuggestions(albums: app.albums))
            detent = .large
        } catch {
            failure = ErrorText.describe(error, failed: "Правка не открылась")
        }
    }

    private func stopEditing() {
        editing?.suggestions.clear()
        editing?.albums.clear()
        editing = nil
    }

    private func save(_ model: TrackEditModel) async {
        guard await model.save() else { return }
        stopEditing()
        restoreFailure = nil
        revision += 1
    }

    private func restore() async {
        do {
            try await app.restoreTrackSource(id: track.id)
            restoreFailure = nil
            revision += 1
        } catch {
            restoreFailure = ErrorText.describe(error, failed: "Не вернулось")
        }
    }
}
