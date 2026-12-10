import Foundation
import Core
@testable import Library

func makeStore() throws -> LibraryStore {
    let root = FileManager.default.temporaryDirectory.appending(path: "lib-\(UUID().uuidString)", directoryHint: .isDirectory)
    return try LibraryStore(paths: StoragePaths(root: root))
}

/// Временный файл версии, как его оставляет Packer: Music/<id>.tmp.<ext>.
func makeTemporaryFile(_ store: LibraryStore, name: String, ext: String = "caf", bytes: Int = 1_000) throws -> URL {
    let url = FileNaming.temporaryURL(base: store.paths.musicDir.appending(path: name), ext: ext)
    try Data(repeating: 7, count: bytes).write(to: url)
    return url
}

extension PackedVersion {
    static func sample(id: String, temporaryURL: URL) -> PackedVersion {
        PackedVersion(id: id, temporaryURL: temporaryURL, codec: .opus, kbps: 137, mode: .remux, step: .transparent,
                      sizeBytes: 3_876_625, loudnessLUFS: -8.9, peakDB: -0.3, gainDB: -5.1)
    }
}

extension NewTrack {
    /// Example A спеки.
    static func kino(videoID: String = "xK3pQ9mZ2aB", artist: String = "Кино", album: String? = "Звезда по имени Солнце",
                     cover: CoverRecord? = .sample()) -> NewTrack {
        NewTrack(title: "Звезда по имени Солнце", artistName: artist, albumTitle: album, durationMs: 225_000,
                 passport: Passport(provider: .youtube, providerID: videoID,
                                    source: SourceInfo(codec: .opus, container: .webm, kbps: 137, lossless: false,
                                                       sampleRate: 48_000),
                                    fetchedAt: Date(timeIntervalSince1970: 1_796_493_700)),
                 cover: cover)
    }
}

extension CoverRecord {
    static func sample(sha256: String = String(repeating: "9b41", count: 16)) -> CoverRecord {
        CoverRecord(sha256: sha256, source: .youtubeFrame, width: 544, height: 544, tintHex: "#6b2f17")
    }
}
