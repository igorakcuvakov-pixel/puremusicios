import AVFoundation
import Core
import Packer
import Foundation
import Testing
@testable import Mashup

/// Подготовка клипа: отрезок, растяжение `AVAudioUnitTimePitch`, тон, пересэмплинг стемов, кэш.
@Suite(.serialized, .cleansTemp)
struct ClipRendererTests {
    let clicks = [1.0, 2.0, 3.0, 4.0, 5.0]

    func source(rate: Double = 48_000) throws -> URL {
        try TestAudio.writeClicks(to: TempFiles.url("src", suffix: ".caf"), seconds: 7, clicks: clicks, rate: rate)
    }

    @Test func unstretchedRegionIsCopiedSampleExact() throws {
        let src = try source()
        let renderer = ClipRenderer(cacheDirectory: TempFiles.url("clips"))
        let key = ClipAudioKey(fileVersionID: "v", stems: nil, inSeconds: 0.5, outSeconds: 4.5, rate: 1, pitchSemitones: 0)
        let url = try renderer.render(key, sources: [src], title: "A")
        let (out, rate) = try TestAudio.readLeft(url)
        let (whole, _) = try TestAudio.readLeft(src)
        #expect(rate == 48_000)
        #expect(out.count == 192_000)
        var maxDiff: Float = 0
        for i in 0..<out.count { maxDiff = max(maxDiff, abs(out[i] - whole[24_000 + i])) }
        #expect(maxDiff < 1e-4)
    }

    /// Ускорение на 5 %: длина = отрезок / 1,05, атаки — на (t − in)/1,05 ± 10 мс (задержку растягиватель
    /// компенсирует сам).
    @Test func stretchedClipKeepsOnsetsInPlace() throws {
        let src = try source()
        let renderer = ClipRenderer(cacheDirectory: TempFiles.url("clips"))
        for (rate, pitch) in [(1.05, 0), (0.92, 0), (1.0, 2), (1.04, -3)] {
            let key = ClipAudioKey(fileVersionID: "v", stems: nil, inSeconds: 0.5, outSeconds: 5.5, rate: rate,
                                   pitchSemitones: pitch)
            let (out, _) = try TestAudio.readLeft(try renderer.render(key, sources: [src], title: "A"))
            #expect(out.count == Int((5 * 48_000 / rate).rounded()))
            let found = TestAudio.onsets(out, rate: 48_000, threshold: 0.15)
            let expected = clicks.filter { $0 > 0.5 && $0 < 5.5 }.map { ($0 - 0.5) / rate }
            #expect(found.count == expected.count, "rate \(rate) pitch \(pitch): \(found)")
            for (f, e) in zip(found, expected) {
                #expect(abs(f - e) < 0.010, "rate \(rate) pitch \(pitch): \(f) vs \(e)")
            }
        }
    }

    /// Стем 44,1 кГц: на выходе 48 кГц, атаки на месте; сумма двух источников.
    @Test func stemsAreResampledAndSummed() throws {
        let a = try TestAudio.writeClicks(to: TempFiles.url("stem-a", suffix: ".caf"), seconds: 4, clicks: [1.0],
                                          rate: 44_100, amplitude: 0.4)
        let b = try TestAudio.writeClicks(to: TempFiles.url("stem-b", suffix: ".caf"), seconds: 4, clicks: [2.0],
                                          rate: 44_100, amplitude: 0.4)
        let renderer = ClipRenderer(cacheDirectory: TempFiles.url("clips"))
        let key = ClipAudioKey(fileVersionID: "v", stems: ["vocals", "drums"], inSeconds: 0, outSeconds: 3, rate: 1,
                               pitchSemitones: 0)
        let (out, rate) = try TestAudio.readLeft(try renderer.render(key, sources: [a, b], title: "A"))
        #expect(rate == 48_000)
        #expect(out.count == 144_000)
        let found = TestAudio.onsets(out, rate: 48_000, threshold: 0.1)
        #expect(found.count == 2)
        #expect(abs(found[0] - 1) < 0.002 && abs(found[1] - 2) < 0.002)
    }

