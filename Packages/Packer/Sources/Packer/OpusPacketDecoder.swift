import AVFoundation

/// Пакеты Opus → PCM float32 48 кГц, неперемежённый (стандартный формат AVAudioEngine). Декодер системный —
/// AVAudioConverter с cookie Apple, тот же, что читает наши CAF (решение 2 плана 19). preSkip не выбрасывается:
/// это делает вызывающий по времени пакета. Выход всегда на шкале пакетов: кадр j партии — сэмпл первого пакета + j,
/// кадров ровно `пакетов × framesPerPacket`. Не потокобезопасен, не для RT.
public final class OpusPacketDecoder {
    /// Гейт S19, ветка B (замер 2026-12-06 на 4 фикстурах: 2,5/10/20/60 мс, моно и стерео, при любом primeMethod):
    /// самый первый convert нового конвертера выбрасывает первые 120 кадров шкалы (выход опережает её на 120), хвост не
    /// держит; после `reset()` выход идёт ровно по шкале. Первую партию декодер дополняет спереди этими 120 кадрами
    /// тишины — они всегда внутри preSkip (312) в начале трека или предкрутки 80 мс после перемотки.
    public static let delayFrames = 120

    public let outputFormat: AVAudioFormat
    public let framesPerPacket: Int
    private let inputFormat: AVAudioFormat
    private let converter: AVAudioConverter
    /// Был ли уже convert: сдвиг delayFrames — только у первого за жизнь конвертера (`reset()` его не возвращает).
    private var decodedOnce = false

    public init(channels: Int, framesPerPacket: Int) throws {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(framesPerPacket), mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 0, mReserved: 0)
        guard let input = AVAudioFormat(streamDescription: &asbd),
              let output = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: AVAudioChannelCount(channels)),
              let converter = AVAudioConverter(from: input, to: output) else {
            throw PackError.unsupportedCodec("opus packets (\(channels) ch, \(framesPerPacket) frames)")
        }
        converter.magicCookie = Data(CAFWriter.appleCookie(framesPerPacket: framesPerPacket, channels: channels))
        converter.primeMethod = .none
        inputFormat = input
        outputFormat = output
        self.converter = converter
        self.framesPerPacket = framesPerPacket
    }

    /// Пакеты подряд (каждый — framesPerPacket сэмплов) → PCM: кадров столько, сколько отдал декодер.
    public func decode(_ packets: [Data]) throws -> AVAudioPCMBuffer {
        guard !packets.isEmpty else { throw PackError.emptyPacket }
        let input = AVAudioCompressedBuffer(format: inputFormat, packetCapacity: AVAudioPacketCount(packets.count),
                                            maximumPacketSize: packets.map(\.count).max() ?? 0)
        guard let descriptions = input.packetDescriptions else {
            throw PackError.coreAudio(status: -1, call: "packetDescriptions")
        }
        let bytes = input.data.assumingMemoryBound(to: UInt8.self)
        var offset = 0
        for (i, packet) in packets.enumerated() {
            packet.copyBytes(to: bytes + offset, count: packet.count)
            descriptions[i] = AudioStreamPacketDescription(mStartOffset: Int64(offset), mVariableFramesInPacket: 0,
                                                           mDataByteSize: UInt32(packet.count))
            offset += packet.count
        }
        input.packetCount = AVAudioPacketCount(packets.count)
        input.byteLength = UInt32(offset)
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat,
                                            frameCapacity: AVAudioFrameCount(packets.count * framesPerPacket)) else {
            throw PackError.coreAudio(status: -1, call: "AVAudioPCMBuffer")
        }
        let lead = decodedOnce ? 0 : Self.delayFrames
        decodedOnce = true
        let feed = Feed(input)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in feed.next(outStatus) }
        guard status != .error else {
            throw PackError.coreAudio(status: Int32(truncatingIfNeeded: error?.code ?? -1), call: "AVAudioConverter.convert")
        }
        if lead > 0 { Self.shiftRight(output, by: lead) }
        return output
    }

    /// Первая партия: выход опережает шкалу на n кадров — сдвинуть вправо, спереди тишина (ёмкость позволяет:
    /// декодер отдал на n меньше, чем пакетов × framesPerPacket).
    private static func shiftRight(_ pcm: AVAudioPCMBuffer, by n: Int) {
        let count = min(Int(pcm.frameLength), Int(pcm.frameCapacity) - n)
        guard let channels = pcm.floatChannelData, count >= 0 else { return }
        for ch in 0..<Int(pcm.format.channelCount) {
            (channels[ch] + n).update(from: channels[ch], count: count)   // перекрытие: memmove
            channels[ch].update(repeating: 0, count: n)
        }
        pcm.frameLength = AVAudioFrameCount(count + n)
    }

    /// После перемотки: декодер с чистого листа.
    public func reset() {
        converter.reset()
    }

    /// Вход отдаётся один раз, дальше — «пока нет данных»: convert вернёт то, что успел.
    private final class Feed {
        let buffer: AVAudioCompressedBuffer
        var given = false

        init(_ buffer: AVAudioCompressedBuffer) { self.buffer = buffer }

        func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
            if given {
                status.pointee = .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return buffer
        }
    }
}
