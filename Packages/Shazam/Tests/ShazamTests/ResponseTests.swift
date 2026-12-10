import Foundation
import Testing
@testable import Shazam

func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

@Suite struct ResponseTests {
    @Test func fullMatchIsParsed() throws {
        guard case .match(let m, _) = try ShazamResponse.parse(try fixture("match")) else {
            Issue.record("нет совпадения")
            return
        }
        #expect(m.title == "Never Gonna Give You Up")
        #expect(m.artist == "Rick Astley")
        #expect(m.album == "Whenever You Need Somebody")
        #expect(m.year == 1987)
        #expect(m.coverURL?.absoluteString == "https://is1-ssl.mzstatic.com/image/thumb/Music/cover/800x800cc.jpg")
        #expect(m.isrc == "GBARL9300135")
        #expect(m.appleMusicURL?.absoluteString
                == "https://music.apple.com/us/album/never-gonna-give-you-up/1559523357?i=1559523359")
        #expect(m.shazamURL?.absoluteString == "https://www.shazam.com/track/549679/never-gonna-give-you-up")
        #expect(m.key == "549679")
        #expect(m.genre == "Pop")
        #expect(abs((m.offsetSeconds ?? 0) - 41.288296875) < 1e-9)
    }

    /// Живой случай: 4 с «Never Gonna Give You Up» — первым вышел DJ-трек (смещение 420 с), остальные — на 39 с.
    @Test func loneTopMatchIsDoubtful() throws {
        guard case .match(let m, let doubtful) = try ShazamResponse.parse(try fixture("match-doubtful")) else {
            Issue.record("нет совпадения")
            return
        }
        #expect(m.title == "Odd Steps")
        #expect(doubtful)
        guard case .match(_, let sure) = try ShazamResponse.parse(try fixture("match")) else { return }
        #expect(!sure)
    }

    @Test func doubtNeedsAGroupOfThreeElsewhere() {
        #expect(!ShazamResponse.isDoubtful([69.99, 53.52, 178.2, 53.13, 264.7, 111.65]))   // живой «Get Lucky» с 70 с
        #expect(!ShazamResponse.isDoubtful([39.08, 39.02, 420.9, 73.2, 38.74, 39.0, 73.8]))  // первое — в группе
        #expect(ShazamResponse.isDoubtful([420.9, 39.08, 39.02, 38.9]))
        #expect(!ShazamResponse.isDoubtful([420.9, 39.08, 39.02]))
        #expect(!ShazamResponse.isDoubtful([12]))
        #expect(!ShazamResponse.isDoubtful([nil, 1, 1, 1]))
    }

    @Test func emptyMatchesIsNoMatch() throws {
        #expect(try ShazamResponse.parse(try fixture("nomatch")) == .noMatch(retryMs: 4000))
    }

    @Test func minimalMatchHasNoCoverAndTrimmedTitle() throws {
        guard case .match(let m, _) = try ShazamResponse.parse(try fixture("match-minimal")) else {
            Issue.record("нет совпадения")
            return
        }
        #expect(m.title == "Звезда по имени Солнце")
        #expect(m.artist == "Кино")
        #expect(m.album == nil)
        #expect(m.year == 1989)
        #expect(m.coverURL == nil)
        #expect(m.appleMusicURL == nil)
        #expect(m.offsetSeconds == 3)
    }

    @Test func notAShazamAnswerIsAServiceError() throws {
        #expect(throws: ShazamError.self) { try ShazamResponse.parse(try fixture("broken")) }
        #expect(throws: ShazamError.self) { try ShazamResponse.parse(Data("<html>".utf8)) }
    }

    @Test func errorsSpeakRussian() {
        #expect(ShazamError.noMatch.message == "Не узнал — попробуй ближе к звуку")
        #expect(ShazamError.offline.message == "Нет сети")
        #expect(ShazamError.service("HTTP 500").message == "Сервис распознавания не ответил")
    }
}

@Suite struct ClientTests {
    static func client(_ answer: @escaping @Sendable (URLRequest) throws -> (Data, Int)) -> ShazamClient {
        ShazamClient(transport: { request in
            let (data, status) = try answer(request)
            return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        })
    }

    @Test func matchComesBack() async throws {
        let body = try fixture("match")
        let outcome = try await Self.client { _ in (body, 200) }.recognize(SignatureFormatTests.sample)
        guard case .match(let m, _) = outcome else {
            Issue.record("нет совпадения")
            return
        }
        #expect(m.artist == "Rick Astley")
    }

    @Test func httpErrorIsServiceError() async {
        await #expect(throws: ShazamError.service("HTTP 503")) {
            try await Self.client { _ in (Data(), 503) }.recognize(SignatureFormatTests.sample)
        }
    }

    @Test func noNetworkIsOffline() async {
        await #expect(throws: ShazamError.offline) {
            try await Self.client { _ in throw URLError(.notConnectedToInternet) }.recognize(SignatureFormatTests.sample)
        }
    }

    @Test func timeoutIsServiceError() async {
        await #expect(throws: ShazamError.service("URLError \(URLError.timedOut.rawValue)")) {
            try await Self.client { _ in throw URLError(.timedOut) }.recognize(SignatureFormatTests.sample)
        }
    }

    @Test func requestGoesWithThePlainUserAgent() async throws {
        let seen = Seen()
        let body = try fixture("nomatch")
        _ = try await Self.client { request in
            seen.set(request)
            return (body, 200)
        }.recognize(SignatureFormatTests.sample)
        let request = try #require(seen.request)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Plastinka")
        #expect(request.url?.host() == "amp.shazam.com")
    }
}

final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var value: URLRequest?
    func set(_ request: URLRequest) { lock.withLock { value = request } }
    var request: URLRequest? { lock.withLock { value } }
}
