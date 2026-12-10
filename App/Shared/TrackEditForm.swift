import SwiftUI
import Library
import Presentation

/// «Информация» → «Изменить»: название, исполнители (первый — «Исполнитель», дальше — «При участии»), альбом, год.
/// Под полем исполнителя — подсказки: библиотека сразу, каталоги источников после паузы ввода (с фото и подписью
/// источника); выбранная связывает строку с исполнителем. Под полем альбома — альбомы библиотеки, сначала
/// выбранного исполнителя (считаются вне главного потока). Пустой «Год» — год альбома, он виден подсказкой в поле.
/// Подсказки остаются, когда клавиатура убрана, и уходят с выбором или другим полем.
struct TrackEditForm: View {
    @Bindable var model: TrackEditModel
    let suggestions: ArtistSuggestions
    let albums: AlbumSuggestions
    @FocusState private var focus: Field?
    /// Строка исполнителя, под которой подсказки.
    @State private var suggestingFor: UUID?
    @State private var suggestingAlbum = false

    enum Field: Hashable {
        case title, artist(UUID), album, year
    }

    var body: some View {
        Form {
            Section {
                TextField("Название", text: $model.title)
                    .focused($focus, equals: .title)
                    .submitLabel(.next)
            } header: {
                Text("Название")
            } footer: {
                problem(model.titleProblem)
            }

            Section {
                ForEach(Array(model.artists.enumerated()), id: \.element.id) { index, field in
                    artistRow(field, first: index == 0, renameNote: model.renameNote(at: index))
                    if suggestingFor == field.id {
                        artistSuggestions(for: field.id)
                    }
                }
                Button {
                    model.addArtist()
                    focus = model.artists.last.map { .artist($0.id) }
                } label: {
                    Label("Добавить исполнителя", systemImage: "plus.circle")
                }
            } header: {
                Text("Исполнители")
            } footer: {
                Text("Выберите подсказку — трек свяжется с этим исполнителем; свой текст тоже можно.")
            }

            Section {
                TextField("Альбом", text: $model.album)
                    .focused($focus, equals: .album)
                if suggestingAlbum {
                    albumSuggestions
                }
            } header: {
                Text("Альбом")
            } footer: {
                if model.albumID != nil {
                    Text("Альбом из библиотеки — трек ляжет в него.")
                }
            }

            Section {
                TextField(model.yearPlaceholder, text: $model.year)
                    .keyboardType(.numberPad)
                    .focused($focus, equals: .year)
            } header: {
                Text("Год")
            } footer: {
                problem(model.yearProblem)
            }

            if let failure = model.failure {
                Section {
                    Text(failure).foregroundStyle(.red)
                }
            }
        }
        .disabled(model.isWorking)
        .onChange(of: focus) { _, field in focusMoved(to: field) }
        .onChange(of: AlbumQuery(text: model.album, artists: model.artistNames, linked: model.albumID)) { _, query in
            if suggestingAlbum { suggestAlbums(query) }
        }
        .onSubmit {
            if focus == .title { focus = model.artists.first.map { .artist($0.id) } }
        }
        #if DEBUG
        .task { demoType() }
        #endif
    }

    #if DEBUG
    /// `-NDemoEdit <текст>`: текст в первом поле исполнителя и подсказки под ним (скриншот без жестов).
    private func demoType() {
        guard let query = DemoEdit.shared.takeQuery(), let first = model.artists.first else { return }
        model.setArtistText(query, at: 0)
        suggestingFor = first.id
        suggestions.type(query)
    }
    #endif

    // MARK: - Исполнители

