import Foundation
import Testing
@testable import Packer

@Suite(.cleansTemp)
struct OggOpusDemuxerTests {
    @Test func granuleGivesRemainder() throws {
        let data = Ogg.stream(packets: [opusHeadBytes(preSkip: 312), Ogg.tags, [0xF8, 1], [0xF8, 2], [0xF8, 3]],
                              granules: [0, 0, 960, 1920, 2500])
        let s = try OggOpusDemuxer.demux(data: data)
        #expect(s.packets == [Data([0xF8, 1]), Data([0xF8, 2]), Data([0xF8, 3])])
        #expect(s.remainderSamples == 380)          // 2880 − 2500
        #expect(s.validSamples == 2500 - 312)
    }

    @Test func packetSpanningTwoPages() throws {
        let big = [UInt8(0xF8)] + [UInt8](repeating: 7, count: 299)   // 300 байт
        var bytes = Ogg.page(sequence: 0, granule: 0, headerType: 0x02, lacing: [19], body: opusHeadBytes())
        bytes += Ogg.page(sequence: 1, granule: 0, lacing: [16], body: Ogg.tags)
        bytes += Ogg.page(sequence: 2, granule: -1, lacing: [255], body: Array(big[0..<255]))
        bytes += Ogg.page(sequence: 3, granule: 960, headerType: 0x05, lacing: [45], body: Array(big[255...]))
        let s = try OggOpusDemuxer.demux(data: Data(bytes))
        #expect(s.packets == [Data(big)])
        #expect(s.remainderSamples == 0)
    }

    @Test func vorbisIsRejected() {
        let vorbis = [UInt8(0x01)] + Array("vorbis".utf8) + [UInt8](repeating: 0, count: 23)
        let data = Ogg.stream(packets: [vorbis], granules: [0])
        #expect(throws: PackError.badOpusHead) { _ = try OggOpusDemuxer.demux(data: data) }
    }

    @Test func badSyncIsMalformed() {
        do {
            _ = try OggOpusDemuxer.demux(data: Data("NotAnOggFile, definitely not one at all".utf8))
            Issue.record("ожидали ошибку")
        } catch PackError.malformedContainer {
            // ожидаемо
        } catch {
            Issue.record("не та ошибка: \(error)")
        }
    }

    @Test func fixtureFromFFmpeg() throws {
        let s = try OggOpusDemuxer.demux(url: Fixture.url("opus-10s.opus"))
        #expect(s.head.channels == 2)
        #expect(s.head.preSkip == 312)
        #expect(abs(s.validSamples - 480_000) <= 1)
    }

    @Test func remuxToCAF() throws {
        let dir = try makeTempDir()
        let out = dir.appendingPathComponent("ogg.caf")
        try CAFWriter.writeOpus(try OggOpusDemuxer.demux(url: Fixture.url("opus-10s.opus")), to: out)
        let seconds = try AudioDuration.seconds(of: out)
        #expect(abs(seconds - 10) <= 0.020)
    }

    private func malformed(_ data: Data, _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
        do {
            _ = try OggOpusDemuxer.demux(data: data)
            Issue.record("ожидали ошибку", sourceLocation: sourceLocation)
        } catch PackError.malformedContainer {
            // ожидаемо
        } catch {
            Issue.record("не та ошибка: \(error)", sourceLocation: sourceLocation)
        }
    }

    @Test func packetOf255BytesNeedsTerminatingZeroLacing() throws {
        let exact = [UInt8(0xF8)] + [UInt8](repeating: 9, count: 254)   // ровно 255 байт
        var bytes = Ogg.page(sequence: 0, granule: 0, headerType: 0x02, lacing: [19], body: opusHeadBytes())
        bytes += Ogg.page(sequence: 1, granule: 0, lacing: [16], body: Ogg.tags)
        bytes += Ogg.page(sequence: 2, granule: 960, headerType: 0x04, lacing: [255, 0], body: exact)
        let s = try OggOpusDemuxer.demux(data: Data(bytes))
        #expect(s.packets == [Data(exact)])
    }

