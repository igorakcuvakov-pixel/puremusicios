import Foundation

/// Составная настройка (структура): в UserDefaults лежит JSON-`Data`. Битый или чужой JSON — nil, то есть значение
/// по умолчанию ключа. Терпимость к старым и будущим версиям — в `init(from:)` самого типа.
public protocol JSONSettingsValue: SettingsValue, Codable {}

extension JSONSettingsValue {
    public init?(storedValue: Any) {
        guard let data = storedValue as? Data, let value = try? JSONDecoder().decode(Self.self, from: data) else {
            return nil
        }
        self = value
    }

    public var storedValue: Any? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(self)
    }
}
