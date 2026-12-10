import Foundation
import Testing
import Core
@testable import Packer

/// План 05 (в плане 19): отмена посреди упаковки, demux по кускам = demux целиком, CAF пачками = прежний CAF.
@Suite(.cleansTemp)
struct PackCancelTests {
    /// Отмена сразу после demux (0) и между кусками PCM (2): PackError.cancelled, недописанного файла нет.
    @Test(arguments: [0, 2])
    func cancelledPackLeavesNoFile(after checks: Int) throws {
        let base = TempFiles.url("cancel")
        let raw = try Fixture.url("opus251-10s.webm")
        var seen = 0
        #expect(throws: PackError.cancelled) {
            try Packer().pack(raw: raw, source: .yt251, step: .transparent, outputBase: base, isCancelled: {
                seen += 1
                return seen > checks
            })
        }
        #expect(seen == checks + 1)
        #expect(!FileManager.default.fileExists(
            atPath: FileNaming.temporaryURL(base: base, ext: "caf").path(percentEncoded: false)))
    }

    /// Никто не отменял — упаковка та же, что без флага: проверка зовётся, но ничего не меняет.
    @Test func uncancelledPackIsUnchanged() throws {
        let raw = try Fixture.url("opus251-10s.webm")
        var checks = 0
        let packed = try Packer().pack(raw: raw, source: .yt251, step: .transparent, outputBase: TempFiles.url("plain"),
                                       isCancelled: {
                                           checks += 1
                                           return false
                                       })
        #expect(checks > 2 && abs(packed.durationSeconds - 10) < 0.05)
    }

    /// Файл кусками = целиком: те же пакеты и тот же хвост (ffmpeg — Cues в конце; YouTube — голова с Cues и
    /// DiscardPadding в последнем кластере); обрыв — malformedContainer.
    @Test func chunkedDemuxMatchesWholeFile() throws {
        let url = try Fixture.url("opus251-10s.webm")
        let whole = try WebMOpusDemuxer.demux(data: Data(contentsOf: url))
        let chunked = try WebMOpusDemuxer.demux(url: url)
        #expect(chunked.packets == whole.packets && chunked.remainderSamples == whole.remainderSamples)
        #expect(chunked.head == whole.head)
        let cut = TempFiles.url("cut", suffix: ".webm")
        try Data(contentsOf: url).prefix(120_000).write(to: cut)
        #expect(throws: PackError.self) { try WebMOpusDemuxer.demux(url: cut) }
    }

    /// Больше одной пачки пакетов (2048) — CAF тот же, что одной записью: длительность и пакеты сходятся.
    @Test func batchedCAFKeepsEveryPacket() throws {
        let stream = try WebMOpusDemuxer.demux(url: Fixture.url("opus251-10s.webm"))
        var long = stream
        for _ in 0..<4 { long.packets += stream.packets; long.samplesPerPacket += stream.samplesPerPacket }
        #expect(long.packets.count > CAFWriter.batchPackets)
        let out = TempFiles.url("batched", suffix: ".caf")
        try CAFWriter.writeOpus(long, to: out)
        let seconds = try AudioDuration.seconds(of: out)
        #expect(abs(seconds - Double(long.validSamples) / 48_000) < 0.001)
    }
}
