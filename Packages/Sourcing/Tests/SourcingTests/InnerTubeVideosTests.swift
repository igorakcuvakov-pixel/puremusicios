import Foundation
import Testing
@testable import Sourcing

/// `videos-radiohead-creep-live` — живой ответ обычного поиска YouTube (клиент WEB, hl=ru, 2026-12-06)
/// «radiohead creep live» с фильтром «Тип: видео». Урезан: в строке только videoId, title, ownerText, longBylineText,
/// lengthText, thumbnail; служебные ключи выкинуты, структура и порядок не тронуты.
struct InnerTubeVideosTests {
    @Test func parsesRealSearchInOrder() throws {
        let videos = try InnerTubeSearch.parseVideos(try Fixture.data("videos-radiohead-creep-live"), limit: 30)
        #expect(videos.count == 20)
        let first = try #require(videos.first)
        #expect(first.providerID == "US0CUegPr3g")
        #expect(first.title == "Creep (Best live performance)")
        #expect(first.artist == "Radiohead")
        #expect(first.durationSeconds == 274)
        #expect(first.album == nil)
        #expect(first.thumbnailURL?.absoluteString.hasPrefix("https://i.ytimg.com/vi/US0CUegPr3g/hqdefault.jpg") == true)
        // Тире в заголовке нет: заголовок целиком, артист — канал.
        #expect(videos[1].title.hasPrefix("Radiohead Perform \"Creep\" Live on September 14, 1993"))
        #expect(videos[1].artist == "Conan O'Brien")
        // Официальный клип; из 360×202 и 720×404 взята широкая.
        #expect(videos[3].providerID == "XFkzRNyygfk" && videos[3].title == "Creep" && videos[3].artist == "Radiohead")
        #expect(videos[3].durationSeconds == 237)
        #expect(videos[3].thumbnailURL?.absoluteString.hasPrefix("https://i.ytimg.com/vi/XFkzRNyygfk/hq720.jpg") == true)
        // Концерт целиком: «2:08:49».
        #expect(videos[17].providerID == "NXy5xdwJaIY" && videos[17].durationSeconds == 7729)
        #expect(try InnerTubeSearch.parseVideos(try Fixture.data("videos-radiohead-creep-live"), limit: 10).count == 10)
    }

    func split(_ heading: String, channel: String? = "Канал") -> String {
        let parts = InnerTubeSearch.splitTitle(heading, channel: channel)
        return "\(parts.artist ?? "—") | \(parts.title)"
    }

    @Test func titleSplitsOnTheLeftmostDash() {
        #expect(split("Radiohead - Creep -Paris Zenith 2016") == "Radiohead | Creep -Paris Zenith 2016")
        #expect(split("Кино — Группа крови") == "Кино | Группа крови")
        #expect(split("CREEP – Radiohead | Epic Orchestra Cover") == "CREEP | Radiohead | Epic Orchestra Cover")
        #expect(split("A — B - C") == "A | B - C")
        #expect(split("Creep (Live at Pinkpop 1996)") == "Канал | Creep (Live at Pinkpop 1996)")
        #expect(split("Hi-Fi rush") == "Канал | Hi-Fi rush")   // дефис без пробелов — не тире
        #expect(split("Creep", channel: nil) == "— | Creep")
    }

    @Test func streamsRepeatsAndBrokenRowsAreSkipped() throws {
        let json = """
        {"contents":{"itemSectionRenderer":{"contents":[
          {"videoRenderer":{"videoId":"live0000001","title":{"runs":[{"text":"Радио онлайн 24/7"}]},
            "ownerText":{"runs":[{"text":"Канал"}]}}},
          {"videoRenderer":{"videoId":"kino0000001","title":{"runs":[{"text":"Кино — Группа крови (live)"}]},
            "ownerText":{"runs":[{"text":" Канал "}]},"lengthText":{"simpleText":"4:47"},
            "thumbnail":{"thumbnails":[{"url":"https://i.ytimg.com/vi/kino0000001/hq720.jpg","width":720},
                                       {"url":"https://i.ytimg.com/vi/kino0000001/hqdefault.jpg","width":480}]}}},
          {"videoRenderer":{"videoId":"kino0000001","title":{"runs":[{"text":"Повтор"}]},"lengthText":{"simpleText":"1:00"}}},
          {"videoRenderer":{"videoId":"","title":{"runs":[{"text":"Без id"}]},"lengthText":{"simpleText":"1:00"}}},
          {"videoRenderer":{"videoId":"cover000001","title":{"runs":[{"text":"Группа крови"}]},
            "longBylineText":{"runs":[{"text":"Кавер-бэнд"}]},"lengthText":{"runs":[{"text":"1:02:03"}]}}}
        ]}}}
        """
        let videos = try InnerTubeSearch.parseVideos(Data(json.utf8), limit: 10)
        #expect(videos.map(\.providerID) == ["kino0000001", "cover000001"])
        #expect(videos[0].title == "Группа крови (live)" && videos[0].artist == "Кино" && videos[0].durationSeconds == 287)
        #expect(videos[0].thumbnailURL?.absoluteString == "https://i.ytimg.com/vi/kino0000001/hq720.jpg")
        #expect(videos[1].artist == "Кавер-бэнд" && videos[1].durationSeconds == 3723 && videos[1].thumbnailURL == nil)
        #expect(throws: SourceError.searchFailed("ответ не JSON")) {
            try InnerTubeSearch.parseVideos(Data("<html>".utf8), limit: 10)
        }
    }

    @Test func requestIsPlainYouTubeWithoutCookiesOrVisitor() throws {
        let date = try #require(ISO8601DateFormatter().date(from: "2026-12-06T23:30:00Z"))
        let r = InnerTubeSearch.videosRequest(query: "radiohead creep live", date: date)
        #expect(r.url?.absoluteString == "https://www.youtube.com/youtubei/v1/search?prettyPrint=false")
        #expect(r.httpMethod == "POST")
        #expect(!r.httpShouldHandleCookies)
        #expect(r.value(forHTTPHeaderField: "Origin") == "https://www.youtube.com")
        #expect(r.value(forHTTPHeaderField: "X-Goog-Visitor-Id") == nil)
        let body = Fixture.body(r)
        #expect(body["query"] as? String == "radiohead creep live")
        #expect(body["params"] as? String == "EgIQAQ%3D%3D")
        let client = try #require(InnerTubeSearch.value(body, ["context", "client"]) as? [String: Any])
        #expect(client["clientName"] as? String == "WEB")
        #expect(client["clientVersion"] as? String == "2.20261206.00.00")
        #expect(client["hl"] as? String == "ru")
        #expect(client.count == 3)   // ни visitorData, ни чего-то о пользователе
    }

    @Test func httpFailureIsHonestAndVisitorStaysUntouched() async throws {
        let failing = InnerTubeSearch(transport: { request in (Data(), Fixture.response(request, 429)) })
        await #expect(throws: SourceError.searchFailed("HTTP 429")) { try await failing.videos("radiohead") }
        let body = Data(#"{"responseContext":{"visitorData":"CgtWSVNJVE9S"},"contents":{}}"#.utf8)
        let search = InnerTubeSearch(transport: Fixture.ok(body))
        #expect(try await search.videos("radiohead").isEmpty)
        // visitorData www.youtube.com не уходит в быстрый поток (он на music.youtube.com).
        #expect(search.visitor.current == nil)
    }
}
