import AVFoundation
import CEQ

/// Указатель на стенд линии для рендер-блока: блок только зовёт C.
struct LineHandle: @unchecked Sendable {
    let state: OpaquePointer
}

/// Стенд подбора поиском по линии (спека 2026-12-07, §4.3): 3 отрывка (уже с коррекцией, на −14 LUFS) по кругу,
/// 5 осей вкуса и компенсация громкости живьём (`eq_line_*`). Звук — `AVAudioEngine` + `AVAudioSourceNode`, как `ABRig`.
@MainActor
public final class LineRig {
    private let engine = AVAudioEngine()
    private var node: AVAudioSourceNode?
    private var handle: LineHandle?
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

    /// Ушёл последний владелец без `stop()` (runner выброшен): движок остановлен, C-состояние освобождено.
    isolated deinit { stop() }

    /// Загрузить 3 отрывка (стерео, одной длины) и играть отрывок 1: из тишины подъёмом 30 мс, оси 0 dB.
    /// play: false — стенд готов, движок не запущен (звонок посреди подготовки): звук — с `resume()`.
    /// Не та форма — `LineRigError.shape`, и прежний стенд не тронут.
    public func load(_ excerpts: [[[Float]]], play: Bool = true) throws {
        let frames = excerpts.first?.first?.count ?? 0
        guard excerpts.count == Int(EQ_LINE_EXCERPTS), excerpts.allSatisfy({ $0.count == 2 && $0.allSatisfy { $0.count == frames } })
        else {
            let got = excerpts.map { "\($0.count) × \($0.map { String($0.count) }.joined(separator: "/"))" }
            throw LineRigError.shape("нужно \(EQ_LINE_EXCERPTS) стерео-отрывка одной длины, а пришло \(excerpts.count): "
                + got.joined(separator: ", "))
        }
        stop()
        let axes = EQConstants.lineAxes.map { Section($0.kind, $0.freqHz, 0, q: $0.q).spec }
        let state = ChannelBuffer(excerpts.flatMap { $0 }).withConstPointers { pointers in
            axes.withUnsafeBufferPointer { eq_line_create(pointers, Int32(frames), 48_000, $0.baseAddress) }
        }
        guard let state else { throw LineRigError.create }
        let handle = LineHandle(state: state)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let node = Self.makeNode(handle, format: format)
        self.handle = handle
        self.node = node
        do {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            if manual {
                try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
            }
            if play { try start(engine) }
        } catch {
            stop()
            throw error
        }
    }

    /// Движение ползунка: цель — усиления осей (бас, тепло, присутствие, верх, воздух), dB, и компенсация каждого
    /// отрывка, dB; рампа 40 мс.
    public func set(gainsDB: [Double], compensationDB: [Double]) {
        guard gainsDB.count == 5, compensationDB.count == 3 else { assertionFailure("eq_line_set: 5 осей и 3 отрывка"); return }
        guard let handle else { return }
        eq_line_set(handle.state, gainsDB.map(Float.init), compensationDB.map(Float.init))
    }

    /// Новая линия или шаг сначала: провал 30 + 30 мс, на дне — цели сразу и отрывок excerpt с начала.
    public func jump(gainsDB: [Double], compensationDB: [Double], excerpt: Int) {
        guard gainsDB.count == 5, compensationDB.count == 3 else { assertionFailure("eq_line_jump: 5 осей и 3 отрывка"); return }
        guard let handle else { return }
        eq_line_jump(handle.state, gainsDB.map(Float.init), compensationDB.map(Float.init), Int32(excerpt))
    }

    /// Другой отрывок того же шага: через провал, с начала.
    public func select(_ excerpt: Int) {
        guard let handle else { return }
        eq_line_select(handle.state, Int32(excerpt))
    }

    public func pause() { engine.pause() }

    /// Продолжить после `pause()` или `load(play: false)` — через тот же запуск, что и `load`. Без отрывков
    /// (после `stop()` или неудачной `load`) — `LineRigError.notLoaded`: пустой движок не запускается.
    public func resume() throws {
        guard handle != nil else { throw LineRigError.notLoaded }
        try start(engine)
    }

    public func stop() {
        engine.stop()
        if let node {
            engine.detach(node)
            self.node = nil
        }
        if manual { engine.disableManualRenderingMode() }
        if let handle {
            eq_line_destroy(handle.state)
            self.handle = nil
        }
    }

    public var position: Int64 { handle.map { eq_line_position($0.state) } ?? 0 }
    /// Звучащий отрывок 0…2.
    public var excerpt: Int { handle.map { Int(eq_line_excerpt($0.state)) } ?? 0 }
    /// Кадров с ослаблением лимитера сильнее −0,1 dB с загрузки (журнал шага).
    public var limiterHits: UInt64 { handle.map { eq_line_limiter_hits($0.state) } ?? 0 }

    /// Отрывки загружены (стенд запущен или на паузе).
    var isLoaded: Bool { handle != nil }

    /// Для тестов: движок играет.
    var isRunning: Bool { engine.isRunning }

    /// Для тестов: сколько узлов-источников висит на движке.
    var attachedSourceNodes: Int { engine.attachedNodes.filter { $0 is AVAudioSourceNode }.count }

    /// Офлайн: следующие frames кадров выхода микшера (только manual).
    public func renderManual(frames: Int) throws -> [[Float]] {
        let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: AVAudioFrameCount(4_096))!
        var out: [[Float]] = [[], []]
        out[0].reserveCapacity(frames)
        out[1].reserveCapacity(frames)
        while out[0].count < frames {
            let n = AVAudioFrameCount(min(4_096, frames - out[0].count))
            guard try engine.renderOffline(n, to: buffer) == .success else { throw LineRigError.render }
            for c in 0..<2 {
                out[c] += UnsafeBufferPointer(start: buffer.floatChannelData![c], count: Int(buffer.frameLength))
            }
        }
        return out
    }

    /// Вне MainActor: замыкание блока не наследует изоляцию и не проверяет её в аудиопотоке.
    private nonisolated static func makeNode(_ handle: LineHandle, format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frames, abl in
            eq_line_render_abl(handle.state, abl, Int32(frames))
            return noErr
        }
    }
}

public enum LineRigError: Error, Equatable {
    case create, render
    /// Отрывки не той формы: причина по-русски.
    case shape(String)
    /// `resume()` без загруженных отрывков.
    case notLoaded
}
