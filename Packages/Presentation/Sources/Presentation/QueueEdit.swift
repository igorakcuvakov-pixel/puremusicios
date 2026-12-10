import Foundation

/// Правка «Далее» в листе «Очередь» (редизайн A): убрать, переставить, перейти к элементу. Считается по местам
/// очереди (slot), а не по индексам экрана: пока палец тянул строку, радио могло дописать хвост — правка ложится на
/// свежую очередь. Плеер принимает результат целиком (`replaceUpcoming`), места у элементов новые — метки «радио»
/// переносятся по порядку (`remapped`).
public enum QueueEdit: Equatable, Sendable {
    /// Убрать эти места.
    case remove(Set<UUID>)
    /// Переставить эти места (в их нынешнем порядке) перед `before`; nil — в конец.
    case move(Set<UUID>, before: UUID?)
    /// Перейти к месту: всё до него уходит, он — первый в «Далее» (плеер затем делает «вперёд»).
    case jump(UUID)

    /// Новый порядок «Далее»; nil — правке не на что лечь (места уже нет) или менять нечего.
    public func applied(to upcoming: [UUID]) -> [UUID]? {
        switch self {
        case .remove(let slots):
            let kept = upcoming.filter { !slots.contains($0) }
            return kept.count == upcoming.count ? nil : kept
        case .move(let slots, let before):
            let moving = upcoming.filter { slots.contains($0) }
            guard !moving.isEmpty else { return nil }
            var rest = upcoming.filter { !slots.contains($0) }
            // Встать перед неподвижным местом: цель сама тянется — перед ближайшим неподвижным после неё;
            // цели нет (ушла) или после неё одни тянущиеся — в конец.
            let anchor = before.flatMap { target in
                upcoming.firstIndex(of: target).flatMap { index in upcoming[index...].first { !slots.contains($0) } }
            }
            rest.insert(contentsOf: moving, at: anchor.flatMap { rest.firstIndex(of: $0) } ?? rest.count)
            return rest == upcoming ? nil : rest
        case .jump(let slot):
            guard let index = upcoming.firstIndex(of: slot) else { return nil }
            return Array(upcoming[index...])
        }
    }

    /// Перестановка списка экрана (`onMove`: индексы и место вставки) — правкой по местам.
    public static func move(_ offsets: IndexSet, to destination: Int, in shown: [UUID]) -> QueueEdit {
        let slots = Set(offsets.compactMap { shown.indices.contains($0) ? shown[$0] : nil })
        let before = shown.indices.contains(destination) ? shown[destination] : nil
        return .move(slots, before: before)
    }

    /// Метки «радио» после замены «Далее»: upcoming — места до правки, edited — они же после неё (`applied`), new —
    /// места, которые плеер дал тем же элементам по порядку. Метка edited[i] переходит к new[i]; убранные теряют её;
    /// места вне «Далее» (текущий, сыгранные) сохраняют свои.
    public static func remapped(radio: Set<UUID>, upcoming: [UUID], edited: [UUID], new: [UUID]) -> Set<UUID> {
        var result = radio.subtracting(upcoming)
        for (before, after) in zip(edited, new) where radio.contains(before) {
            result.insert(after)
        }
        return result
    }
}
