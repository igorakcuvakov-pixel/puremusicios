import AVFoundation
import Foundation
import Testing
import Core
import Packer
@testable import Player

/// План 19: кадры потока из хранилища — те же, что у пути CAF; перемотка по Cues; конец — тишина до длины; голод —
/// не ошибка.
@Suite(.serialized, .cleansTemp)
struct StreamAudioTests {
    static func readAll(_ audio: StreamAudio) throws -> [[Float]] {
        let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 16_384)!
        var out = Array(repeating: [Float](), count: Int(audio.processingFormat.channelCount))
        while audio.framePosition < audio.length {
            try audio.read(into: buffer, frameCount: 16_384)
            guard buffer.frameLength > 0 else { break }
            for c in out.indices {
                out[c] += UnsafeBufferPointer(start: buffer.floatChannelData![c], count: Int(buffer.frameLength))
            }
        }
        return out
    }

    static func decodeAll(_ url: URL) throws -> [[Float]] {
        let file = try AVAudioFile(forReading: url)
        let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: pcm)
        return (0..<Int(pcm.format.channelCount)).map {
            Array(UnsafeBufferPointer(start: pcm.floatChannelData![$0], count: Int(pcm.frameLength)))
        }
    }

    static func snrDB(_ reference: [[Float]], _ test: [[Float]]) -> Double {
        var signal = 0.0, noise = 0.0
        for (r, t) in zip(reference, test) {
            for (a, b) in zip(r, t) {
                signal += Double(a) * Double(a)
                noise += Double(a - b) * Double(a - b)
            }
        }
        return noise == 0 ? .infinity : 10 * log10(signal / noise)
    }

    /// Весь поток (ffmpeg, целиком в хранилище) = путь CAF + AVAudioFile: те же сэмплы; длина — по Duration.
    @Test func decodesLikeTheCAFPath() async throws {
        let store = StreamFixtures.store()
        let data = StreamFixtures.ffmpeg
        let track = try await StreamFixtures.track(store, id: "ff", length: Int64(data.count), parts: [(0, data)])
        let audio = try StreamAudio(track)
        let ours = try Self.readAll(audio)
        let caf = TempFiles.url("ref", suffix: ".caf")
        try CAFWriter.writeOpus(WebMOpusDemuxer.demux(url: StreamFixtures.packer("opus251-10s.webm")), to: caf)
        let reference = try Self.decodeAll(caf)
        #expect(Int64(ours[0].count) == audio.length)
        #expect(abs(ours[0].count - reference[0].count) <= 960)   // Duration ffmpeg против таблицы пакетов — ≤ 20 мс
        let n = min(ours[0].count, reference[0].count)
        #expect(Self.snrDB(reference.map { Array($0.prefix(n)) }, ours.map { Array($0.prefix(n)) }) >= 60)
        #expect(!audio.isStarved)
    }

    /// YouTube: голова + первый кластер и последний кластер. С начала — 10 с звука, дальше голод (не ошибка);
    /// перемотка на 631 с — кластер по Cues; конец — тишина до длины по Duration.
    @Test func seeksByCuesAndPadsTheTail() async throws {
        let store = StreamFixtures.store()
        let track = try await StreamFixtures.track(store, id: "bbb", length: StreamFixtures.ytLength,
                                                   parts: [(0, StreamFixtures.ytHead),
                                                           (StreamFixtures.ytLastOffset, StreamFixtures.ytLast)])
        let audio = try StreamAudio(track)
        #expect(audio.length == 30_460_848 - 312)
        let head = try Self.readAll(audio)
        #expect(audio.isStarved)
        #expect(head[0].count == 480_000 - 312)                    // 500 блоков по 960 без preSkip
        audio.framePosition = 631 * 48_000
        let tail = try Self.readAll(audio)
        #expect(!audio.isStarved)
        #expect(Int64(tail[0].count) == audio.length - 631 * 48_000)
        #expect(tail[0].suffix(500).allSatisfy { $0 == 0 })        // DiscardPadding + Duration — тишина
        #expect(tail[0].prefix(48_000).contains { abs($0) > 1e-4 }) // до неё — звук
    }
}
