import AVFoundation
import Foundation
import Packer
import Sourcing
import Testing
@testable import Shazam

/// Живая проверка: `PLASTINKA_LIVE=1 swift test --filter Live`. Никогда не в обычном прогоне.
/// Кусок известного трека — тем же путём, что у приложения: поиск YouTube Music → ссылка потока (YouTubeSource) →
/// Range-запросы без cookie → WebM Opus → декодер Packer → 16 кГц моно. Звук живёт только в памяти.
/// Дальше — прогон попыток 4/8/12 с настоящим сервисом распознавания.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1", "нужна сеть: PLASTINKA_LIVE=1"))
struct LiveShazamTests {
    static func range(_ url: URL, _ lower: Int64, _ upper: Int64) async throws -> [UInt8] {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        request.setValue("bytes=\(lower)-\(upper - 1)", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 206 || status == 200 else { throw URLError(.badServerResponse) }
        return [UInt8](data)
    }

    /// `seconds` звука трека с `from` секунды: 16 кГц моно Int16, только в памяти.
    static func pcm(videoID: String, from: Double, seconds: Double) async throws -> [Int16] {
        let source = YouTubeSource()
        let stream = try await source.resolve(providerID: videoID)
        print("LIVE shazam: поток itag \(stream.formatID), \(stream.contentLength ?? -1) Б")
        guard stream.formatID == "251" || stream.formatID == "250" else {
            throw URLError(.cannotDecodeContentData)
        }
        let length = stream.contentLength ?? 4_000_000
        var head: [UInt8] = []
        var header: WebMHeader?
        while header == nil, head.count < 1_000_000 {
            head += try await range(stream.url, Int64(head.count), Int64(head.count) + 65_536)
            header = try WebMHeader.parse(head)
        }
        let h = try #require(header)
        let cue = h.cue(forSample: Int64(from * 48_000))
        let end = min(length, h.byteOffset(forSample: Int64((from + seconds + 2) * 48_000), fileLength: length) + 65_536)
        var reader = WebMBlockReader(header: h, at: cue.offset)
        let packets = try reader.read(try await range(stream.url, cue.offset, end))
            .filter { $0.timeNs >= Int64(from * 1e9) }
        let first = try #require(packets.first)
        let decoder = try OpusPacketDecoder(channels: h.head.channels, framesPerPacket: try OpusTOC.samples(in: first.data))
        let downsampler = try Downsampler(from: decoder.outputFormat)
        var out: [Int16] = []
        let want = Int(seconds * 16_000)
        var index = 0
        while out.count < want, index < packets.count {
            let batch = packets[index..<min(packets.count, index + 50)].map(\.data)
            index += batch.count
            out += try downsampler.convert(try decoder.decode(batch))
        }
        return Array(out.prefix(want))
    }

    @Test func recognizesAWellKnownTrackThroughTheAttempts() async throws {
        let songs = try await InnerTubeSearch().songs("Rick Astley Never Gonna Give You Up", limit: 3)
        let song = try #require(songs.first { $0.title.localizedCaseInsensitiveContains("Never Gonna Give You Up") })
        print("LIVE shazam: трек \(song.title) — \(song.artist ?? "?") (\(song.providerID))")
        var samples = try await Self.pcm(videoID: song.providerID, from: 40, seconds: 15)
        defer { samples.removeAll() }
        print("LIVE shazam: звук \(samples.count) сэмплов, \(Double(samples.count) / 16_000) с")
        #expect(samples.count >= 192_000)

        let client = ShazamClient()
        let attempts = AttemptLog()
        let run = ListeningRun(recognize: { signature in
            let started = ContinuousClock.now
            do {
                let outcome = try await client.recognize(signature)
                attempts.add("\(signature.durationMs) мс, \(signature.peakCount) пиков → \(outcome) за \(ContinuousClock.now - started)")
                return outcome
            } catch {
                attempts.add("\(signature.durationMs) мс → ошибка \(error)")
                throw error
            }
        })
        let chunks = AsyncThrowingStream<[Int16], Error> { continuation in
            var start = 0
            while start < samples.count {                       // кусками по 0,1 с, как с микрофона
                continuation.yield(Array(samples[start..<min(samples.count, start + 1600)]))
                start += 1600
            }
            continuation.finish()
        }
        let match = try await run.run(chunks)
        for line in attempts.lines { print("LIVE shazam попытка: \(line)") }
        print("LIVE shazam: \(match.title) — \(match.artist); альбом \(match.album ?? "—"), год \(match.year.map(String.init) ?? "—"), ISRC \(match.isrc ?? "—"), смещение \(match.offsetSeconds.map { String(format: "%.1f", $0) } ?? "—") с, обложка \(match.coverURL != nil ? "есть" : "нет"), Apple Music \(match.appleMusicURL != nil ? "есть" : "нет")")
        #expect(match.title.localizedCaseInsensitiveContains("Never Gonna Give You Up"))
        #expect(match.artist.localizedCaseInsensitiveContains("Rick Astley"))
        #expect((30...60).contains(match.offsetSeconds ?? -1))
    }
}

final class AttemptLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ line: String) { lock.withLock { items.append(line) } }
    var lines: [String] { lock.withLock { items } }
}
