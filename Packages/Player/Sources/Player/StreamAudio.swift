import AVFoundation
import Core
import Foundation
import Packer

/// Источник кадров движка (план 19): файл библиотеки (`AVAudioFile`) или поток из хранилища байтов (`StreamAudio`).
/// Живёт на очереди актора `LocalEngine`, не в RT.
protocol EngineAudio: AnyObject {
    var processingFormat: AVAudioFormat { get }
    var length: AVAudioFramePosition { get }
    var framePosition: AVAudioFramePosition { get set }
    func read(into buffer: AVAudioPCMBuffer, frameCount frames: AVAudioFrameCount) throws
    /// Байт для следующих кадров ещё нет: `read` отдал 0 кадров не из-за конца и не из-за сбоя.
    var isStarved: Bool { get }
    /// Перемотке нужна предкрутка декодера снаружи (AVAudioFile с Opus, 160 мс); поток делает её сам (от Cue).
    var needsPreroll: Bool { get }
}

extension AVAudioFile: EngineAudio {
    var isStarved: Bool { false }
    var needsPreroll: Bool { true }
}

/// Поток на своём движке: запись хранилища, клиент воспроизведения (держит байты нужными, пока поток в плане) и
/// голова WebM. Один на место в очереди (`PlayerEngine.prepared`); `StreamAudio` движка читает через него.
final class StreamTrack: Sendable, Equatable {
    /// Запас байт сверх оценки по Cues: кластер ≈ 160 КБ на 10 с, 16 КБ ≈ 1 с.
    static let slackBytes: Int64 = 16 * 1_024
    /// Предкрутка Opus после перемотки — SeekPreRoll WebM (80 мс): к нужному кадру декодер уже сошёлся.
    static let prerollSamples: Int64 = 3_840

    enum Failure: Error { case noHeader }

    let entry: ByteEntry
    let handle: ByteHandle
    let header: WebMHeader
    /// Время первого блока, нс (у YouTube — 1 мс, у ffmpeg — 0): кадр пакета считается от него.
    let originNs: Int64

    init(entry: ByteEntry, handle: ByteHandle, header: WebMHeader, originNs: Int64) {
        self.entry = entry
        self.handle = handle
        self.header = header
        self.originNs = originNs
    }

    static func == (a: StreamTrack, b: StreamTrack) -> Bool { a === b }

    /// Точная длительность — Duration из Info (решение 11).
    var durationSeconds: Double { header.durationSeconds }
    /// Загрузка записи упала после повторов (сеть, 403 без новой ссылки).
    var failure: ByteFetchError? { entry.failure }

    /// Кластер, с которого декодировать до кадра frame, с предкруткой.
    func cue(forFrame frame: Int64) -> WebMHeader.Cue {
        header.cue(forSample: frame + Int64(header.head.preSkip) - Self.prerollSamples)
    }

    /// Байты нужны с кадра frame (перемотка за скачанное): петля хранилища идёт сюда.
    func focus(atFrame frame: Int64) {
        handle.focus(at: cue(forFrame: frame).offset)
    }

    /// Скачано ли подряд от кластера кадра frame на seconds звука вперёд (или до конца).
    func isReady(fromFrame frame: Int64, seconds: Double) -> Bool {
        guard let length = entry.length else { return false }
        if entry.isComplete { return true }
        let start = cue(forFrame: frame).offset
        let target = min(frame + Int64(seconds * 48_000), header.frames) + Int64(header.head.preSkip)
        let end = min(length, header.byteOffset(forSample: target, fileLength: length) + Self.slackBytes)
        return entry.contains(start..<max(start, end))
    }

    func close() {
        handle.close()
    }

    /// Клиент воспроизведения записи и ожидание головы (Info, Tracks, Cues) с первым блоком. source — ссылка (nil —
    /// запись целиком или ссылку даст refresh). timeout — потолок на всё: зависшая сеть — честная ошибка, не вечное «ищем».
    static func open(entry: ByteEntry, source: ByteSource?, refresh: ByteRefresh?,
                     timeout: Duration = .seconds(15)) async throws -> StreamTrack {
        let handle = entry.open(source, priority: .playback, refresh: refresh)
        do {
            let (header, origin) = try await withTimeout(timeout) { try await readHead(entry) }
            return StreamTrack(entry: entry, handle: handle, header: header, originNs: origin)
        } catch {
            handle.close()
            throw error
        }
    }

    /// Голова — в первых 64 КБ (YouTube: ≈ 1,3 КБ + Cues); нет — ждать вчетверо больше, до 1 МБ.
    static func readHead(_ entry: ByteEntry) async throws -> (WebMHeader, Int64) {
        var want = ByteStore.headBytes
        while true {
            guard let length = entry.length else { throw ByteFetchError.noLink }
            let end = min(want, length)
            try await entry.wait(for: 0..<end)
            let bytes = entry.read(at: 0, count: Int(end))
            if let header = try WebMHeader.parse(bytes), header.firstCluster < end {
                var reader = WebMBlockReader(header: header, at: header.firstCluster)
                if let first = try reader.read(Array(bytes[Int(header.firstCluster)...])).first {
                    return (header, first.timeNs)
                }
            }
            guard end < length, want < 1_024 * 1_024 else { throw Failure.noHeader }
            want *= 4
        }
    }

    static func withTimeout<T: Sendable>(_ limit: Duration,
                                         _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await Task.sleep(for: limit)
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw URLError(.timedOut) }
            return first
        }
    }
}

