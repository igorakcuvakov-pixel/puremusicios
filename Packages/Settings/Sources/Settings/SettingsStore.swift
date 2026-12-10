import Foundation
import Observation

/// Значение, которое умеет лежать в UserDefaults: Bool, Int, Double, String, Data, массивы и Optional из них,
/// перечисления с raw-значением (`enum Layout: String, SettingsValue {}` — реализация готова).
public protocol SettingsValue: Sendable {
    /// Из того, что вернул `UserDefaults.object(forKey:)`. Значение другого типа → nil (читается значение по умолчанию).
    init?(storedValue: Any)
    /// Что положить в UserDefaults; nil — удалить ключ.
    var storedValue: Any? { get }
}

/// Ключ настройки со значением по умолчанию. Ключи объявляет тот, кому настройка нужна, рядом со своей секцией:
/// ```swift
/// extension SettingsKey where Value == Bool {
///     static var liveCover: Self { .init("player.liveCover", default: true) }
/// }
/// // чтение и запись: settings[.liveCover]; в SwiftUI: Toggle("Живая обложка", isOn: $settings[.liveCover])
/// ```
/// Равенство и хеш — по имени (нужно для `$settings[key]` в SwiftUI).
public struct SettingsKey<Value: SettingsValue>: Hashable, Sendable {
    /// Имя без префикса: в UserDefaults лежит под «plastinka.<name>».
    public let name: String
    public let defaultValue: Value

    public init(_ name: String, default defaultValue: Value) {
        self.name = name
        self.defaultValue = defaultValue
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.name == rhs.name }
    public func hash(into hasher: inout Hasher) { hasher.combine(name) }
}

/// Настройки приложения: ключ-значение поверх UserDefaults с префиксом «plastinka.».
/// Наблюдаемое: вид, который прочитал любую настройку, перерисуется после записи или сброса любой из них
/// (настройки меняются редко — точность до ключа не нужна).
@MainActor @Observable
public final class SettingsStore {
    public nonisolated static let prefix = "plastinka."

    @ObservationIgnored let defaults: UserDefaults
    /// Номер правки: чтение отмечает его, запись меняет — так наблюдатели узнают о записи.
    private var revision = 0

    /// `defaults` — `.standard` в приложении, `UserDefaults(suiteName:)` в тестах.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public subscript<Value>(key: SettingsKey<Value>) -> Value {
        get {
            _ = revision
            guard let object = defaults.object(forKey: Self.storageKey(key)),
                  let value = Value(storedValue: object) else { return key.defaultValue }
            return value
        }
        set {
            if let stored = newValue.storedValue {
                defaults.set(stored, forKey: Self.storageKey(key))
            } else {
                defaults.removeObject(forKey: Self.storageKey(key))
            }
            revision += 1
        }
    }

    /// Вернуть значение по умолчанию (ключ удаляется).
    public func reset<Value>(_ key: SettingsKey<Value>) {
        defaults.removeObject(forKey: Self.storageKey(key))
        revision += 1
    }

    /// Записали мимо подписки (восстановление из копии, план 23): наблюдатели перечитают настройки.
    func touch() {
        revision += 1
    }

    nonisolated static func storageKey<Value>(_ key: SettingsKey<Value>) -> String {
        prefix + key.name
    }
}

// MARK: - Типы значений

extension Bool: SettingsValue {
    public init?(storedValue: Any) {
        guard let value = storedValue as? Bool else { return nil }
        self = value
    }
    public var storedValue: Any? { self }
}

extension Int: SettingsValue {
    public init?(storedValue: Any) {
        guard let value = storedValue as? Int else { return nil }
        self = value
    }
    public var storedValue: Any? { self }
}

extension Double: SettingsValue {
    public init?(storedValue: Any) {
        guard let value = storedValue as? Double else { return nil }
        self = value
    }
    public var storedValue: Any? { self }
}

extension String: SettingsValue {
    public init?(storedValue: Any) {
        guard let value = storedValue as? String else { return nil }
        self = value
    }
    public var storedValue: Any? { self }
}

extension Data: SettingsValue {
    public init?(storedValue: Any) {
        guard let value = storedValue as? Data else { return nil }
        self = value
    }
    public var storedValue: Any? { self }
}

extension Array: SettingsValue where Element: SettingsValue {
    /// Хоть один элемент другого типа — весь массив не годится.
    public init?(storedValue: Any) {
        guard let items = storedValue as? [Any] else { return nil }
        var result: [Element] = []
        for item in items {
            guard let element = Element(storedValue: item) else { return nil }
            result.append(element)
        }
        self = result
    }
    public var storedValue: Any? { compactMap(\.storedValue) }
}

extension Optional: SettingsValue where Wrapped: SettingsValue {
    public init?(storedValue: Any) {
        guard let value = Wrapped(storedValue: storedValue) else { return nil }
        self = .some(value)
    }
    /// nil — ключ удаляется.
    public var storedValue: Any? { flatMap(\.storedValue) }
}

extension SettingsValue where Self: RawRepresentable, RawValue: SettingsValue {
    /// Незнакомое raw-значение — nil (читается значение по умолчанию).
    public init?(storedValue: Any) {
        guard let raw = RawValue(storedValue: storedValue) else { return nil }
        self.init(rawValue: raw)
    }
    public var storedValue: Any? { rawValue.storedValue }
}
