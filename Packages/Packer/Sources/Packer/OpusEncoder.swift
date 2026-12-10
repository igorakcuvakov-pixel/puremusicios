import AudioToolbox
import AVFoundation

public struct EncodeResult: Equatable, Sendable {
    public let url: URL
    public let sizeBytes: Int64
    public let durationSeconds: Double

    /// Фактический битрейт файла, включая накладные расходы CAF.
    public var kbps: Double { Double(sizeBytes) * 8 / durationSeconds / 1_000 }
}

/// PCM любого читаемого файла → Opus в CAF (AudioToolbox).
public enum OpusEncoder {
    public static func encode(source: URL, to output: URL, kbps: Int,
                              onPCM: ((AVAudioPCMBuffer) -> Void)? = nil) throws -> EncodeResult {
        try? FileManager.default.removeItem(at: output)
        let sourceFile = try AVAudioFile(forReading: source)
        // PCM48 отдаёт не больше двух каналов (5.1 сводится в стерео) — столько же пишет кодер.
        let channels = min(sourceFile.processingFormat.channelCount, 2)
        guard channels >= 1 else { throw PackError.unsupportedChannels(Int(channels)) }
        guard let client = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                         channels: channels, interleaved: false)
        else { throw PackError.malformedContainer("encode: client format") }

        var opus = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: 960, mBytesPerFrame: 0,
            mChannelsPerFrame: channels, mBitsPerChannel: 0, mReserved: 0)
        var ref: ExtAudioFileRef?
        try check(ExtAudioFileCreateWithURL(output as CFURL, kAudioFileCAFType, &opus, nil,
                                            AudioFileFlags.eraseFile.rawValue, &ref), "ExtAudioFileCreateWithURL")
        guard let ext = ref else { throw PackError.coreAudio(status: -1, call: "ExtAudioFileCreateWithURL") }
        var disposed = false
        defer { if !disposed { ExtAudioFileDispose(ext) } }

        var clientASBD = client.streamDescription.pointee
        try check(ExtAudioFileSetProperty(ext, kExtAudioFileProperty_ClientDataFormat,
                                          UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &clientASBD),
                  "ClientDataFormat")
        var converter: AudioConverterRef?
        var size = UInt32(MemoryLayout<AudioConverterRef?>.size)
        try check(ExtAudioFileGetProperty(ext, kExtAudioFileProperty_AudioConverter, &size, &converter), "AudioConverter")
        guard let converter else { throw PackError.coreAudio(status: -1, call: "AudioConverter") }
        // Режим по умолчанию у Apple — Variable, он даёт ~0,7× от запрошенного битрейта.
        var mode = UInt32(kAudioCodecBitRateControlMode_VariableConstrained)
        try check(AudioConverterSetProperty(converter, kAudioCodecPropertyBitRateControlMode,
                                            UInt32(MemoryLayout<UInt32>.size), &mode), "BitRateControlMode")
        // Резерв таблицы пакетов по умолчанию оставляет в каждом файле большой chunk free; резервируем ровно под трек.
        var audioFile: AudioFileID?
        var audioFileSize = UInt32(MemoryLayout<AudioFileID?>.size)
        try check(ExtAudioFileGetProperty(ext, kExtAudioFileProperty_AudioFile, &audioFileSize, &audioFile), "AudioFile")
        guard let audioFile else { throw PackError.coreAudio(status: -1, call: "AudioFile") }
        var reserve = Double(sourceFile.length) / sourceFile.fileFormat.sampleRate
        try check(AudioFileSetProperty(audioFile, kAudioFilePropertyReserveDuration,
                                       UInt32(MemoryLayout<Float64>.size), &reserve), "ReserveDuration")
        var bitrate = UInt32(kbps * 1_000)
        try check(AudioConverterSetProperty(converter, kAudioConverterEncodeBitRate,
                                            UInt32(MemoryLayout<UInt32>.size), &bitrate), "EncodeBitRate")
        // Сбросить конфигурацию, чтобы ExtAudioFile перечитал свойства конвертера.
        var config: CFArray? = nil
        try withUnsafePointer(to: &config) { pointer in
            try check(ExtAudioFileSetProperty(ext, kExtAudioFileProperty_ConverterConfig,
                                              UInt32(MemoryLayout<CFArray?>.size), pointer), "ConverterConfig")
        }

        try PCM48.forEachChunk(of: source, chunkFrames: 9_600) { buffer in
            onPCM?(buffer)
            try check(ExtAudioFileWrite(ext, buffer.frameLength, buffer.audioBufferList), "ExtAudioFileWrite")
        }
        disposed = true
        try check(ExtAudioFileDispose(ext), "ExtAudioFileDispose")
        return try result(for: output)
    }

    static func result(for url: URL) throws -> EncodeResult {
        EncodeResult(url: url, sizeBytes: try FileSize.bytes(url), durationSeconds: try AudioDuration.seconds(of: url))
    }
}
