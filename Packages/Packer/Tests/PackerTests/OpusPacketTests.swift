import Foundation
import Testing
@testable import Packer

struct OpusHeadTests {
    @Test func parsesStereoHead() throws {
        let head = try OpusHead(parsing: Data(opusHeadBytes(channels: 2, preSkip: 312, rate: 44_100, gain: -256)))
        #expect(head.channels == 2)
        #expect(head.preSkip == 312)
        #expect(head.inputSampleRate == 44_100)
        #expect(head.outputGainQ8 == -256)
        #expect(head.mappingFamily == 0)
        #expect(head.raw.count == 19)
    }

    @Test func rejectsWrongMagic() {
        let bytes = Array("OpusTags".utf8) + [UInt8](repeating: 0, count: 11)
        #expect(throws: PackError.badOpusHead) { _ = try OpusHead(parsing: Data(bytes)) }
    }

    @Test func rejectsTruncated() {
        #expect(throws: PackError.badOpusHead) { _ = try OpusHead(parsing: Data(Array("OpusHead".utf8))) }
    }

    @Test func rejectsSurround() {
        #expect(throws: PackError.unsupportedChannels(6)) { _ = try OpusHead(parsing: Data(opusHeadBytes(channels: 6))) }
    }

    @Test func rejectsNonZeroMappingFamily() {
        var bytes = opusHeadBytes(channels: 2)
        bytes[bytes.count - 1] = 1
        do {
            _ = try OpusHead(parsing: Data(bytes))
            Issue.record("family 1 должна бросать")
        } catch PackError.malformedContainer {
        } catch { Issue.record("не тот тип ошибки: \(error)") }
    }
}

struct OpusTOCTests {
    @Test func frameSizesFromRFC6716() throws {
        #expect(try OpusTOC.samples(in: Data([0xF8])) == 960)         // config 31 (CELT FB 20 мс), code 0
        #expect(try OpusTOC.samples(in: Data([0xE0])) == 120)         // config 28 (CELT FB 2,5 мс)
        #expect(try OpusTOC.samples(in: Data([0x18])) == 2880)        // config 3 (SILK NB 60 мс)
        #expect(try OpusTOC.samples(in: Data([0x68])) == 960)         // config 13 (Hybrid SWB 20 мс)
        #expect(try OpusTOC.samples(in: Data([0xF9])) == 1920)        // code 1: два кадра
        #expect(try OpusTOC.samples(in: Data([0xFB, 0x03])) == 2880)  // code 3: три кадра
    }

    @Test func rejectsInvalidFrameCount() {
        do {
            _ = try OpusTOC.samples(in: Data([0xFB, 0x00]))
            Issue.record("M = 0 должен бросать")
        } catch PackError.malformedContainer {
        } catch { Issue.record("не тот тип ошибки: \(error)") }
        do {
            _ = try OpusTOC.samples(in: Data([0x1B, 0x03]))
            Issue.record("180 мс должно бросать")
        } catch PackError.malformedContainer {
        } catch { Issue.record("не тот тип ошибки: \(error)") }
    }

    @Test func emptyPacketThrows() {
        #expect(throws: PackError.emptyPacket) { _ = try OpusTOC.samples(in: Data()) }
    }

    @Test func worksOnDataSlices() throws {
        let whole = Data([0x00, 0xFB, 0x02])
        #expect(try OpusTOC.samples(in: whole.dropFirst()) == 1920)
    }
}

struct OpusStreamTests {
    @Test func validSamplesSubtractPreSkipAndRemainder() throws {
        let stream = OpusStream(
            head: try OpusHead(parsing: Data(opusHeadBytes(preSkip: 312))),
            packets: Array(repeating: Data([0xF8]), count: 3),
            samplesPerPacket: [960, 960, 960],
            remainderSamples: 100
        )
        #expect(stream.totalSamples == 2880)
        #expect(stream.validSamples == 2468)
        #expect(abs(stream.durationSeconds - 2468.0 / 48_000) < 1e-12)
    }
}
