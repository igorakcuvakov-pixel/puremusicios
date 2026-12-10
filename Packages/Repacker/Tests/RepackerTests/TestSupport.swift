import AVFoundation
import Foundation
import Core
import Library
import Packer

/// Библиотека во временной папке (`TempFiles` удалит её после теста).
func makeStore() throws -> LibraryStore {
    try LibraryStore(paths: StoragePaths(root: TempFiles.url("repacker")))
}

/// Синус 3 с, 48 кГц, стерео → WAV во временной папке.
func makeSineWAV(seconds: Double = 3, frequency: Double = 440) throws -> URL {
    let url = TempFiles.url("sine", suffix: ".wav")
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    let frames = AVAudioFrameCount(seconds * 48_000)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    for channel in 0..<2 {
        let data = buffer.floatChannelData![channel]
        for i in 0..<Int(frames) { data[i] = Float(0.3 * sin(2 * .pi * frequency * Double(i) / 48_000)) }
    }
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000,
                                   AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                                   AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
    let file = try AVAudioFile(forWriting: url, settings: settings)
    try file.write(from: buffer)
    return url
}

/// Трек библиотеки с настоящим Opus 128 в CAF (ступень «Прозрачно»), как после первичной упаковки.
@discardableResult
func addOpusTrack(_ store: LibraryStore, name: String, frequency: Double = 440) throws -> (trackID: String, versionID: String) {
    let wav = try makeSineWAV(frequency: frequency)
    let versionID = "v-\(name)"
    let source = SourceInfo(codec: .pcm, container: .wav, kbps: 1_536, lossless: true, sampleRate: 48_000)
    let packed = try Packer().pack(raw: wav, source: source, step: .transparent,
                                   outputBase: store.paths.musicDir.appending(path: versionID))
    let version = PackedVersion(id: versionID, temporaryURL: packed.url, codec: .opus, kbps: 128, mode: .encode,
                                step: .transparent, sizeBytes: packed.sizeBytes, loudnessLUFS: packed.loudnessLUFS,
                                peakDB: packed.peakDBFS, gainDB: packed.gainDB)
    let track = NewTrack(title: "Трек \(name)", artistName: "Синус", albumTitle: nil, durationMs: 3_000,
                         passport: Passport(provider: .fileImport, providerID: name, source: source,
                                            fetchedAt: Date(timeIntervalSince1970: 1_796_493_700)),
                         cover: nil)
    let trackID = try store.commitVersion(version, newTrack: track)
    return (trackID, versionID)
}

/// Файлы Music/ по имени.
func musicFiles(_ store: LibraryStore) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: store.paths.musicDir.path(percentEncoded: false)).sorted()
}

func backupFiles(_ store: LibraryStore) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: store.paths.backupDir.path(percentEncoded: false))) ?? []).sorted()
}

/// Ящик для значения из @Sendable-замыкания.
final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

extension RepackCandidate {
    static func opus(_ id: String, kbps: Int = 137, step: QualityStep? = .transparent, seconds: Int = 240,
                     sizeBytes: Int64? = nil, createdAt: String = "2026-12-01T10:00:00Z",
                     codec: Codec = .opus, path: String? = nil) -> RepackCandidate {
        RepackCandidate(trackID: id, versionID: "v-\(id)", relativePath: path ?? "Music/v-\(id).caf", codec: codec,
                        kbps: kbps, step: step,
                        sizeBytes: sizeBytes ?? QualityLadder.payloadBytes(kbps: kbps, seconds: Double(seconds)),
                        durationMs: seconds * 1_000, createdAt: createdAt, sourceKbps: kbps, sourceLossless: false)
    }
}
