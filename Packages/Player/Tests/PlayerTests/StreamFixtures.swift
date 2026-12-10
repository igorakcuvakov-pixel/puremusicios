import Foundation
import Synchronization
import Core
@testable import Player

/// План 19: фикстуры потоков — WebM пакета Packer (по пути от этого файла, без копий) и хранилище байтов.
enum StreamFixtures {
    static func packer(_ name: String) -> URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Packer/Tests/PackerTests/Fixtures/\(name)")
    }

    /// ffmpeg, 10 с, Cues в конце.
    static let ffmpeg = try! Data(contentsOf: packer("opus251-10s.webm"))
    /// YouTube BBB: голова + первый кластер и последний кластер (смещение `ytLastOffset`), длина файла `ytLength`.
    static let ytHead = try! Data(contentsOf: packer("yt251-bbb-head.webm"))
    static let ytLast = try! Data(contentsOf: packer("yt251-bbb-last.bin"))
    static let ytLength: Int64 = 10_258_925
    static let ytLastOffset: Int64 = 10_188_019

    /// Хранилище во временной папке; без transport — сети нет.
    static func store(_ transport: @escaping ByteTransport = { _ in throw URLError(.notConnectedToInternet) })
        -> ByteStore {
        ByteStore(directory: TempFiles.url("streams"), transport: transport, pause: { _ in })
    }

    /// Запись с уже лежащими кусками и поток над ней (без ссылки: качать нечем — читается только лежащее).
    static func track(_ store: ByteStore, id: String, length: Int64, parts: [(Int64, Data)]) async throws
        -> StreamTrack {
        let entry = store.entry(ByteKey(videoID: id, itag: "251"))
        for (offset, data) in parts { try entry.ingest(data, at: offset, length: length) }
        return try await StreamTrack.open(entry: entry, source: nil, refresh: nil, timeout: .seconds(2))
    }

    static func source(id: String, length: Int) -> ByteSource {
        ByteSource(key: ByteKey(videoID: id, itag: "251"),
                   link: ByteLink(url: URL(string: "https://rr1---sn-a.googlevideo.com/videoplayback?id=\(id)")!,
                                  contentLength: Int64(length)),
                   durationSeconds: 10)
    }
}

/// Фейковый googlevideo для плеера: отдаёт `data` по Range (206) порциями по 4 КБ. holdFrom — байты с этого
/// смещения не отдаются до `release()` (голод потока).
final class GatedServer: Sendable {
    let data: Data
    private let state: Mutex<(holdFrom: Int?, waiting: [CheckedContinuation<Void, Never>])>

    init(_ data: Data, holdFrom: Int? = nil) {
        self.data = data
        state = Mutex((holdFrom, []))
    }

    func release() {
        let waiting = state.withLock { s in
            s.holdFrom = nil
            defer { s.waiting = [] }
            return s.waiting
        }
        for c in waiting { c.resume() }
    }

    private func gate(at offset: Int) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let pass = state.withLock { s -> Bool in
                guard let hold = s.holdFrom, offset >= hold else { return true }
                s.waiting.append(c)
                return false
            }
            if pass { c.resume() }
        }
    }

    var transport: ByteTransport {
        { [self] request in
            let b = (request.value(forHTTPHeaderField: "Range") ?? "").dropFirst(6).split(separator: "-").compactMap { Int($0) }
            let r = b[0]..<min(b[1] + 1, data.count)
            let response = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: nil,
                                           headerFields: ["Content-Range": "bytes \(r.lowerBound)-\(r.upperBound - 1)/\(data.count)"])!
            let stream = AsyncThrowingStream<Data, Error> { c in
                let t = Task {
                    for i in stride(from: r.lowerBound, to: r.upperBound, by: 4_096) {
                        await self.gate(at: i)
                        if Task.isCancelled { return c.finish(throwing: CancellationError()) }
                        c.yield(self.data.subdata(in: i..<min(i + 4_096, r.upperBound)))
                    }
                    c.finish()
                }
                c.onTermination = { _ in t.cancel() }
            }
            return (stream, response)
        }
    }
}
