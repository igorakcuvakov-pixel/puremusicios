import Foundation
import Testing
@testable import Core

@Suite(.serialized, .cleansTemp)
struct ByteStoreTests {
    static let data = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    static func key(_ id: String = "vid") -> ByteKey { ByteKey(videoID: id, itag: "251") }
    static func source(_ id: String = "vid") -> ByteSource {
        ByteSource(key: key(id), link: ByteLink(url: URL(string: "https://rr1---sn-a.googlevideo.com/videoplayback?id=\(id)")!,
                                                contentLength: Int64(data.count)), durationSeconds: 10)
    }

    @Test func rangesMergeAndFindGaps() {
        var r = ByteRanges()
        r.insert(10..<20)
        r.insert(30..<40)
        r.insert(20..<30)                                      // смежные сливаются
        #expect(r.ranges == [10..<40])
        r.insert(50..<60)
        #expect(r.gap(from: 0, end: 100) == 0..<10)
        #expect(r.gap(from: 15, end: 100) == 40..<50)
        #expect(r.gap(from: 55, end: 60) == nil)
        #expect(r.contiguous(from: 12) == 28)
        #expect(r.contains(10..<40) && !r.contains(10..<41))
        #expect(r.count == 40)
        #expect(!r.isComplete(length: 60) && ByteRanges([0..<60]).isComplete(length: 60))
    }

    /// Требование: куски переживают перезапуск — новое хранилище на той же папке видит те же байты.
    @Test func rangesSurviveRestart() async throws {
        let dir = TempFiles.url("bytes")
        let net = FakeNet(Self.data)
        let store = ByteStore(directory: dir, transport: net.transport, pause: { _ in })
        let entry = store.entry(Self.key())
        let handle = entry.open(Self.source(), priority: .save, limit: 100_000)
        try await entry.wait(for: 0..<100_000)
        handle.close()
        try await waitUntil { entry.isIdle }
        let fresh = ByteStore(directory: dir, transport: FakeNet(Data()).transport).entry(Self.key())
        #expect(fresh.ranges == ByteRanges([0..<100_000]))
        #expect(fresh.read(at: 0, count: 100_000) == [UInt8](Self.data.prefix(100_000)))
        #expect(fresh.read(at: 99_000, count: 5_000).count == 1_000)          // дальше дыры не читает
    }

    /// Целиком скачанная запись находится по videoId после перезапуска — без единого запроса.
    @Test func completeEntryIsFoundOffline() async throws {
        let dir = TempFiles.url("bytes")
        let store = ByteStore(directory: dir, transport: FakeNet(Self.data).transport, pause: { _ in })
        let entry = store.entry(Self.key())
        let handle = entry.open(Self.source(), priority: .prefetch)
        try await entry.waitComplete()
        handle.close()
        try await waitUntil { entry.isIdle }
        let offline = FakeNet(Data())
        let found = try #require(ByteStore(directory: dir, transport: offline.transport).complete(videoID: "vid"))
        #expect(Data(found.read(at: 0, count: Self.data.count)) == Self.data)
        #expect(offline.requests.isEmpty)
    }

    /// Сверх ёмкости уходит самая давняя запись, но не закреплённая (радио) и не открытая (играет).
    @Test func trimKeepsPinnedAndOpen() async throws {
        let clock = StepClock()
        let store = ByteStore(directory: TempFiles.url("bytes"), capacity: 1_000_000,
                              transport: FakeNet(Self.data).transport, pause: { _ in }, now: { clock.now() })
        store.pin(["a"], owner: "radio")
        var open: ByteHandle?
        for id in ["a", "b", "c", "d"] {                          // a давнее всех … d свежее
            let entry = store.entry(Self.key(id))
            let handle = entry.open(Self.source(id), priority: .prefetch)
            try await entry.waitComplete()
            if id == "b" { open = handle } else { handle.close() }
            try await waitUntil { id == "b" || entry.isIdle }
        }
        store.trim()
        let exists = { (id: String) in
            FileManager.default.fileExists(atPath: store.directory.appending(path: "\(id)-251.json").path(percentEncoded: false))
        }
        #expect(exists("a") && exists("b") && exists("d"))
        #expect(!exists("c"))
        open?.close()
    }

    /// Предзагрузка считает свой гигабайт и чистит своё: размер и давность — без новых записей (и после
    /// перезапуска — из JSON), удаление — только незанятой записи.
    @Test func footprintAndRemove() async throws {
        let dir = TempFiles.url("bytes")
        let store = ByteStore(directory: dir, transport: FakeNet(Self.data).transport, pause: { _ in })
        #expect(store.footprint(videoID: "vid") == nil)
        let entry = store.entry(Self.key())
        let handle = entry.open(Self.source(), priority: .prefetch, limit: 100_000)
        try await entry.wait(for: 0..<100_000)
        #expect(store.footprint(videoID: "vid")?.bytes == 100_000)
        #expect(!store.remove(videoID: "vid"))                        // открыта — не трогаем
        handle.close()
        try await waitUntil { entry.isIdle }
        let restarted = ByteStore(directory: dir, transport: FakeNet(Data()).transport)
        #expect(restarted.footprint(videoID: "vid")?.bytes == 100_000)
        #expect(restarted.remove(videoID: "vid"))
        #expect(restarted.footprint(videoID: "vid") == nil)
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "vid-251.webm").path(percentEncoded: false)))
    }
}
