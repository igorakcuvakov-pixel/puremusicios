import Foundation
import Observation
import Core
import Library

/// «Информация» → «Изменить»: поля формы правки трека и что из них сохранить (`TrackIdentity`).
///
/// Исполнители — строки по одному: первая — «Исполнитель», дальше — «При участии». Выбранная подсказка связывает строку
/// с исполнителем (имя и канал YouTube Music); правка текста связь снимает. Свободный текст, который ровно имя
/// исполнителя библиотеки, становится им — двойника в «Исполнителях» не будет; написан иначе только регистром или «ё»
/// («KINO» → «Kino») — исполнитель переименовывается во всей библиотеке (`respelling`). Не тронутые исполнители
/// сохраняются как были (строка «A feat. B» остаётся строкой). Альбом — тот, где трек, пока название то же; другой
/// альбом библиотеки из подсказки (трек ложится именно в него) или новый текст. Пустой «Год» — год альбома.
@MainActor
@Observable
public final class TrackEditModel {
    public struct ArtistField: Identifiable, Equatable, Sendable {
        public let id: UUID
        public var text: String
        /// С кем связана строка (выбранная подсказка или исходный исполнитель трека); правили текст — nil.
        public var linked: ArtistCredit?
        /// Подпись связи: «В библиотеке · 12 треков», «YouTube Music».
        public var caption: String?

        public init(text: String, linked: ArtistCredit? = nil, caption: String? = nil, id: UUID = UUID()) {
            self.id = id
            self.text = text
            self.linked = linked
            self.caption = caption
        }

        /// Что сравнивается для «есть изменения»: текст и связь.
        var essence: Essence { Essence(text: text.trimmingCharacters(in: .whitespacesAndNewlines), linked: linked) }

        struct Essence: Equatable {
            var text: String
            var linked: ArtistCredit?
        }
    }

    /// Что сохранить: поля, альбом библиотеки (album.id) и имена исполнителей с новым написанием
    /// (`LibraryStore.editTrack(id:to:albumID:respelling:)`).
    public struct Request: Equatable, Sendable {
        public var identity: TrackIdentity
        public var albumID: String?
        public var respelling: [String]

        public init(identity: TrackIdentity, albumID: String?, respelling: [String] = []) {
            self.identity = identity
            self.albumID = albumID
            self.respelling = respelling
        }
    }

    public struct Dependencies: Sendable {
        /// Сохранить поля.
        public var save: @Sendable (Request) async throws -> Void
        /// «Вернуть исходные данные».
        public var restore: @Sendable () async throws -> Void

        public init(save: @escaping @Sendable (Request) async throws -> Void,
                    restore: @escaping @Sendable () async throws -> Void) {
            self.save = save
            self.restore = restore
        }
    }

    /// Подпись под строкой исполнителя, пока «Сохранить» переименует исполнителя во всей библиотеке: «Переименует
    /// «Shaman» → «SHAMAN» во всей библиотеке · 30 треков»; nil — переименования нет (или индекс ещё строится).
    public func renameNote(at position: Int) -> String? {
        guard let index, artists.indices.contains(position) else { return nil }
        return Self.renameNote(for: artists[position], index: index)
    }

    static func renameNote(for field: ArtistField, index: ArtistSuggest.Index) -> String? {
        let text = field.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, field.linked?.name != text, let known = index.exact(text) else { return nil }
        let name = spelling(typed: text, library: known.name)
        guard name != known.name else { return nil }
        return "Переименует «\(known.name)» → «\(name)» во всей библиотеке · " + Formatting.trackCount(known.trackCount)
    }

    /// Альбом библиотеки, с которым связано поле «Альбом»: тот, где трек, или выбранный в подсказке.
    struct PickedAlbum: Equatable {
        var id: String
        var title: String
        var year: Int?
    }

    public let initial: TrackEditState
    public var title: String
    public private(set) var artists: [ArtistField]
    public var album: String {
        didSet { albumID = album == pickedAlbum?.title ? pickedAlbum?.id : nil }
    }
    /// Альбом библиотеки: тот, где трек (пока название то же), или выбранный в подсказке; nil — альбом по названию.
    public private(set) var albumID: String?
    public var year: String
    public private(set) var isWorking = false
    /// Почему не сохранилось или не вернулось.
    public private(set) var failure: String?