    @Test func secondRenderComesFromCache() throws {
        let src = try source()
        let renderer = ClipRenderer(cacheDirectory: TempFiles.url("clips"))
        let key = ClipAudioKey(fileVersionID: "v", stems: nil, inSeconds: 0, outSeconds: 2, rate: 1.02, pitchSemitones: 1)
        #expect(renderer.cachedURL(key) == nil)
        let first = try renderer.render(key, sources: [src], title: "A")
        #expect(renderer.cachedURL(key) == first)
        // источника больше нет — из кэша всё равно отдаётся
        try FileManager.default.removeItem(at: src)
        #expect(try renderer.render(key, sources: [src], title: "A") == first)
        // другой тон — другой ключ
        var other = key
        other.pitchSemitones = 2
        #expect(other.cacheFileName != key.cacheFileName)
    }

    @Test func unreadableSourceIsAnHonestError() throws {
        let renderer = ClipRenderer(cacheDirectory: TempFiles.url("clips"))
        let missing = TempFiles.url("nope", suffix: ".caf")
        let key = ClipAudioKey(fileVersionID: "v", stems: nil, inSeconds: 0, outSeconds: 1, rate: 1, pitchSemitones: 0)
        #expect {
            try renderer.render(key, sources: [missing], title: "Песня")
        } throws: { error in
            guard case MashupError.unreadableSource(let title, _) = error else { return false }
            return title == "Песня"
        }
        #expect(MashupError.stemsNotReady(title: "Песня").localizedDescription
                == "Стемы «Песня» ещё не готовы — сначала разделите трек")
    }

    @Test func trimCacheRemovesOldestFirstButKeepsTheProject() throws {
        let dir = TempFiles.url("clips")
        let renderer = ClipRenderer(cacheDirectory: dir)
        let src = try source()
        var urls: [URL] = []
        for i in 0..<3 {
            let key = ClipAudioKey(fileVersionID: "v", stems: nil, inSeconds: Double(i), outSeconds: Double(i) + 1,
                                   rate: 1, pitchSemitones: 0)
            let url = try renderer.render(key, sources: [src], title: "A")
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(i - 10))],
                                                  ofItemAtPath: url.path(percentEncoded: false))
            urls.append(url)
        }
        renderer.trimCache(capBytes: 1, keeping: [urls[0].lastPathComponent])
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false))
        #expect(left == [urls[0].lastPathComponent])
    }
}

/// Настоящий формат библиотеки: Opus в CAF после `Packer` — отрезок с середины, атаки на месте.
@Suite(.serialized, .cleansTemp)
struct LibraryFormatClipTests {
    @Test func opusCafRegionFromTheMiddleKeepsTiming() throws {
        let clicks = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0]
        let raw = try TestAudio.writeClicks(to: TempFiles.url("raw", suffix: ".caf"), seconds: 7.5, clicks: clicks)
        let source = SourceInfo(codec: .pcm, container: .caf, kbps: 3_072, lossless: true, sampleRate: 48_000)
        let packed = try Packer().pack(raw: raw, source: source, step: .default, outputBase: TempFiles.url("opus"))
        TempFiles.current?.add(packed.url)
        #expect(packed.codec == .opus)
        let renderer = ClipRenderer(cacheDirectory: TempFiles.url("clips"))
        for rate in [1.0, 1.06] {
            let key = ClipAudioKey(fileVersionID: "v", stems: nil, inSeconds: 2.5, outSeconds: 6.5, rate: rate,
                                   pitchSemitones: 0)
            let (out, _) = try TestAudio.readLeft(try renderer.render(key, sources: [packed.url], title: "A"))
            #expect(out.count == Int((4 * 48_000 / rate).rounded()))
            let found = TestAudio.onsets(out, rate: 48_000, threshold: 0.15)
            let expected = [3.0, 4.0, 5.0, 6.0].map { ($0 - 2.5) / rate }
            #expect(found.count == expected.count, "rate \(rate): \(found)")
            for (f, e) in zip(found, expected) { #expect(abs(f - e) < 0.010, "rate \(rate): \(f) vs \(e)") }
        }
    }
}
