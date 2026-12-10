import AVFoundation
import Foundation
import Testing
@testable import Packer

/// План 19: голова WebM, блоки по кускам, декодер пакетов. Живые байты YouTube — фикстуры BBB (CC-BY).
@Suite(.cleansTemp)
struct WebMStreamTests {
    static func bytes(_ name: String) throws -> [UInt8] { [UInt8](try Data(contentsOf: Fixture.url(name))) }

    /// Байты «приходят» кусками по chunk; читатель берёт с position сколько есть.
    static func readAll(_ bytes: [UInt8], header: WebMHeader, chunk: Int) throws -> [WebMPacket] {
        var reader = WebMBlockReader(header: header, at: header.firstCluster)
        var out: [WebMPacket] = []
        var available = min(bytes.count, Int(header.firstCluster) + chunk)
        while Int(reader.position) < bytes.count {
            let from = Int(reader.position)
            out += try reader.read(from < available ? Array(bytes[from..<available]) : [])
            if Int(reader.position) == from {
                guard available < bytes.count else { break }
                available = min(bytes.count, available + chunk)
            }
        }
        return out
    }

    /// Голова YouTube: масштаб, длительность, Opus, 64 Cues с абсолютными смещениями.
    @Test func youtubeHeadParses() throws {
        let h = try #require(try WebMHeader.parse(Self.bytes("yt251-bbb-head.webm")))
        #expect(h.timecodeScaleNs == 1_000_000)
        #expect(abs(h.durationSeconds - 634.601) < 0.0005)
        #expect(h.head.channels == 2 && h.head.preSkip == 312)
        #expect(h.trackNumber == 1)
        #expect(h.segmentStart == 48 && h.segmentEnd == 10_258_925)
        #expect(h.firstCluster == 1_344)
        #expect(h.cues.count == 64)
        #expect(h.cues.first == WebMHeader.Cue(timeNs: 0, offset: 1_344))
        #expect(h.cues.last == WebMHeader.Cue(timeNs: 630_001_000_000, offset: 10_188_019))
        #expect(h.cues[1].offset == 162_086)
        #expect(h.cue(forSample: 48_000 * 15).offset == 162_086)          // 15 с — второй кластер
        #expect(h.frames == 30_460_848 - 312)
        let mid = h.byteOffset(forSample: 48_000 * 15, fileLength: 10_258_925)
        #expect(mid > 162_086 && mid < h.cues[2].offset)
    }

