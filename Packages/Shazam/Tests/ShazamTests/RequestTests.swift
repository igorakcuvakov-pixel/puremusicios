import Foundation
import Testing
@testable import Shazam

@Suite struct RequestTests {
    static let signature = SignatureFormatTests.sample
    static let tag = UUID(uuidString: "0A1B2C3D-4E5F-4071-8293-A4B5C6D7E8F9")!
    static let session = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!
    static let now = Date(timeIntervalSince1970: 1_765_000_000.5)

    @Test func urlIsTheTagEndpointWithTwoRandomUUIDs() throws {
        let url = ShazamRequest.url(tag: Self.tag, session: Self.session)
        #expect(url.host() == "amp.shazam.com")
        #expect(url.scheme == "https")
        #expect(url.path() == "/discovery/v5/en/US/iphone/-/tag/0A1B2C3D-4E5F-4071-8293-A4B5C6D7E8F9/11111111-2222-4333-8444-555555555555")
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(query["sync"] == "true")
        #expect(query["shazamapiversion"] == "v3")
        #expect(query["connected"] == "")
        // В адресе ничего о месте и устройстве.
        #expect(!url.absoluteString.contains("lat"))
        #expect(!url.absoluteString.contains("geo"))
    }

    @Test func freshUUIDsEveryRequest() {
        let a = ShazamRequest.urlRequest(Self.signature, now: Self.now, userAgent: "Plastinka")
        let b = ShazamRequest.urlRequest(Self.signature, now: Self.now, userAgent: "Plastinka")
        #expect(a.url != b.url)
    }

    @Test func bodyCarriesOnlyTheSignatureAndTime() throws {
        let body = ShazamRequest.body(Self.signature, now: Self.now)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(Set(json.keys) == ["signature", "timestamp", "context"])
        #expect(json["geolocation"] == nil)
        #expect(json["timezone"] == nil)
        #expect(json["timestamp"] as? Int == 1_765_000_000_500)
        #expect((json["context"] as? [String: Any])?.isEmpty == true)
        let signature = try #require(json["signature"] as? [String: Any])
        #expect(Set(signature.keys) == ["uri", "samplems"])
        #expect(signature["samplems"] as? Int == 4000)
        let uri = try #require(signature["uri"] as? String)
        #expect(try ShazamSignature.decode(uri: uri) == Self.signature)
        // Нет ничего похожего на место, устройство или учётную запись.
        let text = String(decoding: body, as: UTF8.self)
        for word in ["geolocation", "latitude", "longitude", "altitude", "timezone", "device", "inid", "idfa", "email"] {
            #expect(!text.contains(word), "\(word) в теле")
        }
    }

    @Test func timezoneOnlyWhenAsked() throws {
        let body = ShazamRequest.body(Self.signature, now: Self.now, timezone: "Europe/Moscow")
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["timezone"] as? String == "Europe/Moscow")
        #expect(json["geolocation"] == nil)
    }

    @Test func requestIsPostJSONWithoutCookies() throws {
        let request = ShazamRequest.urlRequest(Self.signature, now: Self.now, tag: Self.tag, session: Self.session,
                                               userAgent: "Plastinka")
        #expect(request.httpMethod == "POST")
        #expect(request.httpShouldHandleCookies == false)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Plastinka")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.httpBody == ShazamRequest.body(Self.signature, now: Self.now))
        let headers = Set((request.allHTTPHeaderFields ?? [:]).keys)
        #expect(headers == ["User-Agent", "Content-Type", "Accept", "Content-Language"])
    }

    @Test func clientSessionKeepsNoCookiesOrCache() {
        let config = ShazamClient.session.configuration
        #expect(config.httpCookieStorage == nil)
        #expect(config.httpShouldSetCookies == false)
        #expect(config.urlCache == nil)
        #expect(config.urlCredentialStorage == nil)
    }
}
