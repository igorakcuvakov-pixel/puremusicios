import CoreFoundation
import Foundation

/// Настройки в резервной копии (план 23): все ключи «plastinka.*» из UserDefaults, кроме состояния работы
/// (`repack.*` — намерение и «остановлено» перепаковки). Новые настройки других потоков попадают сюда сами.
/// JSON-объект «имя без префикса → значение с типом»:
/// `{"player.localEngine": {"bool": true}, "player.tempoNudgeCap": {"int": 6}, "quality.step": {"string": "max"},
///   "player.layout": {"json": {…}}, "sources.disabled": {"array": [{"string": "jamendo"}]}}`.
/// `json` — `Data` с JSON внутри (составные настройки), `data` — прочие байты (base64).
public enum SettingsBackup {
    /// Не настройки, а состояние работы приложения на этом телефоне.
    public static let excludedPrefixes = ["repack."]

    public struct Diff: Equatable, Sendable {
        /// Ключей нет у нас — появятся.
        public var added: [String] = []
        /// Есть, но другие — заменятся (только «Заменить всё»).
        public var changed: [String] = []
        /// Есть у нас, нет в копии — вернутся к значениям по умолчанию (только «Заменить всё»).
        public var removed: [String] = []

        public init() {}

        public var count: Int { added.count + changed.count + removed.count }
    }

    /// Настройки → JSON (ключи по алфавиту).
    public static func export(from defaults: UserDefaults) throws -> Data {
        var object: [String: Any] = [:]
        for (name, value) in current(defaults) {
            if let tagged = tag(value) { object[name] = tagged }
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Что изменит `apply`: «Объединить» — только отсутствующие ключи; «Заменить всё» — всё по копии.
    public static func diff(_ data: Data, against defaults: UserDefaults, replacing: Bool) throws -> Diff {
        let incoming = try decode(data)
        let local = current(defaults)
        var diff = Diff()
        for (name, value) in incoming.sorted(by: { $0.key < $1.key }) {
            guard let mine = local[name] else {
                diff.added.append(name)
                continue
            }
            if replacing, !same(mine, value) { diff.changed.append(name) }
        }
        if replacing {
            diff.removed = local.keys.filter { incoming[$0] == nil }.sorted()
        }
        return diff
    }

    /// Применить. Возвращает, что изменилось.
    @discardableResult
    public static func apply(_ data: Data, to defaults: UserDefaults, replacing: Bool) throws -> Diff {
        let changes = try diff(data, against: defaults, replacing: replacing)
        let incoming = try decode(data)
        for name in changes.added + changes.changed {
            defaults.set(incoming[name], forKey: SettingsStore.prefix + name)
        }
        for name in changes.removed {
            defaults.removeObject(forKey: SettingsStore.prefix + name)
        }
        return changes
    }

    // MARK: - Внутри

    /// Свои ключи без префикса, кроме исключённых.
    static func current(_ defaults: UserDefaults) -> [String: Any] {
        var out: [String: Any] = [:]
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(SettingsStore.prefix) {
            let name = String(key.dropFirst(SettingsStore.prefix.count))
            guard !name.isEmpty, !excludedPrefixes.contains(where: { name.hasPrefix($0) }) else { continue }
            out[name] = value
        }
        return out
    }

    /// JSON копии → значения для UserDefaults. Незнакомый тег — значение пропускается (вперёд-совместимость).
    static func decode(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: Any] = [:]
        for (name, tagged) in object {
            guard !excludedPrefixes.contains(where: { name.hasPrefix($0) }), let value = untag(tagged) else { continue }
            out[name] = value
        }
        return out
    }

    /// Значение UserDefaults → `{"тип": значение}`. Неизвестный тип (дата и т. п.) — nil.
    static func tag(_ value: Any) -> [String: Any]? {
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return ["bool": number.boolValue] }
            if CFNumberIsFloatType(number) { return ["double": number.doubleValue] }
            return ["int": number.int64Value]
        }
        if let string = value as? String { return ["string": string] }
        if let data = value as? Data {
            if let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
               json is [String: Any] || json is [Any] {
                return ["json": json]
            }
            return ["data": data.base64EncodedString()]
        }
        if let array = value as? [Any] {
            let items = array.compactMap(tag)
            return items.count == array.count ? ["array": items] : nil
        }
        if let dictionary = value as? [String: Any] {
            var items: [String: Any] = [:]
            for (key, item) in dictionary {
                guard let tagged = tag(item) else { return nil }
                items[key] = tagged
            }
            return ["dict": items]
        }
        return nil
    }

    static func untag(_ tagged: Any) -> Any? {
        guard let object = tagged as? [String: Any], object.count == 1, let (type, value) = object.first else { return nil }
        switch type {
        case "bool": return (value as? NSNumber)?.boolValue
        case "int": return (value as? NSNumber)?.intValue
        case "double": return (value as? NSNumber)?.doubleValue
        case "string": return value as? String
        case "data": return (value as? String).flatMap { Data(base64Encoded: $0) }
        case "json":
            guard JSONSerialization.isValidJSONObject(value) else { return nil }
            return try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        case "array":
            guard let items = value as? [Any] else { return nil }
            let values = items.compactMap(untag)
            return values.count == items.count ? values : nil
        case "dict":
            guard let items = value as? [String: Any] else { return nil }
            var out: [String: Any] = [:]
            for (key, item) in items {
                guard let value = untag(item) else { return nil }
                out[key] = value
            }
            return out
        default: return nil
        }
    }

    /// Равны по смыслу: JSON-данные — по разобранному JSON (порядок ключей не важен).
    static func same(_ lhs: Any, _ rhs: Any) -> Bool {
        if let a = lhs as? Data, let b = rhs as? Data {
            if a == b { return true }
            guard let x = try? JSONSerialization.jsonObject(with: a), let y = try? JSONSerialization.jsonObject(with: b)
            else { return false }
            return (x as AnyObject).isEqual(y)
        }
        return (lhs as AnyObject).isEqual(rhs)
    }
}

extension SettingsStore {
    /// Настройки из копии; виды, читающие настройки, перерисуются. Возвращает, что изменилось.
    @discardableResult
    public func restore(_ data: Data, replacing: Bool) throws -> SettingsBackup.Diff {
        let changes = try SettingsBackup.apply(data, to: defaults, replacing: replacing)
        touch()
        return changes
    }

    /// Что изменит `restore`.
    public func restoreDiff(_ data: Data, replacing: Bool) throws -> SettingsBackup.Diff {
        try SettingsBackup.diff(data, against: defaults, replacing: replacing)
    }

    /// Текущие настройки для копии.
    public func exportBackup() throws -> Data {
        try SettingsBackup.export(from: defaults)
    }
}
