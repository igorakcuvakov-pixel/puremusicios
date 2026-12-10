import AudioToolbox
import Foundation

public enum OpusCookieMode: Sendable {
    case none
    /// Отвергнут Core Audio на macOS (-50 на `PacketTableInfo`); оставлен только как документация этой находки.
    case opusHead
    /// Собственная 28-байтная cookie Apple, как в характеризации: BE UInt32
    /// `[0x800, 48000, framesPerPacket, 0xFFFFFC18, channels, 0, 0]`.
    case apple
}

/// OpusStream → CAF без перекодирования (AudioFileWritePackets + таблица пакетов).
public enum CAFWriter {
    /// Зеркалит собственные файлы Apple (характеризация и замер трёх режимов: results/s1-s2-gates.md); `.opusHead` Core Audio отвергает (-50).
    public static let cookieMode: OpusCookieMode = .apple
    /// Пакетов за один `AudioFileWritePackets` (≈ 40 с при 20 мс): в памяти — пачка, а не весь трек (план 05).
    static let batchPackets = 2_048

    public static func writeOpus(_ stream: OpusStream, to url: URL,
                                 cookieMode: OpusCookieMode = CAFWriter.cookieMode) throws {
        guard stream.packets.count == stream.samplesPerPacket.count else {
            throw PackError.malformedContainer("Opus: packet/duration count mismatch")
        }
        guard let framesPerPacket = stream.samplesPerPacket.first else {
            throw PackError.malformedContainer("CAF: no packets")
        }
        guard stream.samplesPerPacket.allSatisfy({ $0 == framesPerPacket }) else {
            throw PackError.malformedContainer("Opus: variable frame durations")
        }
        guard stream.validSamples > 0 else { throw PackError.malformedContainer("Opus: no valid samples") }

        try? FileManager.default.removeItem(at: url)
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: UInt32(framesPerPacket), mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(stream.head.channels), mBitsPerChannel: 0, mReserved: 0)
        var fileID: AudioFileID?
        try check(AudioFileCreateWithURL(url as CFURL, kAudioFileCAFType, &asbd, .eraseFile, &fileID),
                  "AudioFileCreateWithURL")
        guard let file = fileID else { throw PackError.coreAudio(status: -1, call: "AudioFileCreateWithURL") }
        var open = true
        defer { if open { AudioFileClose(file) } }

        // Резерв таблицы пакетов под реальную длительность: иначе Apple оставляет ~32 КБ пустого chunk `free`.
        var reserve = Double(stream.head.preSkip + stream.validSamples + stream.remainderSamples) / 48_000
        try check(AudioFileSetProperty(file, kAudioFilePropertyReserveDuration,
                                       UInt32(MemoryLayout<Float64>.size), &reserve), "ReserveDuration")

        let cookie: [UInt8]? = switch cookieMode {
        case .none: nil
        case .opusHead: [UInt8](stream.head.raw)
        case .apple: appleCookie(framesPerPacket: framesPerPacket, channels: stream.head.channels)
        }
        if let cookie {
            try check(AudioFileSetProperty(file, kAudioFilePropertyMagicCookieData, UInt32(cookie.count), cookie),
                      "MagicCookieData")
        }

        // Пачками по 2048 пакетов (≈ 40 с): без копии всего трека одним массивом (план 05 в плане 19).
        var next = 0
        while next < stream.packets.count {
            let batch = stream.packets[next..<min(next + Self.batchPackets, stream.packets.count)]
            var payload: [UInt8] = []
            payload.reserveCapacity(batch.reduce(0) { $0 + $1.count })
            var descriptions: [AudioStreamPacketDescription] = []
            descriptions.reserveCapacity(batch.count)
            for packet in batch {
                descriptions.append(AudioStreamPacketDescription(
                    mStartOffset: Int64(payload.count), mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count)))
                payload.append(contentsOf: packet)
            }
            var written = UInt32(descriptions.count)
            try check(AudioFileWritePackets(file, false, UInt32(payload.count), descriptions, Int64(next), &written,
                                            payload), "AudioFileWritePackets")
            guard written == UInt32(descriptions.count) else {
                throw PackError.malformedContainer("CAF: wrote \(written) of \(descriptions.count) packets at \(next)")
            }
            next += batch.count
        }

        var table = AudioFilePacketTableInfo(
            mNumberValidFrames: Int64(stream.validSamples),
            mPrimingFrames: Int32(stream.head.preSkip),
            mRemainderFrames: Int32(stream.remainderSamples))
        try check(AudioFileSetProperty(file, kAudioFilePropertyPacketTableInfo,
                                       UInt32(MemoryLayout<AudioFilePacketTableInfo>.size), &table),
                  "PacketTableInfo")
        open = false
        try check(AudioFileClose(file), "AudioFileClose")
    }

    /// 28 байт, big-endian UInt32: [0x800, 48000, кадров в пакете, 0xFFFFFC18, каналы, 0, 0].
    static func appleCookie(framesPerPacket: Int, channels: Int) -> [UInt8] {
        let words: [UInt32] = [0x800, 48_000, UInt32(framesPerPacket), 0xFFFF_FC18, UInt32(channels), 0, 0]
        return words.flatMap { w in [UInt8(w >> 24), UInt8((w >> 16) & 0xFF), UInt8((w >> 8) & 0xFF), UInt8(w & 0xFF)] }
    }
}
