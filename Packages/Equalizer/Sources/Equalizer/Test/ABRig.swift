import AVFoundation
import CEQ

/// Указатель на стенд для рендер-блока (§3.8): блок только зовёт C.
struct ABHandle: @unchecked Sendable {
    let state: OpaquePointer
}

/// Стенд A/B: петля 10 с с швом 50 мс, переключение A↔B 15 мс. Звук — `AVAudioEngine` + `AVAudioSourceNode`.
@MainActor
public final class ABRig {
    private let engine = AVAudioEngine()
    private var node: AVAudioSourceNode?
    private var handle: ABHandle?
    private let manual: Bool
    private let start: @MainActor (AVAudioEngine) throws -> Void

    /// manual: офлайн-рендер без устройства вывода (тесты).
    public init(manual: Bool = false) {
        self.manual = manual
        start = { try $0.start() }
    }

    /// Шов для тестов: запуск движка, который может отказать.
    init(manual: Bool, start: @escaping @MainActor (AVAudioEngine) throws -> Void) {
        self.manual = manual
        self.start = start
    }

    /// Загрузить пару и играть с начала, выбран A.
    public func load(a: [[Float]], b: [[Float]]) throws {
        stop()
        precondition(a.count == 2 && b.count == 2 && a[0].count == b[0].count)
        let state = ChannelBuffer(a).withConstPointers { pa in
            ChannelBuffer(b).withConstPointers { pb in eq_ab_create(pa, pb, 2, Int32(a[0].count), 48_000) }
        }
        guard let state else { throw ABRigError.create }
        let handle = ABHandle(state: state)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let node = Self.makeNode(handle, format: format)
        // Сразу во владение стенда: любой сбой ниже убирает их через stop() (M16: без утечки узла и состояния).
        self.handle = handle
        self.node = node
        do {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            if manual {
                try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
            }
            try start(engine)
        } catch {
            stop()
            throw error
        }
    }

    /// 0 — A, 1 — B.
    public func select(_ which: Int) {
        guard let handle else { return }
        eq_ab_select(handle.state, Int32(which))
    }

    public func pause() { engine.pause() }

    public func resume() throws { try engine.start() }

    public func stop() {
        engine.stop()
        if let node {
            engine.detach(node)
            self.node = nil
        }
        if manual { engine.disableManualRenderingMode() }
        if let handle {
            eq_ab_destroy(handle.state)
            self.handle = nil
        }
    }

    public var position: Int64 { handle.map { eq_ab_position($0.state) } ?? 0 }

    /// Пара загружена и стенд запущен.
    var isLoaded: Bool { handle != nil }

    /// Для тестов: движок играет.
    var isRunning: Bool { engine.isRunning }

    /// Для тестов: сколько узлов-источников висит на движке.
    var attachedSourceNodes: Int { engine.attachedNodes.filter { $0 is AVAudioSourceNode }.count }

    /// Офлайн: следующие frames кадров выхода микшера (только manual).
    public func renderManual(frames: Int) throws -> [[Float]] {
        let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: AVAudioFrameCount(frames))!
        var out: [[Float]] = [[], []]
        while out[0].count < frames {
            let n = AVAudioFrameCount(min(4_096, frames - out[0].count))
            guard try engine.renderOffline(n, to: buffer) == .success else { throw ABRigError.render }
            for c in 0..<2 {
                out[c] += UnsafeBufferPointer(start: buffer.floatChannelData![c], count: Int(buffer.frameLength))
            }
        }
        return out
    }

    /// Вне MainActor: замыкание блока не наследует изоляцию и не проверяет её в аудиопотоке.
    private nonisolated static func makeNode(_ handle: ABHandle, format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frames, abl in
            eq_ab_render_abl(handle.state, abl, Int32(frames))
            return noErr
        }
    }
}

public enum ABRigError: Error {
    case create, render
}
