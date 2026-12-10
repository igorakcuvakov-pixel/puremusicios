import AVFoundation
import Foundation
import Core

/// Что за звук в файле пользователя (импорт, план 06) → `SourceInfo` для `Packer.pack`.
/// Контейнер — по первым байтам, кодек — у AVAudioFile. Ogg — свой разбор: AVAudioFile Ogg не читает.
/// Битрейт — средний: размер файла на длительность. Любая ошибка наружу — `PackError`.
public enum SourceProbe {
    public static func inspect(_ url: URL) throws -> SourceInfo {
        do {
            return try inspectUnnormalized(url)
        } catch {
            throw PackError.normalize(error)
        }
    }

    static func inspectUnnormalized(_ url: URL) throws -> SourceInfo {
        let head = try readHead(url)
        let size = try FileSize.bytes(url)
        if head.starts(with: Data("OggS".utf8)) {
            if head.range(of: Data("\u{01}vorbis".utf8)) != nil { throw PackError.unsupportedCodec("vorbis") }
            let stream = try OggOpusDemuxer.demux(url: url)
            return SourceInfo(codec: .opus, container: .ogg, kbps: kbps(size, stream.durationSeconds), lossless: false,
                              sampleRate: 48_000)
        }
        if head.starts(with: Data("FORM".utf8)) { throw PackError.unsupportedCodec("AIFF") }
        let container = try container(of: head)
        let file = try AVAudioFile(forReading: url)
        let rate = Int(file.fileFormat.sampleRate)
        let seconds = file.fileFormat.sampleRate > 0 ? Double(file.length) / file.fileFormat.sampleRate : 0
        let average = kbps(size, seconds)
        switch file.fileFormat.streamDescription.pointee.mFormatID {
        case kAudioFormatMPEGLayer3:
            return SourceInfo(codec: .mp3, container: .mp3, kbps: average, lossless: false, sampleRate: rate)
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2:
            guard container == .mp4 || container == .caf else { throw PackError.unsupportedCodec("AAC без контейнера") }
            return SourceInfo(codec: .aac, container: container, kbps: average, lossless: false, sampleRate: rate)
        case kAudioFormatAppleLossless:
            return SourceInfo(codec: .alac, container: container, kbps: average, lossless: true, sampleRate: rate)
        case kAudioFormatFLAC:
            return SourceInfo(codec: .flac, container: .flac, kbps: average, lossless: true, sampleRate: rate)
        case kAudioFormatLinearPCM:
            return SourceInfo(codec: .pcm, container: container, kbps: average, lossless: true, sampleRate: rate)
        case kAudioFormatOpus:
            return SourceInfo(codec: .opus, container: container, kbps: average, lossless: false, sampleRate: 48_000)
        case let other:
            throw PackError.unsupportedCodec(fourCC(other))
        }
    }

    /// Контейнер по сигнатуре. ADTS (AAC без контейнера) отказывается здесь же: отдать его как есть Packer не может.
    static func container(of head: Data) throws -> AudioContainer {
        let bytes = [UInt8](head)
        func ascii(_ range: Range<Int>) -> String {
            range.upperBound <= bytes.count ? String(decoding: bytes[range], as: UTF8.self) : ""
        }
        if ascii(0..<4) == "fLaC" { return .flac }
        if ascii(0..<4) == "caff" { return .caf }
        if ascii(0..<4) == "RIFF", ascii(8..<12) == "WAVE" { return .wav }
        if ascii(4..<8) == "ftyp" { return .mp4 }
        if ascii(0..<3) == "ID3" { return .mp3 }
        if bytes.count >= 2, bytes[0] == 0xFF {
            if bytes[1] & 0xF6 == 0xF0 { throw PackError.unsupportedCodec("AAC без контейнера") }   // ADTS: layer 00
            if bytes[1] & 0xE0 == 0xE0 { return .mp3 }                                              // кадр MPEG audio
        }
        throw PackError.unsupportedCodec("неизвестный контейнер")
    }

    static func readHead(_ url: URL, count: Int = 64) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try handle.read(upToCount: count) ?? Data()
    }

    static func kbps(_ bytes: Int64, _ seconds: Double) -> Int {
        seconds > 0 ? Int((Double(bytes) * 8 / seconds / 1_000).rounded()) : 0
    }

    /// «.mp1», «ac-3» — для честного «формат не поддерживается».
    static func fourCC(_ id: AudioFormatID) -> String {
        String(decoding: [24, 16, 8, 0].map { UInt8((id >> $0) & 0xFF) }, as: UTF8.self)
    }
}
