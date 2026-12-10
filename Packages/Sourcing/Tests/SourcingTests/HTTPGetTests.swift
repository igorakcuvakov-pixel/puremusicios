import Foundation
import Testing
import Core
@testable import Sourcing

struct HTTPGetTests {
    static let url = URL(string: "https://archive.org/metadata/x")!

    func get(status: Int) async throws -> Data {
        let http = FakeHTTP { _ in (Data("ok".utf8), status) }
        return try await HTTPGet.data(Self.url, provider: .archive, transport: http.transport)
    }

    @Test func okReturnsBody() async throws {
        #expect(try await get(status: 200) == Data("ok".utf8))
    }

    @Test func statusesBecomeHonestErrors() async {
        await #expect(throws: SourceAccessError.gone(.archive)) { try await get(status: 404) }
        await #expect(throws: SourceAccessError.gone(.archive)) { try await get(status: 410) }
        await #expect(throws: SourceAccessError.rejected(.archive, "доступ запрещён (HTTP 403)")) { try await get(status: 403) }
        await #expect(throws: SourceAccessError.rejected(.archive, "слишком много запросов — попробуй позже")) {
            try await get(status: 429)
        }
        await #expect(throws: SourceAccessError.badResponse(.archive, "HTTP 500")) { try await get(status: 500) }
    }

    @Test func requestHasNoCookiesAndATimeout() {
        let request = HTTPGet.request(Self.url)
        #expect(!request.httpShouldHandleCookies)
        #expect(request.timeoutInterval == HTTPGet.timeoutSeconds)
    }

    /// User-Agent — только когда сервис просит представиться (LRCLIB): ровно «Plastinka», cookie по-прежнему нет.
    @Test func userAgentIsSetOnlyWhenAsked() {
        #expect(HTTPGet.request(Self.url).value(forHTTPHeaderField: "User-Agent") == nil)
        let request = HTTPGet.request(Self.url, userAgent: "Plastinka")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Plastinka")
        #expect(!request.httpShouldHandleCookies)
    }

    @Test func networkErrorsNameTheSourceExceptYouTube() {
        #expect(SourceAccessError.surface(URLError(.timedOut), provider: .archive) as? SourceAccessError == .unreachable(.archive))
        #expect((SourceAccessError.surface(URLError(.timedOut), provider: .youtube) as? URLError)?.code == .timedOut)
        #expect((SourceAccessError.surface(URLError(.notConnectedToInternet), provider: .archive) as? URLError)?.code
                == .notConnectedToInternet)
    }

    @Test func jsonFieldsTolerateArchiveShapes() {
        #expect(JSONField.string(["", "Radiohead"]) == "Radiohead")
        #expect(JSONField.string("") == nil)
        #expect(JSONField.int("01") == 1)
        #expect(JSONField.int("3/11") == 3)
        #expect(JSONField.int(7) == 7)
        #expect(JSONField.url("//f4.bcbits.com/img/a1_10.jpg") == URL(string: "https://f4.bcbits.com/img/a1_10.jpg"))
        #expect(JSONField.url("") == nil)
    }

    @Test func messagesAreRussianWithSourceName() {
        #expect(SourceAccessError.notConfigured(.jamendo).messageRU == "Jamendo: нужен ключ — добавь его в Настройках")
        #expect(SourceAccessError.unreachable(.archive).messageRU == "Internet Archive не отвечает — проверь сеть")
        #expect(SourceAccessError.disabled(.youtube).messageRU == "YouTube Music выключен — включи его в Настройках")
        #expect(SourceAccessError.allDisabled.localizedDescription == "Все источники выключены — включи хотя бы один в Настройках")
    }
}