/// Кадры потока для движка: байты записи → блоки WebM → декодер Opus → PCM 48 кГц. Читает только скачанное:
/// байт нет — `isStarved` (не ошибка), движок встаёт на «буферизацию». Длина — по Duration (решение 11): хвост
/// DiscardPadding дополняется тишиной. Не потокобезопасен: живёт на очереди `LocalEngine`.
final class StreamAudio: EngineAudio {
    /// Сколько сжатых байт брать за раз (≈ 4 с звука).
    static let readBytes = 64 * 1_024

    let track: StreamTrack
    let processingFormat: AVAudioFormat
    let length: AVAudioFramePosition
    let needsPreroll = false
    private(set) var isStarved = false
    private var reader: WebMBlockReader
    private var decoder: OpusPacketDecoder?
    /// Декодированное, ещё не отданное: кадры [pendingStart, frameLength) буфера.
    private var pending: AVAudioPCMBuffer?
    private var pendingStart = 0
    /// Кадр трека, который отдаст следующий `read`.
    private var position: AVAudioFramePosition = 0
    /// Кадр трека начала следующей партии декодера: после первой — подряд, без округлений.
    private var decodedEnd: AVAudioFramePosition?

    private enum Step { case decoded, starved, end }

    init(_ track: StreamTrack) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000,
                                         channels: AVAudioChannelCount(track.header.head.channels)) else {
            throw PackError.unsupportedChannels(track.header.head.channels)
        }
        self.track = track
        processingFormat = format
        length = track.header.frames
        reader = WebMBlockReader(header: track.header, at: track.header.firstCluster)
    }

    var framePosition: AVAudioFramePosition {
        get { position }
        set { seek(to: newValue) }
    }

    /// С кадра frame: читатель — с кластера Cue (предкрутка 80 мс), декодер — с чистого листа, байты — сюда.
    private func seek(to frame: AVAudioFramePosition) {
        position = min(max(0, frame), length)
        reader = WebMBlockReader(header: track.header, at: track.cue(forFrame: position).offset)
        decoder?.reset()
        pending = nil
        pendingStart = 0
        decodedEnd = nil
        isStarved = false
        track.focus(atFrame: position)
    }

    func read(into buffer: AVAudioPCMBuffer, frameCount frames: AVAudioFrameCount) throws {
        isStarved = false
        let want = Int(min(Int64(frames), length - position))
        var filled = 0
        fill: while filled < want {
            if let p = pending, pendingStart < Int(p.frameLength) {
                let n = min(want - filled, Int(p.frameLength) - pendingStart)
                Self.copy(p, from: pendingStart, to: buffer, at: filled, count: n)
                pendingStart += n
                filled += n
                position += Int64(n)
                continue
            }
            switch try decodeMore() {
            case .decoded:
                continue
            case .starved:
                isStarved = true
                break fill
            case .end:
                // Хвост: DiscardPadding короче Duration на ≤ 20 мс — тишина до длины.
                Self.silence(buffer, at: filled, count: want - filled)
                position += Int64(want - filled)
                filled = want
            }
        }
        buffer.frameLength = AVAudioFrameCount(filled)
    }

    /// Следующая порция байт с позиции читателя → пакеты → PCM в `pending`.
    private func decodeMore() throws -> Step {
        if reader.isAtEnd { return .end }
        let before = reader.position
        guard let total = track.entry.length else { return .starved }
        if before >= total { return .end }
        let bytes = track.entry.read(at: before, count: Self.readBytes)
        let packets = try reader.read(bytes)
        if !packets.isEmpty {
            try place(packets)
            return .decoded
        }
        if reader.position != before { return .decoded }            // пропущены служебные элементы (Cues, Tags)
        if bytes.count >= Self.readBytes {
            throw PackError.malformedContainer("WebM: element over \(Self.readBytes) bytes at \(before)")
        }
        if reader.isAtEnd || before + Int64(bytes.count) >= total { return .end }
        return .starved
    }

    private func place(_ packets: [WebMPacket]) throws {
        if decoder == nil {
            decoder = try OpusPacketDecoder(channels: track.header.head.channels,
                                            framesPerPacket: try OpusTOC.samples(in: packets[0].data))
        }
        guard let decoder else { return }
        let pcm = try decoder.decode(packets.map(\.data))
        let preSkip = Int64(track.header.head.preSkip)
        // Кадр трека первой выборки партии: подряд за прошлой; после перемотки — по времени блока от первого блока.
        let start = decodedEnd
            ?? Int64((Double(packets[0].timeNs - track.originNs) * 48 / 1e6).rounded()) - preSkip
        decodedEnd = start + Int64(pcm.frameLength)
        if let padding = packets.last?.discardPaddingNs, padding > 0 {
            let cut = min(Int(pcm.frameLength), Int((Double(padding) * 48 / 1e6).rounded()))
            pcm.frameLength -= AVAudioFrameCount(cut)
        }
        let skip = Int(max(0, position - start))
        guard skip < Int(pcm.frameLength) else { return }   // вся партия до нужного кадра (preSkip, предкрутка)
        pending = pcm
        pendingStart = skip
    }

    private static func copy(_ src: AVAudioPCMBuffer, from: Int, to dst: AVAudioPCMBuffer, at: Int, count: Int) {
        guard let s = src.floatChannelData, let d = dst.floatChannelData, count > 0 else { return }
        for ch in 0..<Int(dst.format.channelCount) {
            (d[ch] + at).update(from: s[min(ch, Int(src.format.channelCount) - 1)] + from, count: count)
        }
    }

    private static func silence(_ dst: AVAudioPCMBuffer, at: Int, count: Int) {
        guard let d = dst.floatChannelData, count > 0 else { return }
        for ch in 0..<Int(dst.format.channelCount) { (d[ch] + at).update(repeating: 0, count: count) }
    }
}
