import AVFoundation
import CEQ
import Equalizer
import Packer
import Testing

/// Tap через AVAssetReaderAudioMixOutput: audioTapProcessor работает и при чтении (проверено на macOS 2026-12-06).
@Suite(.serialized)
struct TapTests {
    /// AAC 44,1 кГц, 2 канала, 10 с из пакета Packer.
    static let fixture = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Packer/Tests/PackerTests/Fixtures/aac-10s.m4a")

    /// Декодировать в float32 по каналам; makeMix получает аудиодорожку того же ассета.
    func decode(makeMix: ((AVAssetTrack) throws -> AVAudioMix)? = nil) async throws -> [[Float]] {
        let asset = AVURLAsset(url: Self.fixture)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        output.audioMix = try makeMix?(track)
        reader.add(output)
        reader.startReading()
        var interleaved: [Float] = []
        var channels = 2
        while let sample = output.copyNextSampleBuffer() {
            if let format = CMSampleBufferGetFormatDescription(sample),
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format) {
                channels = Int(asbd.pointee.mChannelsPerFrame)
            }
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var chunk = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
            _ = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            interleaved += chunk
        }
        #expect(reader.status == .completed)
        return (0..<channels).map { c in stride(from: c, to: interleaved.count, by: channels).map { interleaved[$0] } }
    }

    /// AVAudioMix с tap движка — то же, что сделает EQEngine.makeAudioMix.
    func tapMix(_ engine: OpaquePointer, itemGainDB: Float) -> (AVAssetTrack) throws -> AVAudioMix {
        { track in
            var ref: Unmanaged<MTAudioProcessingTap>?
            let status = eq_tap_create(engine, itemGainDB, .nan, &ref)
            try #require(status == noErr)
            let tap = try #require(ref).takeRetainedValue()
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.audioTapProcessor = tap
            let mix = AVMutableAudioMix()
            mix.inputParameters = [parameters]
            return mix
        }
    }

    /// Задержка лимитера истинного пика на 44,1 кГц.
    static let lag44 = Int(eq_processing_latency_frames(44_100))

    /// Тождество и громкость трека −6 дБ: выход = вход × 0,5012, кадр в кадр после задержки лимитера.
    @Test func tapAppliesTrackGain() async throws {
        let engine = makeEngine([])
        let plain = try await decode()
        let tapped = try await decode(makeMix: tapMix(engine, itemGainDB: -6))
        #expect(tapped[0].count == plain[0].count)
        #expect(maxAbsDiff(tapped[0], delayed(plain[0].map { $0 * 0.5011872 }, by: Self.lag44)) <= 1e-5)
        #expect(maxAbsDiff(tapped[1], delayed(plain[1].map { $0 * 0.5011872 }, by: Self.lag44)) <= 1e-5)
    }

    /// Example A на 44,1 кГц: tap считает коэффициенты под fs из prepare.
    @Test func tapRunsExampleAAt44k() async throws {
        let engine = makeEngine(ExampleA.all, gainDB: -10.566)
        let plain = try await decode()
        let tapped = try await decode(makeMix: tapMix(engine, itemGainDB: -5.1))
        let reference = offline(ExampleA.all, plain, fs: 44_100, gainDB: -15.666)
        #expect(DiagnosticSignals.snrDB(reference: reference.map { delayed($0, by: Self.lag44) }, test: tapped) >= 70)
        #expect(eq_engine_status(engine).last_sample_rate == 44_100)
        #expect(eq_engine_status(engine).last_mode == EQ_MODE_FULL.rawValue)
    }

    /// AVAudioMix отпущен → finalize: живых tap этого движка 0.
    @Test func tapIsFinalizedWhenMixIsReleased() async throws {
        let engine = makeEngine([])
        _ = try await decode(makeMix: tapMix(engine, itemGainDB: 0))
        var live = eq_engine_status(engine).live_taps
        for _ in 0..<40 where live != 0 {
            try await Task.sleep(for: .milliseconds(50))
            live = eq_engine_status(engine).live_taps
        }
        #expect(live == 0)
    }
}

struct ABTests {
    func make(_ a: [Float], _ b: [Float]) -> OpaquePointer {
        let first = ChannelBuffer([a, a])
        let second = ChannelBuffer([b, b])
        return first.withConstPointers { pa in
            second.withConstPointers { pb in eq_ab_create(pa, pb, 2, Int32(a.count), 48_000)! }
        }
    }

    /// A↔B — линейный кроссфейд 15 мс (720 кадров).
    @Test func switchTakes15ms() {
        let ab = make([Float](repeating: 0.5, count: 48_000), [Float](repeating: 0, count: 48_000))
        defer { eq_ab_destroy(ab) }
        let out = ChannelBuffer(channels: 2, frames: 2_000)
        out.withPointers { eq_ab_render(ab, $0, 2, 480) }
        #expect(out[0][479] == 0.5)
        eq_ab_select(ab, 1)
        out.withPointers(offset: 480) { eq_ab_render(ab, $0, 2, 1_520) }
        #expect(abs(out[0][480 + 359] - 0.25) <= 1e-3)
        #expect(abs(out[0][480 + 719]) <= 1e-6)
        #expect(eq_ab_mix(ab) == 1)
    }

    /// Петля: после конца — с seam (50 мс = 2400 кадров); шов сохраняет мощность.
    @Test func loopSeam() {
        let noise = (0..<9_600).map { _ in Float.random(in: -0.5...0.5) }
        let ab = make(noise, noise)
        defer { eq_ab_destroy(ab) }
        let out = ChannelBuffer(channels: 2, frames: 9_610)
        out.withPointers { eq_ab_render(ab, $0, 2, 9_610) }
        #expect(eq_ab_position(ab) == 2_410)
        func rms(_ range: Range<Int>) -> Double {
            10 * log10(range.reduce(0.0) { $0 + Double(out[0][$1] * out[0][$1]) } / Double(range.count))
        }
        #expect(abs(rms(7_200..<9_600) - rms(0..<7_200)) <= 1)
        #expect(out[0][9_600] == noise[2_400])                       // после шва — продолжение с 50 мс
    }
}
