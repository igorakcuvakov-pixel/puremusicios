import Foundation

/// Рубка Chopped & Screwed (план 24): в последнем такте каждой группы из `everyBars` тактов доли идут как
/// [1, 1, 2, 3, …] — первая повторяется, последняя пропадает, такт той же длины, сетка не плывёт; с заиканием —
/// [½1, ½1, 1, 2, …]. Звено — переключаемая задержка: план — моменты, где меняется задержка чтения
/// (0 → ½ доли → доля → 0 на следующей сильной доле). Кадры — время контента (до varispeed), доля — от длины
/// своего такта (темп плывёт — доля следует).
public struct ChopPlan: Equatable, Sendable {
    public struct Switch: Equatable, Sendable {
        public var frame: Int
        public var delay: Int
    }

    /// По возрастанию кадра; до первого — задержка 0.
    public var switches: [Switch]

    /// Доля короче 0,1 с или длиннее 2 с — такт не рубится (сетка сомнительная, линия задержки разрослась бы).
    static let beatRange = 0.1...2.0

    public var maxDelay: Int { switches.map(\.delay).max() ?? 0 }

    public static func make(downbeats: [Int], meter: Int, everyBars: Int, stutter: Bool,
                            sampleRate: Double = MashupConstants.sampleRate) -> ChopPlan {
        guard everyBars >= 1, downbeats.count >= 2 else { return ChopPlan(switches: []) }
        let beats = max(1, meter)
        var switches: [Switch] = []
        for k in 0..<(downbeats.count - 1) where (k + 1) % everyBars == 0 {
            let start = downbeats[k], end = downbeats[k + 1]
            let beat = Double(end - start) / Double(beats)
            guard beatRange.contains(beat / sampleRate) else { continue }
            let half = Int((beat / 2).rounded()), whole = Int(beat.rounded())
            var bar: [Switch] = []
            if stutter { bar.append(Switch(frame: start + half, delay: half)) }
            if beats >= 2 { bar.append(Switch(frame: start + whole, delay: whole)) }
            guard !bar.isEmpty else { continue }
            switches += bar
            switches.append(Switch(frame: end, delay: 0))
        }
        return ChopPlan(switches: switches)
    }

    /// Последнее переключение не позже `frame` (индекс); nil — ещё не было.
    func index(atOrBefore frame: Int) -> Int? {
        var lo = 0, hi = switches.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if switches[mid].frame <= frame { lo = mid + 1 } else { hi = mid }
        }
        return lo == 0 ? nil : lo - 1
    }
}

/// Звено рубки: линия задержки на долю и чтение по плану с рампой 5 мс на каждом переключении (линейный кроссфейд
/// прежней и новой задержки — без щелчка). Зависит только от кадра контента: на всех дорожках одинаково.
final class Chopper {
    private(set) var plan: ChopPlan
    private let line: DelayLine
    private var cursor: Int?
    static let rampFrames = 240

    init(plan: ChopPlan) {
        self.plan = plan
        line = DelayLine(maxFrames: plan.maxDelay + 2)
    }

    /// Новый план на ходу («Сила»): линия задержки остаётся, если вмещает новую долю.
    func fits(_ next: ChopPlan) -> Bool { next.maxDelay + 2 <= line.size - 4 }

    func set(_ next: ChopPlan) {
        plan = next
        cursor = nil
    }

    /// Курсор на кадре: подряд — шаг вперёд, после перемотки — двоичный поиск.
    @inline(__always)
    private func seek(_ frame: Int) -> Int? {
        let switches = plan.switches
        if let c = cursor, switches[c].frame <= frame {
            var k = c
            while k + 1 < switches.count, switches[k + 1].frame <= frame { k += 1 }
            cursor = k
        } else if cursor == nil, let first = switches.first, first.frame > frame {
            return nil
        } else {
            cursor = plan.index(atOrBefore: frame)
        }
        return cursor
    }

    @inline(__always)
    func process(_ l: inout Float, _ r: inout Float, frame: Int) {
        line.push(l, r)
        guard !plan.switches.isEmpty, let k = seek(frame) else { return }
        let to = Double(plan.switches[k].delay)
        let since = frame - plan.switches[k].frame
        if since >= Self.rampFrames {
            if to == 0 { return }
            l = line.readLeft(to)
            r = line.readRight(to)
            return
        }
        let from = Double(k > 0 ? plan.switches[k - 1].delay : 0)
        let g = Float(since) / Float(Self.rampFrames)
        l = line.readLeft(from) * (1 - g) + line.readLeft(to) * g
        r = line.readRight(from) * (1 - g) + line.readRight(to) * g
    }
}
