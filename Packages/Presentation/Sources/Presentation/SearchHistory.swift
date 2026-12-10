import Foundation
import Observation
import Core
import Sourcing

/// История выбранных в поиске треков — отдельно для онлайн-поиска («Поиск») и поиска по библиотеке («Моё»).
/// Попадают только треки, с которыми пользователь реально взаимодействовал (открыл/послушал, скачал или лайкнул)
/// на экране поиска. Новые сверху, без дублей, хранятся на диске (`search-history.json`).
@MainActor
@Observable
public final class SearchHistory {
    public private(set) var online: [Candidate] = []
    public private(set) var libraryTrackIDs: [String] = []

    @ObservationIgnored private let file: URL?
    @ObservationIgnored private let limit: Int
    @ObservationIgnored private let io = DispatchQueue(label: "com.illaitar.plastinka.search-history", qos: .utility)

    public init(file: URL? = nil, limit: Int = 30) {
        self.file = file
        self.limit = max(1, limit)
        if let file, let data = try? Data(contentsOf: file),
           let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            self.online = Array(stored.online.compactMap { $0.candidate }.prefix(self.limit))
            self.libraryTrackIDs = Array(stored.libraryTrackIDs.prefix(self.limit))
        }
    }

    public func recordOnline(_ candidate: Candidate) {
        online.removeAll { $0.id == candidate.id }
        online.insert(candidate, at: 0)
        if online.count > limit { online.removeLast(online.count - limit) }
        persist()
    }

    public func removeOnline(id: String) {
        let before = online.count
        online.removeAll { $0.id == id }
        if online.count != before { persist() }
    }

    public func clearOnline() {
        guard !online.isEmpty else { return }
        online.removeAll()
        persist()
    }

    public func recordLibrary(trackID: String) {
        guard !trackID.isEmpty else { return }
        libraryTrackIDs.removeAll { $0 == trackID }
        libraryTrackIDs.insert(trackID, at: 0)
        if libraryTrackIDs.count > limit { libraryTrackIDs.removeLast(libraryTrackIDs.count - limit) }
        persist()
    }

    public func removeLibrary(trackID: String) {
        let before = libraryTrackIDs.count
        libraryTrackIDs.removeAll { $0 == trackID }
        if libraryTrackIDs.count != before { persist() }
    }

    public func clearLibrary() {
        guard !libraryTrackIDs.isEmpty else { return }
        libraryTrackIDs.removeAll()
        persist()
    }

    /// Дождаться завершения фоновой записи (для тестов).
    public func flushForTesting() async {
        await withCheckedContinuation { cont in
            io.async { cont.resume() }
        }
    }

    private func persist() {
        guard let file else { return }
        let snapshot = Stored(online: online.map(StoredCandidate.init), libraryTrackIDs: libraryTrackIDs)
        io.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            let dir = file.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    private struct Stored: Codable, Sendable {
        let online: [StoredCandidate]
        let libraryTrackIDs: [String]
    }

    private struct StoredArtist: Codable, Sendable {
        let name: String
        let browseID: String?

        init(_ credit: ArtistCredit) {
            self.name = credit.name
            self.browseID = credit.browseID
        }

        var credit: ArtistCredit { ArtistCredit(name: name, browseID: browseID) }
    }

    private struct StoredCandidate: Codable, Sendable {
        let provider: String
        let providerID: String
        let title: String
        let artist: String?
        let album: String?
        let durationSeconds: Int?
        let thumbnailURL: URL?
        let albumBrowseID: String?
        let artists: [StoredArtist]
        let contentMark: String?

        init(_ c: Candidate) {
            self.provider = c.provider.rawValue
            self.providerID = c.providerID
            self.title = c.title
            self.artist = c.artist
            self.album = c.album
            self.durationSeconds = c.durationSeconds
            self.thumbnailURL = c.thumbnailURL
            self.albumBrowseID = c.albumBrowseID
            self.artists = c.artists.map(StoredArtist.init)
            self.contentMark = c.contentMark?.rawValue
        }

        var candidate: Candidate? {
            guard let prov = Provider(rawValue: provider) else { return nil }
            return Candidate(
                provider: prov,
                providerID: providerID,
                title: title,
                artist: artist,
                album: album,
                durationSeconds: durationSeconds,
                thumbnailURL: thumbnailURL,
                albumBrowseID: albumBrowseID,
                artists: artists.map(\.credit),
                contentMark: contentMark.flatMap(ContentMark.init(rawValue:))
            )
        }
    }
}
