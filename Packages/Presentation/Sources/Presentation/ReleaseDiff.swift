import Foundation
import Library
import Sourcing

/// План 20: что из дискографии YouTube Music — новый релиз.
public enum ReleaseDiff {
    public struct Item: Equatable, Sendable {
        public var ref: AlbumRef
        /// На полку «Новые релизы».
        public var isNew: Bool
        /// Затравка первой проверки: на полку может попасть («недавние»), но уведомления о нём нет.
        public var quiet: Bool
    }

    /// Невиданные релизы (по MPREb_…, без повторов). Первая проверка после «Следить» — всё виденное, новым считается
    /// только релиз текущего года (тихо, без уведомления): полку не затапливает вся дискография. Дальше невиданный —
    /// новый; кроме релиза с годом старше прошлого (YouTube дозалил старое) — тот тихо записывается виденным.
    public static func diff(fetched: [AlbumRef], seen: Set<String>, firstCheck: Bool, currentYear: Int) -> [Item] {
        var taken = seen
        var result: [Item] = []
        for ref in fetched where taken.insert(ref.browseID).inserted {
            if firstCheck {
                result.append(Item(ref: ref, isNew: ref.year == currentYear, quiet: true))
            } else {
                let isNew = ref.year.map { $0 >= currentYear - 1 } ?? true
                result.append(Item(ref: ref, isNew: isNew, quiet: !isNew))
            }
        }
        return result
    }
}

/// Подписи релиза на полке и в уведомлении: вид и дата — только настоящая (Deezer) или год YouTube.
public enum ReleaseCaption {
    /// «Альбом» / «Сингл» / «EP»; незнакомый вид — nil.
    public static func kind(_ raw: String) -> String? {
        switch raw {
        case "album": "Альбом"
        case "single": "Сингл"
        case "ep": "EP"
        default: nil
        }
    }

    /// «27 нояб. 2026» из «2026-11-27»; нет даты — год; нет и года — nil (выдуманной даты не бывает).
    public static func when(date: String?, year: Int?) -> String? {
        if let date, let formatted = format(date) { return formatted }
        return year.map(String.init)
    }

    /// «Сингл · 27 нояб. 2026», «Альбом · 2026», «EP · новое» (ни даты, ни года).
    public static func text(kind raw: String, date: String?, year: Int?) -> String {
        [kind(raw), when(date: date, year: year) ?? "новое"].compactMap { $0 }.joined(separator: " · ")
    }

    static let months = ["янв.", "февр.", "мар.", "апр.", "мая", "июн.", "июл.", "авг.", "сент.", "окт.", "нояб.",
                         "дек."]

    static func format(_ date: String) -> String? {
        let parts = date.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        return "\(parts[2]) \(months[parts[1] - 1]) \(parts[0])"
    }
}
