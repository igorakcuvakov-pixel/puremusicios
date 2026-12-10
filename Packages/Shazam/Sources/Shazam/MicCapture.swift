import Accelerate
import AVFoundation

/// Любой PCM → 16 кГц моно Int16 (шкала отпечатка: ±32767). Потоковый: состояние ресемплера переходит между кусками.
public final class Downsampler {
    public static let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                                   sampleRate: Double(ShazamSignature.sampleRate),
                                                   channels: 1, interleaved: false)!
    private let converter: AVAudioConverter
    private let feed = Feed()

    /// Кусок для блока ввода конвертера: отдаётся один раз.
    private final class Feed: @unchecked Sendable {
        var buffer: AVAudioPCMBuffer?
    }

    public init(from format: AVAudioFormat) throws {
        guard let converter = AVAudioConverter(from: format, to: Self.outputFormat) else {
            throw ShazamError.micFailed("нет конвертера из \(format)")
        }
        converter.downmix = true
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        self.converter = converter
    }

    public func convert(_ buffer: AVAudioPCMBuffer) throws -> [Int16] {
        guard buffer.frameLength > 0 else { return [] }
        let ratio = Self.outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.outputFormat, frameCapacity: capacity) else { return [] }
        feed.buffer = buffer
        let feed = self.feed
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            guard let next = feed.buffer else {
                inputStatus.pointee = .noDataNow
                return nil
            }
            feed.buffer = nil
            inputStatus.pointee = .haveData
            return next
        }
        guard status != .error, let channel = out.floatChannelData?[0] else {
            throw ShazamError.micFailed("конвертер: \(error?.localizedDescription ?? "сбой")")
        }
        return Self.int16(UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))
    }

    /// −1…1 → Int16: ×32767 с отсечением, отбрасывание дробной части (как у эталона).
    static func int16(_ floats: UnsafeBufferPointer<Float>) -> [Int16] {
        floats.map { Int16(max(-1, min(1, $0)) * 32767) }
    }
}

/// Запись с микрофона своим AVAudioEngine (не плеерным): отвод на входе → 16 кГц моно кусками и уровень для экрана.
/// Аудиосессию (playAndRecord) включает и возвращает приложение — здесь только движок записи.
/// Звонок, будильник, смена входа посреди записи — поток кончается ошибкой «Микрофон не включился».
public final class MicCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var observers: [NSObjectProtocol] = []
    private var tap: TapState?

    public init() {}

    /// Уровень входа 0…1 (−60…0 дБ полной шкалы); 0 — не пишем.
    public var level: Float { lock.withLock { tap?.level ?? 0 } }

    /// Начать запись. Сессия уже в режиме записи и активна. Поток кончается сам на `maxSeconds`.
    public func start(maxSeconds: Double) throws -> AsyncThrowingStream<[Int16], Error> {
        stop()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw ShazamError.micFailed("нет входа") }
        let (stream, continuation) = AsyncThrowingStream<[Int16], Error>.makeStream()
        let tap = TapState(downsampler: try Downsampler(from: format),
                           limit: Int(maxSeconds * Double(ShazamSignature.sampleRate)), continuation: continuation)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in tap.receive(buffer) }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw ShazamError.micFailed("\(error)")
        }
        let center = NotificationCenter.default
        var observers = [center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
            tap.fail(ShazamError.micFailed("вход сменился"))
        }]
        #if os(iOS)
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                            queue: nil) { note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw.flatMap(AVAudioSession.InterruptionType.init) == .began else { return }
            tap.fail(ShazamError.micFailed("прервано"))
        })
        #endif
        lock.withLock {
            self.engine = engine
            self.tap = tap
            self.observers = observers
        }
        return stream
    }

    /// Остановить запись и закрыть поток (повторный вызов — ничего).
    public func stop() {
        let (engine, tap, observers) = lock.withLock {
            defer {
                self.engine = nil
                self.tap = nil
                self.observers = []
            }
            return (self.engine, self.tap, self.observers)
        }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        tap?.finish()
    }
}

/// Состояние отвода: вызывается с потока движка записи (не поток рендера плеера), поэтому конвертер и массивы здесь
/// допустимы. Уровень и счётчик — под замком.
final class TapState: @unchecked Sendable {
    private let lock = NSLock()
    private let downsampler: Downsampler
    private let limit: Int
    private let continuation: AsyncThrowingStream<[Int16], Error>.Continuation
    private var written = 0
    private var finished = false
    private var currentLevel: Float = 0

    init(downsampler: Downsampler, limit: Int, continuation: AsyncThrowingStream<[Int16], Error>.Continuation) {
        self.downsampler = downsampler
        self.limit = limit
        self.continuation = continuation
    }

    var level: Float { lock.withLock { currentLevel } }

    func receive(_ buffer: AVAudioPCMBuffer) {
        let level = Self.level(buffer)
        let open = lock.withLock {
            currentLevel = level
            return !finished
        }
        guard open else { return }
        let chunk: [Int16]
        do {
            chunk = try downsampler.convert(buffer)
        } catch {
            fail(error)
            return
        }
        let (send, done) = lock.withLock { () -> ([Int16], Bool) in
            guard !finished else { return ([], false) }
            let part = Array(chunk.prefix(max(0, limit - written)))
            written += part.count
            if written >= limit { finished = true }
            return (part, finished)
        }
        if !send.isEmpty { continuation.yield(send) }
        if done { continuation.finish() }
    }

    func fail(_ error: Error) {
        guard lock.withLock({ () -> Bool in
            defer { finished = true }
            return !finished
        }) else { return }
        continuation.finish(throwing: error)
    }

    func finish() {
        lock.withLock {
            finished = true
            currentLevel = 0
        }
        continuation.finish()
    }

    /// RMS первого канала → 0…1 по шкале −60…0 дБ.
    static func level(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var rms: Float = 0
        vDSP_rmsqv(channel, 1, &rms, vDSP_Length(buffer.frameLength))
        let db = 20 * log10(max(rms, 1e-6))
        return max(0, min(1, (db + 60) / 60))
    }
}