    @Test func danglingPacketAtEndIsTruncation() {
        let big = [UInt8(0xF8)] + [UInt8](repeating: 7, count: 299)
        var bytes = Ogg.page(sequence: 0, granule: 0, headerType: 0x02, lacing: [19], body: opusHeadBytes())
        bytes += Ogg.page(sequence: 1, granule: 0, lacing: [16], body: Ogg.tags)
        bytes += Ogg.page(sequence: 2, granule: -1, headerType: 0x04, lacing: [255], body: Array(big[0..<255]))
        malformed(Data(bytes))
    }

    @Test func missingEOSIsTruncation() {
        let data = Ogg.stream(packets: [opusHeadBytes(), Ogg.tags, [0xF8, 1], [0xF8, 2]],
                              granules: [0, 0, 960, 1920], eos: false)
        malformed(data)
    }

    @Test func truncatedAtPageBoundaryIsDetected() throws {
        let full = try Data(contentsOf: Fixture.url("opus-10s.opus"))
        // Обрезка ровно по границе страницы: ищем 6-ю страницу.
        var starts: [Int] = []
        var i = 0
        let b = [UInt8](full)
        while i + 27 <= b.count, b[i..<i + 4].elementsEqual("OggS".utf8) {
            starts.append(i)
            let seg = Int(b[i + 26])
            i += 27 + seg + b[i + 27..<i + 27 + seg].reduce(0) { $0 + Int($1) }
        }
        #expect(starts.count > 8)
        malformed(full.prefix(starts[6]))
    }

    @Test func sequenceGapIsMalformed() {
        var bytes = Ogg.page(sequence: 0, granule: 0, headerType: 0x02, lacing: [19], body: opusHeadBytes())
        bytes += Ogg.page(sequence: 1, granule: 0, lacing: [16], body: Ogg.tags)
        bytes += Ogg.page(sequence: 2, granule: 960, lacing: [2], body: [0xF8, 1])
        bytes += Ogg.page(sequence: 4, granule: 1920, headerType: 0x04, lacing: [2], body: [0xF8, 2])   // 3 потеряна
        malformed(Data(bytes))
    }

    @Test func orphanContinuationIsMalformed() {
        var bytes = Ogg.page(sequence: 0, granule: 0, headerType: 0x02, lacing: [19], body: opusHeadBytes())
        bytes += Ogg.page(sequence: 1, granule: 0, lacing: [16], body: Ogg.tags)
        bytes += Ogg.page(sequence: 2, granule: 960, headerType: 0x05, lacing: [2], body: [0xF8, 1])   // продолжать нечего
        malformed(Data(bytes))
    }

    @Test func foreignSerialPagesAreSkipped() throws {
        var bytes = Ogg.page(serial: 1, sequence: 0, granule: 0, headerType: 0x02, lacing: [19], body: opusHeadBytes())
        bytes += Ogg.page(serial: 99, sequence: 0, granule: 0, headerType: 0x02, lacing: [3], body: [1, 2, 3])
        bytes += Ogg.page(serial: 1, sequence: 1, granule: 0, lacing: [16], body: Ogg.tags)
        bytes += Ogg.page(serial: 99, sequence: 1, granule: 5, headerType: 0x04, lacing: [2], body: [9, 9])
        bytes += Ogg.page(serial: 1, sequence: 2, granule: 960, headerType: 0x04, lacing: [2], body: [0xF8, 1])
        let s = try OggOpusDemuxer.demux(data: Data(bytes))
        #expect(s.packets == [Data([0xF8, 1])])
    }

    @Test func headersOnlyIsMalformed() {
        malformed(Ogg.stream(packets: [opusHeadBytes(), Ogg.tags], granules: [0, 0]))
    }
}
