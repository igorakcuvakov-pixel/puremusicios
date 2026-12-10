import Foundation
import Library
import Packer
import Separation

/// Стемы миксапов на диске (спека §4.4, G2): после разделения каждый стем — Opus 128 в CAF (48 кГц, стерео)
/// через `OpusEncoder` упаковщика, float32 удаляется; 240 с → ≈ 3,87 МБ на стем вместо ≈ 85 МБ.
/// Кэш — LRU с лимитом 2 ГБ, стемы клипов проектов закреплены.
public enum MashupStems {
    /// Кодек стемов для `StemSeparator(encoding:)`.
    public static let opus = StemEncoding(codec: "opus\(MashupConstants.stemKbps)", sampleRate: 48_000,
                                          bytesPerSecond: Int64(MashupConstants.stemKbps) * 1_000 / 8) { source, destination in
        _ = try OpusEncoder.encode(source: source, to: destination, kbps: MashupConstants.stemKbps)
    }

    /// Версии файлов, стемы которых нужны проектам: клипы со стемами и клипы под стемовым пресетом стиля
    /// («Минус», «Акапелла» — на клипе, дорожке или всём миксапе) во всех проектах.
    public static func pinnedFileVersionIDs(store: LibraryStore) throws -> Set<String> {
        var pinned: Set<String> = []
        let styleStore = MashupStyleStore(paths: store.paths)
        for summary in try store.mashupProjects() {
            guard let project = try store.mashupProject(id: summary.id) else { continue }
            for clip in project.lanes.flatMap(\.clips) where clip.stems?.isEmpty == false {
                pinned.insert(clip.sourceFileVersionID)
            }
            for clip in styleStore.styles(projectID: project.id).stemsNeeded(in: project) {
                pinned.insert(clip.sourceFileVersionID)
            }
        }
        return pinned
    }

    /// LRU: стемы сверх `capBytes` уходят, начиная с давно не использованных; закреплённые проектами
    /// и `alsoKeep` (идущие разделения) остаются. Синхронный: не с главного потока. Возвращает удалённые id.
    @discardableResult
    public static func trim(_ separator: StemSeparator, store: LibraryStore, alsoKeep: Set<String> = [],
                            capBytes: Int64 = MashupConstants.stemCapBytes) throws -> [String] {
        let pinned = try pinnedFileVersionIDs(store: store).union(alsoKeep)
        return separator.trimCache(capBytes: capBytes, pinned: pinned)
    }
}