    private func artistRow(_ field: TrackEditModel.ArtistField, first: Bool, renameNote: String?) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                TextField(first ? "Исполнитель" : "При участии", text: artistText(field.id))
                    .focused($focus, equals: .artist(field.id))
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                if let caption = field.caption {
                    Label(caption, systemImage: "link")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let renameNote {
                    // «Сохранить» переименует исполнителя у всех его треков — видно заранее.
                    Label(renameNote, systemImage: "character.cursor.ibeam")
                        .font(.caption)
                        .foregroundStyle(.tint)
                }
            }
            if model.artists.count > 1 || !field.text.isEmpty {
                Button {
                    remove(field.id)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(model.artists.count > 1 ? "Убрать исполнителя" : "Очистить")
            }
        }
    }

    private func artistText(_ id: UUID) -> Binding<String> {
        Binding(
            get: { model.artists.first { $0.id == id }?.text ?? "" },
            set: { text in
                guard let index = model.artists.firstIndex(where: { $0.id == id }) else { return }
                model.setArtistText(text, at: index)
                suggestingFor = id
                suggestions.type(text)
            })
    }

    @ViewBuilder
    private func artistSuggestions(for id: UUID) -> some View {
        ForEach(suggestions.items) { suggestion in
            Button {
                pick(suggestion, for: id)
            } label: {
                ArtistSuggestionRow(suggestion: suggestion)
            }
            .buttonStyle(.plain)
        }
        if suggestions.isSearchingCatalog {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Ищу в каталогах…")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        } else if let note = suggestions.note {
            Text(note)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func pick(_ suggestion: ArtistSuggestion, for id: UUID) {
        guard let index = model.artists.firstIndex(where: { $0.id == id }) else { return }
        model.pick(suggestion, at: index)
        suggestingFor = nil
        suggestions.clear()
        focus = nil
    }

    private func remove(_ id: UUID) {
        guard let index = model.artists.firstIndex(where: { $0.id == id }) else { return }
        if suggestingFor == id {
            suggestingFor = nil
            suggestions.clear()
        }
        model.removeArtist(at: index)
    }

    // MARK: - Альбом

    /// Что спрашивать у подсказок альбомов: текст поля, исполнители формы, связанный альбом.
    private struct AlbumQuery: Equatable {
        let text: String
        let artists: [String]
        let linked: String?
    }

    private func suggestAlbums(_ query: AlbumQuery) {
        albums.update(query.text, artists: query.artists, excluding: query.linked)
    }

    @ViewBuilder
    private var albumSuggestions: some View {
        ForEach(albums.items) { album in
            Button {
                model.pickAlbum(album)
                suggestingAlbum = false
                albums.clear()
                focus = nil
            } label: {
                AlbumSuggestionRow(album: album)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: -

    private func focusMoved(to field: Field?) {
        switch field {
        case .artist(let id)?:
            suggestingAlbum = false
            albums.clear()
            if suggestingFor != id {
                suggestingFor = id
                suggestions.type(model.artists.first { $0.id == id }?.text ?? "")
            }
        case .album?:
            suggestingFor = nil
            suggestions.clear()
            suggestingAlbum = true
            suggestAlbums(AlbumQuery(text: model.album, artists: model.artistNames, linked: model.albumID))
        case .title?, .year?:
            suggestingFor = nil
            suggestions.clear()
            suggestingAlbum = false
            albums.clear()
        case nil:
            break                       // клавиатуру убрали — подсказки остаются, их можно выбрать
        }
    }

    @ViewBuilder
    private func problem(_ text: String?) -> some View {
        if let text {
            Text(text).foregroundStyle(.red)
        }
    }
}

/// Подсказка исполнителя: фото (обложка из библиотеки или картинка каталога), имя, откуда он.
private struct ArtistSuggestionRow: View {
    let suggestion: ArtistSuggestion

    var body: some View {
        HStack(spacing: 12) {
            let artwork = suggestion.coverSHA256.map { Artwork.library(sha256: $0) }
                ?? suggestion.pictureURL.map { Artwork.remote($0) }
            CoverImage(artwork: artwork, size: 36, cornerRadius: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(suggestion.name).lineLimit(1)
                Text(suggestion.caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if suggestion.browseID != nil {
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .foregroundStyle(.tint)
                    .accessibilityLabel("Есть страница исполнителя")
            }
        }
        .contentShape(Rectangle())
    }
}

/// Подсказка альбома библиотеки: обложка, название, исполнитель и год.
private struct AlbumSuggestionRow: View {
    let album: LibraryAlbum

    var body: some View {
        HStack(spacing: 12) {
            CoverImage(sha256: album.coverSHA256, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title).lineLimit(1)
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private var caption: String {
        var parts = ["В библиотеке"]
        if let artist = album.artistName, !artist.isEmpty { parts.append(artist) }
        if let year = album.year { parts.append(String(year)) }
        parts.append(Formatting.trackCount(album.trackCount))
        return parts.joined(separator: " · ")
    }
}
