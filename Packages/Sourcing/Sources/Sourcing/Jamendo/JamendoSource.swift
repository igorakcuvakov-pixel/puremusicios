import Foundation
import Core

/// Итог проверки ключа в Настройках.
public enum JamendoKeyCheck: Equatable, Sendable {
    case works
    case rejected
    /// Почему не проверить. Текст на экране — `ErrorText.describe` (Настройки → «Источники», задача 9).
    case failed(SourceAccessError)
}

/// Jamendo со своим client_id пользователя (devportal.jamendo.com; учётку создаёт он сам). Без ключа источник
/// не участвует (`notConfigured`). Сохраняется только FLAC, разрешённый автором; без разрешения — только поток.
/// providerID — id трека.
public struct JamendoSource: OfferSource {
    public var provider: Provider { .jamendo }
    let clientID: @Sendable () -> String?
    let transport: HTTPTransport

    public init(clientID: @escaping @Sendable () -> String?, transport: @escaping HTTPTransport = HTTPGet.urlSession) {
        self.clientID = clientID
        self.transport = transport
    }

    public func searchOffers(_ query: String) async throws -> [SourceOffer] {
        let key = try requireKey()
        return try JamendoAPI.parse(try await get(JamendoAPI.searchURL(query, clientID: key))).map(Self.offer)
    }

    public func resolve(providerID: String) async throws -> ResolvedStream {
        let track = try await track(providerID)
        guard let url = track.flacDownload else { throw SourceAccessError.downloadNotAllowed(.jamendo) }
        // Длительность Jamendo — целые секунды: для проверки ±1 с грубо. Обрыв FLAC поймает проверка Packer.
        return ResolvedStream(url: url, source: SourceInfo(codec: .flac, container: .flac, kbps: 0, lossless: true,
                                                           sampleRate: 0),
                              formatID: "flac", contentLength: nil, durationSeconds: nil, fileExtension: "flac")
    }

    public func playableStream(providerID: String) async throws -> PlayableStream {
        let track = try await track(providerID)
        guard let audio = track.audio else { throw SourceAccessError.notStreamable(.jamendo) }
        return PlayableStream(url: audio, durationSeconds: track.duration.map(Double.init))
    }

    /// Ключ из Настроек: работает, не подошёл или не проверить (сеть, сбой Jamendo).
    public static func check(clientID: String, transport: @escaping HTTPTransport = HTTPGet.urlSession) async
        -> JamendoKeyCheck {
        let source = JamendoSource(clientID: { clientID }, transport: transport)
        do {
            _ = try JamendoAPI.parse(try await source.get(JamendoAPI.checkURL(clientID: clientID)))
            return .works
        } catch SourceAccessError.rejected {
            return .rejected
        } catch let error as SourceAccessError {
            return .failed(error)
        } catch {
            return .failed(.unreachable(.jamendo))
        }
    }

    static func offer(_ track: JamendoAPI.Track) -> SourceOffer {
        let candidate = Candidate(provider: .jamendo, providerID: track.id, title: track.name, artist: track.artist,
                                  album: track.album, durationSeconds: track.duration, thumbnailURL: track.image)
        return SourceOffer(candidate: candidate,
                           saveQuality: track.flacDownload == nil ? nil : SourceQuality(codec: .flac, kbps: 0, lossless: true),
                           streamQuality: track.audio == nil ? nil : SourceQuality(codec: .mp3, kbps: 0))
    }

    func track(_ id: String) async throws -> JamendoAPI.Track {
        let key = try requireKey()
        let tracks = try JamendoAPI.parse(try await get(JamendoAPI.trackURL(id: id, clientID: key)))
        guard let track = tracks.first(where: { $0.id == id }) else { throw SourceAccessError.gone(.jamendo) }
        return track
    }

    func requireKey() throws -> String {
        guard let key = clientID() else { throw SourceAccessError.notConfigured(.jamendo) }
        return key
    }

    /// URLError пересоздаётся без userInfo: в ссылке client_id, в журнал и ошибки он попасть не должен.
    func get(_ url: URL) async throws -> Data {
        do {
            return try await HTTPGet.data(url, provider: .jamendo, transport: transport)
        } catch let error as URLError {
            throw URLError(error.code)
        }
    }
}
