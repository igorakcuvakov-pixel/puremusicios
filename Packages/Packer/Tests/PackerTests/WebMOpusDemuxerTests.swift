import Foundation
import Testing
@testable import Packer

struct WebMOpusDemuxerTests {
    /// Три пакета по 960; у последнего DiscardPadding 13,5 мс = 648 сэмплов.
    private var threePackets: [UInt8] {
        EBML.simpleBlock([0xF8, 1, 2]) + EBML.simpleBlock([0xF8, 3])
            + EBML.blockGroup([0xF8, 4], discardPaddingNs: 13_500_000)
    }

    @Test func simpleBlocksAndDiscardPadding() throws {
        let s = try WebMOpusDemuxer.demux(data: EBML.webm(clusterBody: threePackets))
        #expect(s.packets == [Data([0xF8, 1, 2]), Data([0xF8, 3]), Data([0xF8, 4])])
        #expect(s.samplesPerPacket == [960, 960, 960])
        #expect(s.head.preSkip == 312)
        #expect(s.remainderSamples == 648)
        #expect(s.validSamples == 2880 - 312 - 648)
    }

    @Test func unknownSizeClusterRunsToSegmentEnd() throws {
        let s = try WebMOpusDemuxer.demux(data: EBML.webm(clusterBody: threePackets, unknownSizeCluster: true))
        #expect(s.packets.count == 3)
        #expect(s.remainderSamples == 648)
    }

    @Test func lacingIsRejected() {
        let data = EBML.webm(clusterBody: EBML.simpleBlock([0xF8, 1], flags: 0x82))
        #expect(throws: PackError.unsupportedLacing) { _ = try WebMOpusDemuxer.demux(data: data) }
    }

    @Test func vorbisFileHasNoOpusTrack() {
        let data = EBML.webm(codec: "A_VORBIS", clusterBody: EBML.simpleBlock([0x01]))
        #expect(throws: PackError.noOpusTrack) { _ = try WebMOpusDemuxer.demux(data: data) }
    }

    @Test func garbageIsMalformed() throws {
        do {
            _ = try WebMOpusDemuxer.demux(url: Fixture.url("garbage.webm"))
            Issue.record("ожидали ошибку")
        } catch PackError.malformedContainer {
            // ожидаемо
        }
    }

    @Test func truncatedFileIsMalformed() throws {
        let whole = EBML.webm(clusterBody: threePackets)
        do {
            _ = try WebMOpusDemuxer.demux(data: whole.prefix(whole.count - 5))
            Issue.record("ожидали ошибку")
        } catch PackError.malformedContainer {
            // ожидаемо
        }
    }

    /// Файл как у YouTube itag 251, сделан ffmpeg.
    @Test func youtubeLikeFixture() throws {
        let s = try WebMOpusDemuxer.demux(url: Fixture.url("opus251-10s.webm"))
        #expect(s.head.channels == 2)
        #expect(s.head.preSkip == 312)
        #expect(s.samplesPerPacket.allSatisfy { $0 == 960 })
        #expect(s.remainderSamples > 0)   // последний блок — BlockGroup с DiscardPadding
        #expect(abs(s.validSamples - 480_000) <= 1)
    }
}
