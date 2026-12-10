import AudioToolbox
import Foundation
import Testing
@testable import Packer

@Suite(.cleansTemp)
struct CAFInspectorTests {
    /// Что пишет сама Apple. Печатает всё, утверждает только очевидное.
    @Test func characterizeAppleOpusCAF() throws {
        let dir = try makeTempDir()
        let src = dir.appendingPathComponent("pink.wav")
        try DiagnosticSignals.writeWAV(channels: [DiagnosticSignals.pinkNoise(frames: 96_000, seed: 3),
                                                  DiagnosticSignals.pinkNoise(frames: 96_000, seed: 4)], to: src)
        let encoded = try OpusEncoder.encode(source: src, to: dir.appendingPathComponent("apple.caf"), kbps: 128)
        let info = try CAFInspector.inspect(encoded.url)
        let cookie = info.magicCookie.map { $0.map { String(format: "%02x", $0) }.joined(separator: " ") } ?? "none"
        print("CAF characterization: formatID=\(info.formatID) fpp=\(info.framesPerPacket) ch=\(info.channels) packets=\(info.packetCount) priming=\(info.primingFrames) remainder=\(info.remainderFrames) valid=\(info.validFrames) cookie=\(cookie)")
        #expect(info.formatID == kAudioFormatOpus)
        #expect(info.channels == 2)
        #expect(abs(info.validFrames - 96_000) <= 960)
    }

    /// Моно-вариант: cookie Apple для одного канала.
    @Test func characterizeAppleOpusCAFMono() throws {
        let dir = try makeTempDir()
        let src = dir.appendingPathComponent("pink-mono.wav")
        try DiagnosticSignals.writeWAV(channels: [DiagnosticSignals.pinkNoise(frames: 96_000, seed: 3)], to: src)
        let encoded = try OpusEncoder.encode(source: src, to: dir.appendingPathComponent("apple-mono.caf"), kbps: 64)
        let info = try CAFInspector.inspect(encoded.url)
        let cookie = info.magicCookie.map { $0.map { String(format: "%02x", $0) }.joined(separator: " ") } ?? "none"
        print("CAF characterization mono: formatID=\(info.formatID) fpp=\(info.framesPerPacket) ch=\(info.channels) packets=\(info.packetCount) priming=\(info.primingFrames) remainder=\(info.remainderFrames) valid=\(info.validFrames) cookie=\(cookie)")
        #expect(info.channels == 1)
        #expect(info.magicCookie == Data([0,0,8,0, 0,0,0xBB,0x80, 0,0,3,0xC0, 0xFF,0xFF,0xFC,0x18, 0,0,0,1, 0,0,0,0, 0,0,0,0]))
    }
}
