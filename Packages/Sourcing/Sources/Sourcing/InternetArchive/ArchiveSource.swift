import Foundation
import Synchronization
import Core

/// Internet Archive без ключа: advancedsearch → metadata → трек. Сохранение — FLAC, иначе MP3 с бо́льшим битрейтом;
/// прослушка — лучший MP3. providerID — «<identifier>/<имя файла для сохранения>».
public struct ArchiveSource: OfferSource {
    public var provider: Provider { .archive }
    /// Сколько элементов выдачи раскрывать (по запросу metadata на каждый).
    static let itemsToOpen = 5
    static let tracksPerItem = 3
    static let maxOffers = 10

    let transport: HTTPTransport
    let cache = ArchiveCache()

    public init(transport: @escaping HTTPTransport = HTTPGet.urlSession) {
        self.transport = transport
    }

    public func searchOffers(_ query: String) async throws -> [SourceOffer] {
        let attempts = ArchiveQuery.attempts(query)
        guard !attempts.isEmpty else { return [] }
        let transport = self.transport
        // Попытки параллельно; выдача по всем словам идёт раньше.
        let lists = try await withThrowingTaskGroup(of: (Int, [ArchiveQuery.Doc]).self) { group in
            for (index, clause) in attempts.enumerated() {
                group.addTask {
                    let data = try await HTTPGet.data(ArchiveQuery.searchURL(clause), provider: .archive, transport: transport)
                    return (index, try ArchiveQuery.parseDocs(data))
                }
            }
            var out = [[ArchiveQuery.Doc]](repeating: [], count: attempts.count)
            for try await (index, docs) in group { out[index] = docs }
            return out
        }
        var seen = Set<String>()
        let docs = Array(lists.joined().filter { $0.hasUsableAudio && seen.insert($0.identifier).inserted }
            .prefix(Self.itemsToOpen))
        // Элемент, чья metadata не пришла, просто пропускается: поиск уже ответил, остальные элементы годятся.
        let items = await withTaskGroup(of: (Int, ArchiveItem?).self) { group in
            for (index, doc) in docs.enumerated() {
                group.addTask { (index, try? await self.item(doc.identifier)) }
            }
            var out = [ArchiveItem?](repeating: nil, count: docs.count)
            for await (index, item) in group { out[index] = item }
            return out
        }
        let words = TrackMatcher.words(query)
        let offers = items.compactMap { $0 }.flatMap { Self.offers(in: $0, words: words) }
        return Array(offers.prefix(Self.maxOffers))
    }

    public func resolve(providerID: String) async throws -> ResolvedStream {
        let (identifier, track) = try await locate(providerID)
        let file = track.pack
        let info = SourceInfo(codec: file.codec, container: file.lossless ? .flac : .mp3, kbps: file.kbps,
                              lossless: file.lossless, sampleRate: 0)
        // contentLength nil: StreamFetcher режет на куски параметром googlevideo `range=`, Archive его не знает.
        return ResolvedStream(url: ArchiveQuery.downloadURL(identifier: identifier, file: file.name), source: info,
                              formatID: file.codec.rawValue, contentLength: nil,
                              durationSeconds: file.precise ? file.seconds : nil,
                              fileExtension: file.lossless ? "flac" : "mp3")
    }

    public func playableStream(providerID: String) async throws -> PlayableStream {
        let (identifier, track) = try await locate(providerID)
        guard let stream = track.stream else { throw SourceAccessError.notStreamable(.archive) }
        return PlayableStream(url: ArchiveQuery.downloadURL(identifier: identifier, file: stream.name),
                              durationSeconds: stream.seconds)
    }

    /// Треки элемента под запрос. Слова запроса, которых нет в названии и авторе элемента, должны найтись в названии
    /// трека (больше совпавших слов — раньше). Таких слов нет (запрос про сам элемент) — первые `tracksPerItem`.
    static func offers(in item: ArchiveItem, words: [String]) -> [SourceOffer] {
        let itemWords = TrackMatcher.words([item.title ?? "", item.creator ?? ""].joined(separator: " "))
        let rest = words.filter { word in !itemWords.contains { $0.hasPrefix(word) } }
        let picked: [ArchiveTrack]
        if rest.isEmpty {
            picked = Array(item.tracks.prefix(tracksPerItem))
        } else {
            let scored = item.tracks.enumerated().map { index, track in
                let titleWords = TrackMatcher.words(track.title)
                let score = rest.filter { word in titleWords.contains { $0.hasPrefix(word) } }.count
                return (track: track, score: score, index: index)
            }
            picked = scored.filter { $0.score > 0 }
                .sorted { ($0.score, -$0.index) > ($1.score, -$1.index) }
                .prefix(tracksPerItem)
                .map(\.track)
        }
        return picked.map { offer(item: item, track: $0) }
    }

    static func offer(item: ArchiveItem, track: ArchiveTrack) -> SourceOffer {
        let candidate = Candidate(provider: .archive, providerID: "\(item.identifier)/\(track.pack.name)",
                                  title: track.title, artist: track.artist, album: track.album,
                                  durationSeconds: track.durationSeconds,
                                  thumbnailURL: ArchiveQuery.thumbnailURL(item.identifier))
        return SourceOffer(candidate: candidate, saveQuality: track.pack.quality, streamQuality: track.stream?.quality)
    }

    /// providerID → элемент и трек, чей файл для сохранения — этот. Нет — gone.
    func locate(_ providerID: String) async throws -> (String, ArchiveTrack) {
        guard let slash = providerID.firstIndex(of: "/") else { throw SourceAccessError.gone(.archive) }
        let identifier = String(providerID[..<slash])
        let name = String(providerID[providerID.index(after: slash)...])
        guard !identifier.isEmpty, !name.isEmpty else { throw SourceAccessError.gone(.archive) }
        guard let track = try await item(identifier).tracks.first(where: { $0.pack.name == name }) else {
            throw SourceAccessError.gone(.archive)
        }
        return (identifier, track)
    }

    func item(_ identifier: String) async throws -> ArchiveItem {
        if let cached = cache.get(identifier) { return cached }
        let data = try await HTTPGet.data(ArchiveQuery.metadataURL(identifier), provider: .archive, transport: transport)
        let item = try ArchiveItem.parse(data, identifier: identifier)
        cache.put(item)
        return item
    }
}

/// Разобранные элементы: поиск, resolve и поток одного трека спрашивают metadata один раз.
final class ArchiveCache: Sendable {
    static let capacity = 64
    private let items = Mutex<[String: ArchiveItem]>([:])

    func get(_ identifier: String) -> ArchiveItem? { items.withLock { $0[identifier] } }

    func put(_ item: ArchiveItem) {
        items.withLock { cache in
            if cache.count >= Self.capacity { cache.removeAll() }
            cache[item.identifier] = item
        }
    }
}
