import AVFoundation
import AudioToolbox
import Testing
@testable import Packer

@Suite(.cleansTemp)
struct CAFWriterTests {
    @Test(arguments: [OpusCookieMode.none, .apple])
    func cookieModeIsHonored(mode: OpusCookieMode) throws {
        let dir = try makeTempDir()
        let stream = try WebMOpusDemuxer.demux(url: Fixture.url("opus251-10s.webm"))
        let out = dir.appendingPathComponent("cookie.caf")
        try CAFWriter.writeOpus(stream, to: out, cookieMode: mode)
        let info = try CAFInspector.inspect(out)
        let expected: Data? = switch mode {
        case .none: nil
        case .opusHead: stream.head.raw
        case .apple: Data([0,0,8,0, 0,0,0xBB,0x80, 0,0,3,0xC0, 0xFF,0xFF,0xFC,0x18, 0,0,0,2, 0,0,0,0, 0,0,0,0])
        }
        #expect(info.magicCookie == expected)
        #expect(info.framesPerPacket == 960)
        #expect(info.packetCount == Int64(stream.packets.count))
    }

    @Test func variableFrameDurationsAreRejected() throws {
        let head = try OpusHead(parsing: Data(opusHeadBytes()))
        let stream = OpusStream(head: head, packets: [Data([0xF8]), Data([0xF0])],
                                samplesPerPacket: [960, 480], remainderSamples: 0)
        let dir = try makeTempDir()
        do {
            try CAFWriter.writeOpus(stream, to: dir.appendingPathComponent("v.caf"))
            Issue.record("ожидали ошибку")
        } catch PackError.malformedContainer {
            // ожидаемо
        }
    }

    @Test func packetDurationCountMismatchIsRejected() throws {
        let head = try OpusHead(parsing: Data(opusHeadBytes()))
        let stream = OpusStream(head: head, packets: [Data([0xF8]), Data([0xF8]), Data([0xF8])],
                                samplesPerPacket: [960, 960], remainderSamples: 0)
        let dir = try makeTempDir()
        #expect(throws: PackError.malformedContainer("Opus: packet/duration count mismatch")) {
            try CAFWriter.writeOpus(stream, to: dir.appendingPathComponent("m.caf"))
        }
    }

    /// Находка характеризации: Apple отвергает cookie «OpusHead» (PacketTableInfo → -50), режим не годится.
    @Test func opusHeadCookieIsRejectedByCoreAudio() throws {
        let dir = try makeTempDir()
        let stream = try WebMOpusDemuxer.demux(url: Fixture.url("opus251-10s.webm"))
        #expect {
            try CAFWriter.writeOpus(stream, to: dir.appendingPathComponent("h.caf"), cookieMode: .opusHead)
        } throws: { error in
            guard case PackError.coreAudio(let status, let call) = error else { return false }
            return status == -50 && call == "PacketTableInfo"
        }
    }

    /// Страж `ReserveDuration`: без резерва `free` раздувал файл на ~31 КБ.
    @Test func remuxOverheadIsSmall() throws {
        let dir = try makeTempDir()
        let stream = try WebMOpusDemuxer.demux(url: Fixture.url("opus251-10s.webm"))
        let out = dir.appendingPathComponent("overhead.caf")
        try CAFWriter.writeOpus(stream, to: out)
        let payload = stream.packets.reduce(0) { $0 + $1.count }
        let size = try FileSize.bytes(out)
        print("CAF remux overhead: file=\(size) payload=\(payload) overhead=\(size - Int64(payload))")
        #expect(size - Int64(payload) < 8_192)
    }

    /// Шлюз S2 (Mac) и §7.1: WebM → CAF без перекодирования, звучит как эталон ffmpeg.
    @Test func s2RemuxMatchesFFmpegReference() async throws {
        let dir = try makeTempDir()
        let stream = try WebMOpusDemuxer.demux(url: Fixture.url("opus251-10s.webm"))
        let out = dir.appendingPathComponent("remux.caf")
        try CAFWriter.writeOpus(stream, to: out)

        let info = try CAFInspector.inspect(out)
        #expect(info.formatID == kAudioFormatOpus)
        #expect(info.primingFrames == 312)
        #expect(info.validFrames == Int64(stream.validSamples))
        let seconds = try AudioDuration.seconds(of: out)
        #expect(abs(seconds - 10.0) <= 0.020)

        let ours = try DiagnosticSignals.decodeAll(out)
        let reference = try DiagnosticSignals.decodeAll(Fixture.url("ref-opus251-10s.wav"))
        #expect(abs(ours[0].count - reference[0].count) <= 960)
        let snr = DiagnosticSignals.snrDB(reference: reference, test: ours)
        print("S2 mac: \(String(format: "%.4f", seconds)) s, SNR \(String(format: "%.1f", snr)) dB, frames \(ours[0].count) vs ref \(reference[0].count)")
        #expect(snr > 30)

        let playable = try await AVURLAsset(url: out).load(.isPlayable)
        #expect(playable)
    }
    /// Cookie `.apple` на моно и на кадрах 2,5/10/60 мс: priming, длительность, SNR к эталону ffmpeg.
    @Test(arguments: ["opus-mono-5s", "opus-fd2.5-5s", "opus-fd10-5s", "opus-fd60-5s"])
    func remuxVariantsMatchReference(name: String) throws {
        let dir = try makeTempDir()
        let stream = try WebMOpusDemuxer.demux(url: Fixture.url("\(name).webm"))
        let out = dir.appendingPathComponent("variant.caf")
        try CAFWriter.writeOpus(stream, to: out)

        let info = try CAFInspector.inspect(out)
        #expect(info.primingFrames == Int64(stream.head.preSkip))
        let seconds = try AudioDuration.seconds(of: out)
        #expect(abs(seconds - 5.0) <= 0.020)

        let ours = try DiagnosticSignals.decodeAll(out)
        let reference = try DiagnosticSignals.decodeAll(Fixture.url("ref-\(name).wav"))
        #expect(abs(ours[0].count - reference[0].count) <= 960)
        let snr = DiagnosticSignals.snrDB(reference: reference, test: ours)
        print("variant \(name): \(String(format: "%.4f", seconds)) s, priming \(info.primingFrames) (preSkip \(stream.head.preSkip)), fpp \(info.framesPerPacket), SNR \(String(format: "%.1f", snr)) dB, frames \(ours[0].count) vs ref \(reference[0].count)")
        #expect(snr > 30)
    }
}