    /// Исполнители библиотеки в форме для поиска; nil — ещё строятся (вне главного потока).
    private var index: ArtistSuggest.Index?

    @ObservationIgnored private let initialFields: [ArtistField]
    @ObservationIgnored private var pickedAlbum: PickedAlbum?
    @ObservationIgnored private let indexTask: Task<ArtistSuggest.Index, Never>
    @ObservationIgnored private let deps: Dependencies

    /// artists — исполнители библиотеки: свободный текст, равный имени одного из них, становится им.
    public init(state: TrackEditState, artists library: [LibraryArtist], dependencies: Dependencies) {
        initial = state
        indexTask = Task.detached(priority: .userInitiated) { ArtistSuggest.Index(library) }
        deps = dependencies
        title = state.current.title
        let fields = ArtistCredit.choices(artist: state.current.artist, credits: state.current.artists).map { credit in
            ArtistField(text: credit.name, linked: credit,
                        caption: credit.browseID == nil ? nil : "Связан с YouTube Music")
        }
        initialFields = fields
        artists = fields.isEmpty ? [ArtistField(text: "")] : fields
        album = state.current.album ?? ""
        // Трек в своём альбоме: поле связано с ним — смена исполнителя не уводит трек в новый альбом.
        pickedAlbum = state.albumID.map { PickedAlbum(id: $0, title: state.current.album ?? "", year: state.albumYear) }
        albumID = state.albumID
        // Год альбома — подсказкой в пустом поле; в поле — только свой год трека.
        year = state.current.year.flatMap { $0 == state.albumYear ? nil : String($0) } ?? ""
        Task { [weak self] in await self?.loadIndex() }
    }

    /// Индекс исполнителей готов (подписи о переименовании появляются после этого).
    func loadIndex() async {
        if index == nil { index = await indexTask.value }
    }

    // MARK: - Исполнители

    public func setArtistText(_ text: String, at index: Int) {
        guard artists.indices.contains(index) else { return }
        artists[index].text = text
        if artists[index].linked?.name != text {
            artists[index].linked = nil
            artists[index].caption = nil
        }
    }

    /// Выбрана подсказка: строка — этот исполнитель.
    public func pick(_ suggestion: ArtistSuggestion, at index: Int) {
        guard artists.indices.contains(index) else { return }
        artists[index] = ArtistField(text: suggestion.name, linked: suggestion.credit, caption: suggestion.caption,
                                     id: artists[index].id)
    }

    /// «Добавить исполнителя» — пустая строка в конец.
    public func addArtist() {
        artists.append(ArtistField(text: ""))
    }

    /// Убрать строку; последняя оставшаяся — очищается.
    public func removeArtist(at index: Int) {
        guard artists.indices.contains(index) else { return }
        if artists.count == 1 {
            artists[0] = ArtistField(text: "", id: artists[0].id)
        } else {
            artists.remove(at: index)
        }
    }

    // MARK: - Альбом

    public func pickAlbum(_ album: LibraryAlbum) {
        pickedAlbum = PickedAlbum(id: album.id, title: album.title, year: album.year)
        self.album = album.title
    }

    /// Год альбома, в который ляжет трек; новый альбом (свой текст) — неизвестен.
    var albumYear: Int? { albumID == nil ? nil : pickedAlbum?.year }

    /// Подсказка в пустом поле «Год»: «1988 — год альбома».
    public var yearPlaceholder: String { albumYear.map { "\($0) — год альбома" } ?? "Год" }

    /// Исполнители формы, для подсказок альбомов.
    public var artistNames: [String] {
        artists.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    // MARK: - Сохранение

    /// Год из поля: пусто — нет (значит, год альбома); иначе число 1…9999; не число — nil (ошибка ввода).
    var yearValue: Int?? {
        let text = year.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .some(nil) }
        guard let value = Int(text), (1...9_999).contains(value) else { return nil }
        return .some(value)
    }

    /// Подсказка под полем «Год», если там не год.
    public var yearProblem: String? { yearValue == nil ? "Год — число, например 1988" : nil }

    public var titleProblem: String? {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Без названия нельзя" : nil
    }

    var artistsChanged: Bool {
        let now = artists.map(\.essence).filter { !$0.text.isEmpty }
        return now != initialFields.map(\.essence)
    }