    /// Мало байт — nil (ждать), а не ошибка; не WebM — ошибка.
    @Test func shortHeadAsksForMore() throws {
        let all = try Self.bytes("yt251-bbb-head.webm")
        for n in [0, 10, 40, 200, 1_000] { #expect(try WebMHeader.parse(Array(all.prefix(n))) == nil) }
        #expect(try WebMHeader.parse(Array(all.prefix(1_400))) != nil)
        #expect(throws: PackError.self) { try WebMHeader.parse(Array("not a webm at all".utf8)) }
    }

    /// Кусками любого размера — те же пакеты, что у целого демуксера (ffmpeg: Cues в конце, Void и Tags до кластеров).
    @Test(arguments: [700, 4_096, 65_536])
    func chunkedBlocksMatchTheDemuxer(chunk: Int) throws {
        let all = try Self.bytes("opus251-10s.webm")
        let h = try #require(try WebMHeader.parse(all))
        #expect(h.cues.isEmpty)
        let packets = try Self.readAll(all, header: h, chunk: chunk)
        #expect(packets.map(\.data) == (try WebMOpusDemuxer.demux(data: Data(all))).packets)
        #expect(zip(packets, packets.dropFirst()).allSatisfy { $0.timeNs < $1.timeNs })
    }

    /// Первый кластер YouTube: 500 блоков по 20 мс; дальше байт нет — конец чтения, не ошибка.
    @Test func youtubeFirstClusterReadsInPieces() throws {
        let all = try Self.bytes("yt251-bbb-head.webm")
        let h = try #require(try WebMHeader.parse(all))
        let packets = try Self.readAll(all, header: h, chunk: 16_384)
        #expect(packets.count == 500)
        #expect((packets.first?.timeNs ?? -1) <= 1_000_000)
        #expect((packets.last?.timeNs ?? 0) - (packets.first?.timeNs ?? 0) == 9_981_000_000)   // мс: 0, 21, 41 … 9981
        #expect(try packets.allSatisfy { try OpusTOC.samples(in: $0.data) == 960 })
    }

    /// Последний кластер с его абсолютного смещения: 229 + 1 блок, у последнего DiscardPadding; дальше — конец Segment.
    @Test func lastClusterCarriesDiscardPadding() throws {
        let h = try #require(try WebMHeader.parse(Self.bytes("yt251-bbb-head.webm")))
        var reader = WebMBlockReader(header: h, at: try #require(h.cues.last).offset)
        let packets = try reader.read(Self.bytes("yt251-bbb-last.bin"))
        #expect(packets.count == 230)
        #expect(packets.last?.discardPaddingNs == 15_354_167)
        #expect(packets.dropLast().allSatisfy { $0.discardPaddingNs == 0 })
        #expect(reader.isAtEnd)
    }

    /// Декодер пакетов = путь CAF + AVAudioFile (тот же декодер Apple): после preSkip — те же сэмплы, та же длина.
    @Test func decoderMatchesTheCAFPath() throws {
        let stream = try WebMOpusDemuxer.demux(url: Fixture.url("opus251-10s.webm"))
        let caf = TempFiles.url("dec", suffix: ".caf")
        try CAFWriter.writeOpus(stream, to: caf)
        let reference = try Self.decodeAll(caf)
        let fpp = stream.samplesPerPacket[0]
        let decoder = try OpusPacketDecoder(channels: stream.head.channels, framesPerPacket: fpp)
        var ours = Array(repeating: [Float](), count: stream.head.channels)
        for start in stride(from: 0, to: stream.packets.count, by: 50) {
            let batch = Array(stream.packets[start..<min(start + 50, stream.packets.count)])
            let pcm = try decoder.decode(batch)
            #expect(Int(pcm.frameLength) == batch.count * fpp)
            for ch in ours.indices {
                ours[ch] += UnsafeBufferPointer(start: pcm.floatChannelData![ch], count: Int(pcm.frameLength))
            }
        }
        let trimmed = ours.map { Array($0.dropFirst(stream.head.preSkip).prefix(reference[0].count)) }
        #expect(trimmed[0].count == reference[0].count)
        let snr = Self.snrDB(reference, trimmed)
        print("S19 decoder: SNR \(snr) dB, frames \(trimmed[0].count) vs \(reference[0].count)")
        #expect(snr >= 60)
    }

    /// После reset (перемотка) декодер с кластера — на той же шкале, что сплошное декодирование: кадров ровно
    /// пакетов × fpp, кадр j — сэмпл первого пакета + j (холодный старт сходится к тёплому: сверка после 100 мс).
    @Test func decoderStaysOnThePacketTimelineAfterReset() throws {
        let stream = try WebMOpusDemuxer.demux(url: Fixture.url("opus251-10s.webm"))
        let fpp = stream.samplesPerPacket[0]
        let decoder = try OpusPacketDecoder(channels: stream.head.channels, framesPerPacket: fpp)
        let whole = try decoder.decode(stream.packets)
        #expect(Int(whole.frameLength) == stream.packets.count * fpp)
        let continuous = Array(UnsafeBufferPointer(start: whole.floatChannelData![0], count: Int(whole.frameLength)))
        for p in [100, 250] {
            decoder.reset()
            let pcm = try decoder.decode(Array(stream.packets[p..<(p + 50)]))
            #expect(Int(pcm.frameLength) == 50 * fpp)
            let ours = Array(UnsafeBufferPointer(start: pcm.floatChannelData![0], count: Int(pcm.frameLength)))
            let from = 4_800
            let snr = Self.snrDB([Array(continuous[(p * fpp + from)..<(p * fpp + ours.count)])], [Array(ours[from...])])
            print("S19 decoder after reset at packet \(p): SNR \(snr) dB")
            #expect(snr >= 30)
        }
    }

    /// Весь файл через AVAudioFile (путь CAF приложения) → каналы float. В Packer нет DiagnosticSignals (он в Equalizer).
    static func decodeAll(_ url: URL) throws -> [[Float]] {
        let file = try AVAudioFile(forReading: url)
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                frameCapacity: AVAudioFrameCount(file.length)))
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
}
