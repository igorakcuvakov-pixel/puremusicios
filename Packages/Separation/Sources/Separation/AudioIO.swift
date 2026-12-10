import AVFoundation
import Foundation

/// Декод и запись звука для разделения: всё в 44,1 кГц стерео float32 (частота HTDemucs).
enum AudioIO {
    static let sampleRate = 44_100.0
    static let blockFrames: AVAudioFrameCount = 65_536

    static var stereoFormat: AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false)!
    }

    /// Настройки CAF: PCM float32, 44,1 кГц, стерео.
    static var cafSettings: [String: Any] {
        [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
         AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
         AVLinearPCMIsBigEndianKey: false]
    }

    /// Оценка длины в кадрах 44,1 кГц без декода (для проверки места).
    static func estimatedFrames(of url: URL) throws -> Int {
        let file = try open(url)
        return Int((Double(file.length) * sampleRate / file.fileFormat.sampleRate).rounded(.up))
    }

    struct Decoded {
        var frames: Int
        /// Среднее и несмещённое СКО моно-опоры `(L+R)/2` — нормализация demucs.api.
        var mean: Double
        var std: Double
    }

    /// Декод любого файла в `temp` (CAF float32 44,1 кГц стерео): моно → в оба канала, > 2 каналов → первые два
    /// (`convert_audio_channels` demucs). По пути считаются среднее и СКО опоры.
    static func decode(_ url: URL, into temp: URL) throws -> Decoded {
        let source = try open(url)
        let inFormat = source.processingFormat
        let inChannels = Int(inFormat.channelCount)
        guard inChannels > 0 else { throw SeparationError.unreadableAudio("нет каналов") }
        // Ресемплинг с тем же числом каналов (до 2), каналы раскладываем сами.
        let midChannels = min(inChannels, 2)
        guard let midFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                            channels: AVAudioChannelCount(midChannels), interleaved: false) else {
            throw SeparationError.unreadableAudio("формат \(inFormat)")
        }
        let output: AVAudioFile
        do {
            output = try AVAudioFile(forWriting: temp, settings: cafSettings, commonFormat: .pcmFormatFloat32,
                                     interleaved: false)
        } catch {
            throw SeparationError.writeFailed(error.localizedDescription)
        }

        var sum = 0.0, sumSquares = 0.0, frames = 0
        var stereo = AVAudioPCMBuffer(pcmFormat: stereoFormat, frameCapacity: blockFrames)!
        func emit(_ buffer: AVAudioPCMBuffer) throws {
            let n = Int(buffer.frameLength)
            if Int(stereo.frameCapacity) < n {
                stereo = AVAudioPCMBuffer(pcmFormat: stereoFormat, frameCapacity: AVAudioFrameCount(n))!
            }
            guard n > 0, let src = buffer.floatChannelData, let dst = stereo.floatChannelData else { return }
            let right = Int(buffer.format.channelCount) > 1 ? src[1] : src[0]
            dst[0].update(from: src[0], count: n)
            dst[1].update(from: right, count: n)
            for i in 0..<n {
                let ref = (Double(src[0][i]) + Double(right[i])) / 2
                sum += ref
                sumSquares += ref * ref
            }
            stereo.frameLength = AVAudioFrameCount(n)
            do { try output.write(from: stereo) } catch { throw SeparationError.writeFailed(error.localizedDescription) }
            frames += n
        }

        let inBuffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: blockFrames)!
        if inFormat.sampleRate == sampleRate && inChannels <= 2 {
            while true {
                try Task.checkCancellation()
                guard try readBlock(source, into: inBuffer) else { break }
                try emit(inBuffer)
            }
        } else {
            guard let converter = AVAudioConverter(from: inFormat, to: midFormat) else {
                throw SeparationError.unreadableAudio("нет конвертера \(inFormat) → 44,1 кГц")
            }
            if inChannels > 2 { converter.channelMap = [0, 1] }
            converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
            let outCapacity = AVAudioFrameCount((Double(blockFrames) * sampleRate / inFormat.sampleRate).rounded(.up)) + 64
            let midBuffer = AVAudioPCMBuffer(pcmFormat: midFormat, frameCapacity: outCapacity)!
            var readError: Error?
            var ended = false
            while true {
                try Task.checkCancellation()
                midBuffer.frameLength = 0
                var conversionError: NSError?
                let status = converter.convert(to: midBuffer, error: &conversionError) { _, inputStatus in
                    if ended { inputStatus.pointee = .endOfStream; return nil }
                    let more: Bool
                    do { more = try readBlock(source, into: inBuffer) } catch {
                        readError = error; inputStatus.pointee = .endOfStream; return nil
                    }
                    if !more { ended = true; inputStatus.pointee = .endOfStream; return nil }
                    inputStatus.pointee = .haveData
                    return inBuffer
                }
                if let readError { throw readError }
                if status == .error {
                    throw SeparationError.unreadableAudio(conversionError?.localizedDescription ?? "ошибка конвертера")
                }
                try emit(midBuffer)
                if status == .endOfStream { break }
            }
        }
        guard frames > 0 else { throw SeparationError.emptyAudio }
        let mean = sum / Double(frames)
        let variance = frames > 1 ? max(0, (sumSquares - Double(frames) * mean * mean) / Double(frames - 1)) : 0
        return Decoded(frames: frames, mean: mean, std: variance.squareRoot())
    }

    /// Следующий блок до `blockFrames` кадров; false — файл кончился. Читается не дальше `length`:
    /// AVAudioFile на конце файла бросает eofErr (−39) вместо пустого буфера.
    private static func readBlock(_ file: AVAudioFile, into buffer: AVAudioPCMBuffer) throws -> Bool {
        let remaining = file.length - file.framePosition
        guard remaining > 0 else { return false }
        let count = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), remaining))
        do { try file.read(into: buffer, frameCount: count) } catch {
            throw SeparationError.unreadableAudio(error.localizedDescription)
        }
        return buffer.frameLength > 0
    }

    /// Окно `[start, start + count)` из CAF стерео; вне `[0, frames)` — нули. Результат планарный `[2][count]`.
    static func readWindow(_ file: AVAudioFile, frames: Int, start: Int, count: Int) throws -> [Float] {
        var out = [Float](repeating: 0, count: 2 * count)
        let lo = max(0, start), hi = min(frames, start + count)
        guard lo < hi else { return out }
        let n = hi - lo
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(n))!
        do {
            file.framePosition = AVAudioFramePosition(lo)
            try file.read(into: buffer, frameCount: AVAudioFrameCount(n))
        } catch {
            throw SeparationError.unreadableAudio(error.localizedDescription)
        }
        guard Int(buffer.frameLength) == n, let data = buffer.floatChannelData else {
            throw SeparationError.unreadableAudio("прочитано \(buffer.frameLength) из \(n) кадров")
        }
        out.withUnsafeMutableBufferPointer { o in
            for c in 0..<2 { (o.baseAddress! + c * count + (lo - start)).update(from: data[c], count: n) }
        }
        return out
    }

    static func open(_ url: URL) throws -> AVAudioFile {
        do { return try AVAudioFile(forReading: url) } catch {
            throw SeparationError.unreadableAudio(error.localizedDescription)
        }
    }
}
