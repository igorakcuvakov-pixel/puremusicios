import AVFoundation
import CPlayer
import Foundation
import Core
@testable import Player

/// План 12: фикстуры переходов — CAF float32 48 кГц с заданными кадрами, элементы движка над ними, чтение хвоста.
enum TransitionFixtures {
    /// CAF (LPCM float32, 48 кГц, 2 канала): кадр i обоих каналов — fill(i).
    static func writeCAF(_ url: URL, frames: Int, fill: (Int) -> Float) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for c in 0..<2 {
            let p = buffer.floatChannelData![c]
            for i in 0..<frames { p[i] = fill(i) }
        }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000.0,
                                       AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32,
                                       AVLinearPCMIsFloatKey: true]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
                                   interleaved: false)
        try file.write(from: buffer)
    }

    /// Постоянный уровень value в Music/<id>.caf библиотеки paths.
    static func writeDC(_ paths: StoragePaths, _ id: String, seconds: Double, value: Float) throws {
        try writeCAF(paths.musicDir.appending(path: "\(id).caf"), frames: Int(seconds * 48_000)) { _ in value }
    }

    /// Элемент движка над Music/<id>.caf: громкость 0 дБ (узел без обработчика ставит 1,0 — выход равен смеси).
    static func item(_ token: UInt64, _ id: String, paths: StoragePaths, peakDB: Double?,
                     crossfade: Crossfade? = nil) -> LocalEngine.Item {
        var item = LocalEngine.Item(token: token, trackID: id, url: paths.musicDir.appending(path: "\(id).caf"),
                                    gainDB: 0, peakDB: peakDB)
        item.crossfade = crossfade
        return item
    }

    /// frames кадров хвоста (канал 0) кусками по 16 384, как их берёт `pump`.
    static func readTail(_ tail: any TailSource, frames: Int) -> [Float] {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384)!
        var out: [Float] = []
        while out.count < frames {
            let n = min(16_384, frames - out.count)
            tail.read(into: buffer, count: n)
            out += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: n)
        }
        return out
    }
}

/// Выход узла движка (`pl_debug_capture`): канал 0 по кадрам плеера [0, capacity); NaN — кадр не отрисован.
/// Новый старт плеера (пауза → продолжение) пишет с кадра 0 заново.
final class NodeCapture: @unchecked Sendable {
    let capacity: Int
    private let buffer: UnsafeMutablePointer<Float>
    private let render: RenderState

    init(_ engine: LocalEngine, frames: Int) {
        capacity = frames
        buffer = .allocate(capacity: frames)
        render = engine.render
        clear()
        pl_debug_capture(render.raw, buffer, Int64(frames))
    }

    func clear() { buffer.update(repeating: .nan, count: capacity) }

    subscript(i: Int) -> Float { buffer[i] }

    func stop() { pl_debug_capture(render.raw, nil, 0) }

    deinit {
        pl_debug_capture(render.raw, nil, 0)
        buffer.deallocate()
    }
}
