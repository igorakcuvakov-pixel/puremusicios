import AVFoundation

/// Декодирует любой файл, который читает AVAudioFile (CAF, m4a, mp3, FLAC, WAV),
/// в куски PCM 48 кГц float32, не перемежённые, моно или стерео (больше двух каналов сводятся в стерео).
/// Пересэмплирование — AVAudioConverter, качество max.
public enum PCM48 {
    @discardableResult
    public static func forEachChunk(
        of url: URL,
        chunkFrames: AVAudioFrameCount = 48_000,
        _ body: (AVAudioPCMBuffer) throws -> Void
    ) throws -> (channels: Int, frames: Int) {
        let file = try AVAudioFile(forReading: url)
        let inFormat = file.processingFormat
        let inChannels = Int(inFormat.channelCount)
        guard inChannels >= 1 else { throw PackError.unsupportedChannels(inChannels) }
        // Больше двух каналов (FLAC 5.1 у Archive и Jamendo) сводится в стерео: Opus в CAF пишем моно или стерео.
        let channels = min(inChannels, 2)

        var total = 0
        if inFormat.sampleRate == 48_000, inChannels <= 2 {
            // processingFormat уже float32 и не перемежённый — читаем как есть.
            while file.framePosition < file.length {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: chunkFrames) else {
                    throw PackError.malformedContainer("PCM48: buffer")
                }
                try file.read(into: buffer, frameCount: chunkFrames)
                if buffer.frameLength == 0 { break }
                total += Int(buffer.frameLength)
                try body(buffer)
            }
            return (channels, total)
        }

        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                            channels: AVAudioChannelCount(channels), interleaved: false)
        else { throw PackError.malformedContainer("PCM48: converter") }
        guard let converter = AVAudioConverter(from: inFormat, to: outFormat) else {
            // Конвертер не взялся сводить каналы — честный отказ, как до плана 06.
            throw inChannels > 2 ? PackError.unsupportedChannels(inChannels) : PackError.malformedContainer("PCM48: converter")
        }
        converter.downmix = inChannels > 2
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering

        let feeder = try Feeder(file: file, format: inFormat, chunk: 8_192)
        while true {
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: chunkFrames) else {
                throw PackError.malformedContainer("PCM48: buffer")
            }
            var convError: NSError?
            let status = converter.convert(to: out, error: &convError) { _, inputStatus in
                feeder.next(inputStatus)
            }
            if let error = feeder.error { throw error }
            if status == .error { throw convError ?? PackError.malformedContainer("PCM48: AVAudioConverter") }
            if out.frameLength > 0 {
                total += Int(out.frameLength)
                try body(out)
            }
            if status == .endOfStream { break }
        }
        return (channels, total)
    }
}

/// Подаёт куски файла в AVAudioConverter. Класс, а не захваченные var:
/// блок ввода конвертера может быть @Sendable в строгом режиме Swift 6.
private final class Feeder: @unchecked Sendable {
    let file: AVAudioFile
    let buffer: AVAudioPCMBuffer
    var error: Error?
    private var finished = false

    init(file: AVAudioFile, format: AVAudioFormat, chunk: AVAudioFrameCount) throws {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
            throw PackError.malformedContainer("PCM48: buffer")
        }
        self.file = file
        self.buffer = buffer
    }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        if finished || file.framePosition >= file.length {
            finished = true
            status.pointee = .endOfStream
            return nil
        }
        do {
            try file.read(into: buffer, frameCount: buffer.frameCapacity)
        } catch {
            self.error = error
            finished = true
            status.pointee = .endOfStream
            return nil
        }
        if buffer.frameLength == 0 {
            finished = true
            status.pointee = .endOfStream
            return nil
        }
        status.pointee = .haveData
        return buffer
    }
}
