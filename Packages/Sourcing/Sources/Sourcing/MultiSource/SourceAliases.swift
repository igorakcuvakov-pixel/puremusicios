import Foundation
import Synchronization

/// Строка поиска → ключ трека, под которым он лёг в библиотеку, если сохранён с другого источника
/// («youtube:abc» → «archive:A_Moon_Shaped_Pool/…/11 True Love Waits.flac»). По нему на строке ✓, а тап играет из
/// библиотеки. Файл JSON в Application Support пишется под замком при каждой правке. Не записался — ✓ таких строк
/// пропадёт после перезапуска, сами треки целы.
public final class SourceAliases: Sendable {
    private let file: URL
    private let map: Mutex<[String: String]>

    public init(file: URL) {
        self.file = file
        let saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
        map = Mutex(saved ?? [:])
    }

    public func target(of key: String) -> String? {
        map.withLock { $0[key] }
    }

    /// Строки, которые ведут к этому треку.
    public func anchors(of target: String) -> [String] {
        map.withLock { $0.filter { $0.value == target }.map(\.key).sorted() }
    }

    /// Ключи библиотеки и строки, которые к ним ведут (для ✓).
    public func expand(_ keys: Set<String>) -> Set<String> {
        map.withLock { m in keys.union(m.filter { keys.contains($0.value) }.map(\.key)) }
    }

    public func set(_ key: String, to target: String) {
        update { $0[key] = target }
    }

    public func remove(_ key: String) {
        update { $0[key] = nil }
    }

    /// Трек библиотеки сменил источник («Скачать из другого источника…»): прежний ключ и все строки, что вели к нему,
    /// теперь ведут к новому — строка прежнего источника в «Поиске» по-прежнему ✓ и играет из библиотеки. Новый ключ
    /// сам стал ключом трека: его прежний псевдоним снимается.
    public func retarget(from old: String, to new: String) {
        guard old != new else { return }
        update { m in
            for (key, value) in m where value == old { m[key] = new }
            m[old] = new
            m[new] = nil
        }
    }

    private func update(_ change: (inout [String: String]) -> Void) {
        let file = self.file
        map.withLock { m in
            change(&m)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(m).write(to: file, options: .atomic)
        }
    }
}
