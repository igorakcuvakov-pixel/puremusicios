import Foundation

/// «Случайное на сегодня» для плиток «Моё»: выбор не меняется весь местный календарный день (и между запусками),
/// а после местной полуночи становится другим. Без `Hasher`/`hashValue` — они у Swift случайны на каждый запуск:
/// здесь FNV-1a по строке «yyyy-MM-dd|соль плитки» и перемешивание SplitMix64.
public enum DailyPick {
    /// Плитки с «случайным на сегодня»; у каждой своя соль, поэтому три плитки не берут один и тот же индекс.
    public enum Tile: String, Sendable, CaseIterable {
        case albums, artists, tracks
    }

    /// «2026-12-08» по местному календарю.
    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Зерно дня для плитки: FNV-1a 64 бит по «день|соль», затем SplitMix64.
    public static func seed(dayKey: String, tile: Tile) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in "\(dayKey)|\(tile.rawValue)".utf8 {
            h ^= UInt64(byte)
            h = h &* 0x0000_0100_0000_01b3
        }
        h = h &+ 0x9e37_79b9_7f4a_7c15
        h = (h ^ (h >> 30)) &* 0xbf58_476d_1ce4_e5b9
        h = (h ^ (h >> 27)) &* 0x94d0_49bb_1331_11eb
        return h ^ (h >> 31)
    }

    /// Индекс среди `count` кандидатов: `seed % count`.
    public static func index(count: Int, dayKey: String, tile: Tile) -> Int? {
        count > 0 ? Int(seed(dayKey: dayKey, tile: tile) % UInt64(count)) : nil
    }

    /// Выбор дня из кандидатов. Порядок — стабильный (по id), а не тот, что в списке на экране, поэтому сортировка
    /// и недавняя активность выбор не двигают. Удалили выбранное — на следующем обновлении выбор среди оставшихся.
    public static func pick<T: Identifiable>(_ items: [T], tile: Tile, now: Date = Date(),
                                              calendar: Calendar = .current) -> T? where T.ID == String {
        let stable = items.sorted { $0.id < $1.id }
        guard let i = index(count: stable.count, dayKey: dayKey(now, calendar: calendar), tile: tile) else { return nil }
        return stable[i]
    }
}
