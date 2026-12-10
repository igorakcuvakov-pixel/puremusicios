import AudioToolbox
import Foundation

public struct CAFInfo: Equatable, Sendable {
    public let formatID: UInt32
    public let sampleRate: Double
    public let channels: Int
    public let framesPerPacket: Int
    public let magicCookie: Data?
    public let packetCount: Int64
    public let primingFrames: Int
    public let remainderFrames: Int
    public let validFrames: Int64
}

public enum CAFInspector {
    public static func inspect(_ url: URL) throws -> CAFInfo {
        var fileID: AudioFileID?
        try check(AudioFileOpenURL(url as CFURL, .readPermission, kAudioFileCAFType, &fileID), "AudioFileOpenURL")
        guard let file = fileID else { throw PackError.coreAudio(status: -1, call: "AudioFileOpenURL") }
        defer { AudioFileClose(file) }

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(AudioFileGetProperty(file, kAudioFilePropertyDataFormat, &size, &asbd), "DataFormat")

        var cookie: Data?
        var cookieSize: UInt32 = 0
        let cookieStatus = AudioFileGetPropertyInfo(file, kAudioFilePropertyMagicCookieData, &cookieSize, nil)
        // Нет cookie — штатно (unsupported property); любая другая ошибка настоящая.
        if cookieStatus != kAudioFileUnsupportedPropertyError { try check(cookieStatus, "MagicCookieInfo") }
        if cookieStatus == 0, cookieSize > 0 {
            var bytes = [UInt8](repeating: 0, count: Int(cookieSize))
            try check(AudioFileGetProperty(file, kAudioFilePropertyMagicCookieData, &cookieSize, &bytes), "MagicCookieData")
            cookie = Data(bytes.prefix(Int(cookieSize)))
        }

        var packets: UInt64 = 0
        size = UInt32(MemoryLayout<UInt64>.size)
        try check(AudioFileGetProperty(file, kAudioFilePropertyAudioDataPacketCount, &size, &packets), "PacketCount")

        var table = AudioFilePacketTableInfo()
        size = UInt32(MemoryLayout<AudioFilePacketTableInfo>.size)
        let tableStatus = AudioFileGetProperty(file, kAudioFilePropertyPacketTableInfo, &size, &table)
        if tableStatus == kAudioFileUnsupportedPropertyError {
            table = AudioFilePacketTableInfo(mNumberValidFrames: Int64(packets) * Int64(asbd.mFramesPerPacket),
                                             mPrimingFrames: 0, mRemainderFrames: 0)
        } else {
            try check(tableStatus, "PacketTableInfo")
        }

        return CAFInfo(formatID: asbd.mFormatID, sampleRate: asbd.mSampleRate,
                       channels: Int(asbd.mChannelsPerFrame), framesPerPacket: Int(asbd.mFramesPerPacket),
                       magicCookie: cookie, packetCount: Int64(packets),
                       primingFrames: Int(table.mPrimingFrames), remainderFrames: Int(table.mRemainderFrames),
                       validFrames: table.mNumberValidFrames)
    }
}
