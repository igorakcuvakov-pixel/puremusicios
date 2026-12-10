import Foundation
import Testing
@testable import Sourcing

@Suite("YouTubeResolver.classify")
struct YouTubeResolverClassifyTests {
    struct Wrapper: Error { let underlying: Error }

    @Test func plainURLErrorStaysURLError() {
        let result = YouTubeResolver.classify(URLError(.timedOut))
        #expect((result as? URLError)?.code == .timedOut)
    }

    @Test func urlErrorUnwrappedFromUnderlyingKey() {
        let wrapped = NSError(domain: "YouTubeKit", code: 1,
                              userInfo: [NSUnderlyingErrorKey: URLError(.notConnectedToInternet)])
        let result = YouTubeResolver.classify(wrapped)
        #expect((result as? URLError)?.code == .notConnectedToInternet)
    }

    @Test func cancellationPassesThrough() {
        #expect(YouTubeResolver.classify(CancellationError()) is CancellationError)
    }

    @Test func genuineFailureIsExtraction() {
        let result = YouTubeResolver.classify(DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "x")))
        guard case SourceError.youtubeExtraction(let detail) = result else {
            Issue.record("ждали youtubeExtraction, получили \(result)"); return
        }
        #expect(detail.contains("dataCorrupted"))
    }
}
