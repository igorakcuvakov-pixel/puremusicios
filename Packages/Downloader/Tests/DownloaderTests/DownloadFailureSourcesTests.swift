import Foundation
import Testing
import Core
import Library
import Sourcing
@testable import Downloader

struct DownloadFailureSourcesTests {
    @Test func accessErrorsMapToFailReasons() {
        #expect(DownloadFailure(SourceAccessError.downloadNotAllowed(.jamendo)) == .downloadNotAllowed)
        #expect(DownloadFailure(SourceAccessError.gone(.archive)) == .sourceUnavailable)
        #expect(DownloadFailure(SourceAccessError.blocked(.bandcamp)) == .sourceUnavailable)
        #expect(DownloadFailure(SourceAccessError.unreachable(.archive)) == .network)
        #expect(DownloadFailure(SourceAccessError.noUsableAudio(.archive)) == .unsupportedCodec)
        #expect(DownloadFailure(SourceAccessError.allDisabled) == .sourcesDisabled)
        #expect(DownloadFailure(SourceAccessError.disabled(.youtube)) == .sourcesDisabled)
        #expect(DownloadFailure(SourceAccessError.notConfigured(.jamendo)) == .sourcesDisabled)
    }

    @Test func http403MeansProtectionOnlyAtYouTube() {
        #expect(DownloadFailure(FetchError.http(403), provider: .youtube) == .youtubeExtraction)
        #expect(DownloadFailure(FetchError.http(403), provider: .archive) == .sourceUnavailable)
        #expect(DownloadFailure(FetchError.http(404), provider: .jamendo) == .sourceUnavailable)
        #expect(DownloadFailure(FetchError.http(503), provider: .archive) == .network)
    }

    @Test func messagesNameTheSource() {
        #expect(DownloadFailure.network.messageRU(provider: .youtube) == "YouTube не отвечает — проверь сеть или VPN")
        #expect(DownloadFailure.network.messageRU(provider: .archive) == "Internet Archive не отвечает — проверь сеть")
        #expect(DownloadFailure.sourceUnavailable.messageRU(provider: .jamendo) == "Jamendo не отдал файл — попробуй позже")
        #expect(DownloadFailure.downloadNotAllowed.messageRU(provider: .jamendo)
                == "Автор запретил скачивание — можно только слушать")
        #expect(DownloadFailure.corruptSource.messageRU(provider: .fileImport) == "Файл не читается — он повреждён или недоступен")
        #expect(DownloadFailure.noSpace.messageRU(provider: .archive) == "Не хватает места на iPhone")
        #expect(DownloadFailure.sourceUnavailable.rawValue == "source_unavailable")
    }

    @Test func coverSourceByHost() {
        #expect(CoverSource.forThumbnail(URL(string: "https://lh3.googleusercontent.com/x=w544-h544")!) == .youtubeFrame)
        #expect(CoverSource.forThumbnail(URL(string: "https://i.ytimg.com/vi/x/hqdefault.jpg")!) == .youtubeFrame)
        #expect(CoverSource.forThumbnail(URL(string: "https://archive.org/services/img/AMSP")!) == .archive)
        #expect(CoverSource.forThumbnail(URL(string: "https://f4.bcbits.com/img/a1_10.jpg")!) == .bandcamp)
        #expect(CoverSource.forThumbnail(URL(string: "https://usercontent.jamendo.com?type=album&id=1")!) == .jamendo)
        #expect(CoverSource.forThumbnail(URL(string: "https://example.com/a.jpg")!) == .web)
        #expect(CoverSource.archive.rawValue == "archive")
    }

    @Test func networkErrorsAreLoggedWithoutTheURL() async throws {
        let secret = URL(string: "https://prod-1.storage.jamendo.com/download/track/1/flac/?from=app-SECRETKEY")!
        let error = URLError(.networkConnectionLost, userInfo: [NSURLErrorFailingURLErrorKey: secret,
                                                               NSURLErrorFailingURLStringErrorKey: secret.absoluteString])
        let (queue, store) = try makeQueue(raw: Data(), source: ProviderSource(provider: .jamendo, error: error))
        let candidate = Candidate(provider: .jamendo, providerID: "1", title: "Song", artist: "X", album: nil,
                                  durationSeconds: 10, thumbnailURL: nil)
        #expect(await collect(await queue.save(candidate)).last == .failed(.network))
        let log = try String(contentsOf: DebugLog.fileURL(paths: store.paths), encoding: .utf8)
        #expect(log.contains("error=URLError \(URLError.Code.networkConnectionLost.rawValue)"))
        #expect(!log.contains("SECRETKEY"))
    }
}
