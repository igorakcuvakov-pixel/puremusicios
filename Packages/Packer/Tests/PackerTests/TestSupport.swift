import Foundation
import Core

extension SourceInfo {
    static func opusWebM(_ kbps: Int) -> SourceInfo {
        SourceInfo(codec: .opus, container: .webm, kbps: kbps, lossless: false, sampleRate: 48_000)
    }
    /// YouTube itag 251.
    static let yt251 = opusWebM(137)
    /// YouTube itag 140.
    static let yt140 = SourceInfo(codec: .aac, container: .mp4, kbps: 129, lossless: false, sampleRate: 44_100)
    static let flacCD = SourceInfo(codec: .flac, container: .flac, kbps: 900, lossless: true, sampleRate: 44_100)
    static let oggOpus128 = SourceInfo(codec: .opus, container: .ogg, kbps: 128, lossless: false, sampleRate: 48_000)
}

/// Little-endian байты целого.
func le<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
    withUnsafeBytes(of: value.littleEndian) { Array($0) }
}

/// OpusHead по RFC 7845 §5.1, mapping family 0. 19 байт.
func opusHeadBytes(channels: UInt8 = 2, preSkip: UInt16 = 312, rate: UInt32 = 48_000, gain: Int16 = 0) -> [UInt8] {
    Array("OpusHead".utf8) + [1, channels] + le(preSkip) + le(rate) + le(gain) + [0]
}

enum Fixture {
    struct Missing: Error { let name: String }

    /// URL фикстуры из Tests/PackerTests/Fixtures, например "opus251-10s.webm".
    static func url(_ name: String) throws -> URL {
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        guard let url = Bundle.module.url(forResource: base, withExtension: ext, subdirectory: "Fixtures") else {
            throw Missing(name: name)
        }
        return url
    }
}

/// Отдельная временная папка на каждый тест (тесты Swift Testing идут параллельно). Удаляется после теста
/// (набор с `.cleansTemp`), иначе — при выходе процесса тестов.
func makeTempDir() throws -> URL {
    let dir = TempFiles.url("plastinka")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}
