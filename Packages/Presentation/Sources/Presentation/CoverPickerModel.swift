import Foundation
import Observation
import Core
import Library
import Recognizer

/// Шторка «Обложка» (план 04, макет covers.html, карточка 2): варианты из iTunes, Deezer и Cover Art Archive,
/// своя картинка (веб-поиск, Фото, Файлы — после обрезки), переключатель «только трек / весь альбом».
/// Сеть, CoverStore и библиотека — через закрытия.
@MainActor @Observable
public final class CoverPickerModel {
    public enum Status: Equatable, Sendable {
        case idle
        case loading
        case applying
        case failed(String)
    }

    public struct Dependencies: Sendable {
        /// Варианты: артист, альбом, название.
        public var options: @Sendable (String?, String?, String?) async -> CoverLookup
        public var download: @Sendable (URL) async throws -> Data
        public var ingest: @Sendable (Data, CoverSource) async throws -> CoverRecord
        public var setCover: @Sendable (CoverRecord, CoverScope) async throws -> Void

        public init(options: @escaping @Sendable (String?, String?, String?) async -> CoverLookup,
                    download: @escaping @Sendable (URL) async throws -> Data,
                    ingest: @escaping @Sendable (Data, CoverSource) async throws -> CoverRecord,
                    setCover: @escaping @Sendable (CoverRecord, CoverScope) async throws -> Void) {
            self.options = options
            self.download = download
            self.ingest = ingest
            self.setCover = setCover
        }
    }

    public let track: LibraryTrack
    public private(set) var options: [CoverOption] = []
    /// «Не нашлось: нет сети», «Не нашлось вариантов».
    public private(set) var note: String?
    public private(set) var status: Status = .idle
    /// Обложка поставлена — шторку можно закрыть.
    public private(set) var isDone = false
    /// «Весь альбом»: обложка у альбома, у его треков своих больше нет.
    public var wholeAlbum = false

    @ObservationIgnored private let deps: Dependencies

    public init(track: LibraryTrack, dependencies: Dependencies) {
        self.track = track
        deps = dependencies
    }

    /// Переключатель «только трек / весь альбом» — только у трека в альбоме.
    public var canChooseAlbum: Bool { track.albumID != nil }

    public var scope: CoverScope {
        if wholeAlbum, let album = track.albumID { return .album(album) }
        return .track(track.id)
    }

    /// Запрос для Google и Яндекс Картинок: «исполнитель альбом», без альбома — «исполнитель название».
    public var searchQuery: String {
        [track.artistName, track.albumTitle ?? track.title].compactMap { $0 }.joined(separator: " ")
    }

    public func load() async {
        status = .loading
        let found = await deps.options(track.artistName, track.albumTitle, track.title)
        options = found.options
        note = found.failureNote ?? (found.options.isEmpty ? "Не нашлось вариантов" : nil)
        if status == .loading { status = .idle }
    }

    /// Вариант из каталога: скачать большую картинку и поставить. Сбой — прежняя обложка остаётся.
    public func choose(_ option: CoverOption) async {
        guard status != .applying else { return }
        status = .applying
        do {
            let data = try await deps.download(option.fullURL)
            await apply(data: data, source: option.source)
        } catch {
            status = .failed("Не удалось скачать обложку: \(MetadataLookup.describe(error))")
        }
    }

    /// Своя картинка (уже обрезанная до квадрата) или скачанная: в CoverStore и в библиотеку.
    public func apply(data: Data, source: CoverSource) async {
        status = .applying
        do {
            let record = try await deps.ingest(data, source)
            try await deps.setCover(record, scope)
            status = .idle
            isDone = true
        } catch CoverError.unreadable {
            status = .failed("Картинка не читается")
        } catch {
            status = .failed(ErrorText.describe(error, failed: "Обложка не поставилась"))
        }
    }
}