    public var hasChanges: Bool {
        guard let year = yearValue else { return true }
        let current = initial.current
        return title.trimmingCharacters(in: .whitespacesAndNewlines) != current.title
            || artistsChanged
            || album.trimmingCharacters(in: .whitespacesAndNewlines) != (current.album ?? "")
            || (year ?? albumYear) != current.year
            || (albumID != nil && albumID != initial.albumID)
    }

    public var canSave: Bool { hasChanges && titleProblem == nil && yearProblem == nil && !isWorking }

    /// Только регистр и «ё» — как ключ имени исполнителя в библиотеке (`artist.sort_name`).
    static func spellingKey(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    /// Каким написанием сохранить исполнителя библиотеки, если пользователь набрал его сам. Иначе, чем регистр и «ё»
    /// (другая диакритика), — написание библиотеки. Набрано целиком строчными, а в библиотеке — нет: это небрежный
    /// набор, регистр — библиотеки, а «ё»/«е» — как набрал пользователь (её ставят нарочно). Иначе — как набрано:
    /// заглавные набраны нарочно.
    static func spelling(typed: String, library: String) -> String {
        guard typed != library, spellingKey(typed) == spellingKey(library) else { return library }
        guard typed == typed.lowercased(), library != library.lowercased() else { return typed }
        let typedLetters = Array(typed)
        let libraryLetters = Array(library)
        guard typedLetters.count == libraryLetters.count else { return library }
        return String(zip(libraryLetters, typedLetters).map { mine, theirs -> Character in
            switch (mine, theirs) {
            case ("е", "ё"): "ё"
            case ("Е", "ё"): "Ё"
            case ("ё", "е"): "е"
            case ("Ё", "е"): "Е"
            default: mine
            }
        })
    }

    /// Что сохранить. Исполнители не тронуты — как были; иначе по строкам: связанная — её исполнитель; свободный
    /// текст — исполнитель библиотеки с тем же именем (`spelling`: новое написание — переименование во всей
    /// библиотеке) или новый. Канал — как был у этой строки трека; новая строка — канал исполнителя библиотеки.
    /// Пустой год — год альбома.
    func request(resolving index: ArtistSuggest.Index) -> Request {
        let current = initial.current
        var artist = current.artist
        var credits = current.artists
        var respelling: [String] = []
        if artistsChanged {
            credits = artists.compactMap { field in
                let text = field.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                if let linked = field.linked, linked.name == text { return linked }
                guard let known = index.exact(text) else { return ArtistCredit(name: text) }
                let name = Self.spelling(typed: text, library: known.name)
                if name != known.name { respelling.append(name) }
                if let own = initialFields.first(where: { $0.id == field.id })?.linked,
                   Self.spellingKey(own.name) == Self.spellingKey(known.name) {
                    return ArtistCredit(name: name, browseID: own.browseID)
                }
                return ArtistCredit(name: name, browseID: known.browseID)
            }
            artist = credits.isEmpty ? nil : credits.map(\.name).joined(separator: ", ")
        }
        let year = (yearValue ?? current.year) ?? albumYear
        let identity = TrackIdentity(title: title, artist: artist, artists: credits, album: album, year: year).trimmed
        return Request(identity: identity, albumID: albumID, respelling: respelling)
    }

    /// Что сказал источник — подпись «Вернуть исходные данные»: «Группа крови» — Кино · альбом «Группа крови» · 1988.
    public static func sourceLine(_ identity: TrackIdentity) -> String {
        var parts = ["«\(identity.title)»" + (identity.artist.map { " — \($0)" } ?? "")]
        if let album = identity.album, !album.isEmpty { parts.append("альбом «\(album)»") }
        if let year = identity.year { parts.append(String(year)) }
        return parts.joined(separator: " · ")
    }

    /// «Сохранить»: true — сохранено (лист возвращается к просмотру).
    public func save() async -> Bool {
        guard canSave else { return false }
        isWorking = true
        failure = nil
        defer { isWorking = false }
        let index = await indexTask.value
        do {
            try await deps.save(request(resolving: index))
            return true
        } catch {
            failure = ErrorText.describe(error, failed: "Не сохранилось")
            return false
        }
    }

    /// «Вернуть исходные данные»: true — вернулось.
    public func restoreSource() async -> Bool {
        guard !isWorking else { return false }
        isWorking = true
        failure = nil
        defer { isWorking = false }
        do {
            try await deps.restore()
            return true
        } catch {
            failure = ErrorText.describe(error, failed: "Не вернулось")
            return false
        }
    }
}
