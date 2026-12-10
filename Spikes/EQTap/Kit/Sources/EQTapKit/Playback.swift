import AVFoundation
import CSpike
import Foundation

public enum SpikeError: Error, CustomStringConvertible {
    case noAudioTrack(String)
    case tapCreate(OSStatus)
    case notPlayable(String)

    public var description: String {
        switch self {
        case .noAudioTrack(let name): "нет аудиодорожки: \(name)"
        case .tapCreate(let status): "MTAudioProcessingTapCreate: \(status)"
        case .notPlayable(let label): "не играбелен: \(label)"
        }
    }
}

/// Отметка плеера: время хоста (cs_now), индекс текущего элемента и его currentTime.
public struct TimelineSample: Sendable {
    public let host: Double
    public let item: Int
    public let time: Double
}

@MainActor
public enum Playback {
    static var nextSerial: UInt32 = 1
    /// Слышно ли (по умолчанию нет: tap вызывается и с isMuted). EQTAP_AUDIBLE=1 или кнопки «слушать».
    public static var audible = ProcessInfo.processInfo.environment["EQTAP_AUDIBLE"] == "1"

    public static func serial() -> UInt32 {
        defer { nextSerial += 1 }
        return nextSerial
    }

    /// AVPlayerItem с tap спайка (serial != nil) или без. Захват элемента пишется с captureBase (−1 — не писать).
    public static func item(_ asset: AVURLAsset, serial: UInt32?, mode: cs_mode,
                            captureBase: Int64 = -1) async throws -> AVPlayerItem {
        let item = AVPlayerItem(asset: asset)
        guard let serial else { return item }
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw SpikeError.noAudioTrack(asset.url.lastPathComponent)
        }
        cs_set_capture_base(serial, captureBase)
        var ref: Unmanaged<MTAudioProcessingTap>?
        let status = cs_tap_create(serial, mode, &ref)
        guard status == noErr, let tap = ref?.takeRetainedValue() else { throw SpikeError.tapCreate(status) }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        item.audioMix = mix
        return item
    }

    /// Играть очередь не дольше seconds (или пока не кончится), отмечая время 200 раз в секунду.
    public static func play(_ items: [AVPlayerItem], seconds: Double,
                            onTick: (Double, AVQueuePlayer) -> Void = { _, _ in }) async -> [TimelineSample] {
        let player = AVQueuePlayer(items: items)
        player.isMuted = !audible
        player.actionAtItemEnd = .advance
        let ids = items.map(ObjectIdentifier.init)
        var samples: [TimelineSample] = []
        player.play()
        let start = cs_now()
        while cs_now() - start < seconds {
            let now = cs_now()
            if let current = player.currentItem, let index = ids.firstIndex(of: ObjectIdentifier(current)) {
                let t = player.currentTime().seconds
                if t.isFinite { samples.append(TimelineSample(host: now, item: index, time: t)) }
            } else if player.items().isEmpty {
                break
            }
            onTick(now - start, player)
            try? await Task.sleep(for: .milliseconds(5))
        }
        player.pause()
        player.removeAllItems()
        return samples
    }

    /// y = a·x + b по МНК.
    static func fit(_ points: [(x: Double, y: Double)]) -> (a: Double, b: Double)? {
        guard points.count >= 10 else { return nil }
        let n = Double(points.count)
        let mx = points.map(\.x).reduce(0, +) / n
        let my = points.map(\.y).reduce(0, +) / n
        var sxy = 0.0
        var sxx = 0.0
        for p in points {
            sxy += (p.x - mx) * (p.y - my)
            sxx += (p.x - mx) * (p.x - mx)
        }
        guard sxx > 0 else { return nil }
        let a = sxy / sxx
        return (a, my - a * mx)
    }

    static func log() -> [cs_log_entry] {
        let n = Int(cs_log_count())
        guard n > 0, let base = cs_log() else { return [] }
        return Array(UnsafeBufferPointer(start: base, count: n))
    }

    static func capture(_ range: Range<Int>) -> [Float] {
        guard let base = cs_capture(0) else { return [] }
        return Array(UnsafeBufferPointer(start: base + range.lowerBound, count: range.count))
    }
}

/// RBJ low shelf с Q и эталонная непрерывная секция (double).
public enum SpikeDSP {
    public static func lowShelf(freq: Double, gainDB: Double, q: Double, fs: Double) -> [Double] {
        let a = pow(10, gainDB / 40), w = 2 * Double.pi * freq / fs, cw = cos(w), alpha = sin(w) / (2 * q)
        let sa = a.squareRoot()
        let b0 = a * ((a + 1) - (a - 1) * cw + 2 * sa * alpha)
        let b1 = 2 * a * ((a - 1) - (a + 1) * cw)
        let b2 = a * ((a + 1) - (a - 1) * cw - 2 * sa * alpha)
        let a0 = (a + 1) + (a - 1) * cw + 2 * sa * alpha
        let a1 = -2 * ((a - 1) + (a + 1) * cw)
        let a2 = (a + 1) + (a - 1) * cw - 2 * sa * alpha
        return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
    }

    public static func filter(_ x: [Float], coeffs c: [Double], gainDB: Double) -> [Float] {
        let g = pow(10, gainDB / 20)
        var z1 = 0.0, z2 = 0.0
        return x.map { sample in
            let v = Double(sample)
            let y = c[0] * v + z1
            z1 = c[1] * v - c[3] * y + z2
            z2 = c[2] * v - c[4] * y
            return Float(y * g)
        }
    }
}
