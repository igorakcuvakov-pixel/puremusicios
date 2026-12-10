import Foundation

/// Эквалайзер в резервной копии библиотеки (план 23): `equalizer.json` как есть — раздел `equalizer` в `library.json`.
public enum EQBackupError: Error, Equatable, Sendable {
    /// Документ из более новой версии приложения: не трогаем.
    case newerSchema(Int)
}

extension EQStore {
    /// Документ → JSON тем же кодировщиком, что пишет `equalizer.json` (даты ISO-8601, ключи по алфавиту).
    public static func encodeBackup(_ document: EQDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(document)
    }

    /// JSON копии → документ. Схема новее нашей — `EQBackupError.newerSchema`.
    public static func decodeBackup(_ data: Data) throws -> EQDocument {
        struct Header: Decodable { let schemaVersion: Int }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let header = try decoder.decode(Header.self, from: data)
        guard header.schemaVersion <= EQDocument.currentSchema else {
            throw EQBackupError.newerSchema(header.schemaVersion)
        }
        return try decoder.decode(EQDocument.self, from: data)
    }
}

extension EQDocument {
    /// «Объединить»: свои профили и привязки важнее; профили копии (по id) и привязки (по выходу) добавляются.
    /// Встроенный профиль, который здесь ещё не трогали, берётся из копии — иначе свежая установка потеряла бы
    /// настроенные «Наушники». Включённость — своя, если её выбирал пользователь; закрепление — своё, если есть.
    public func merging(_ other: EQDocument) -> EQDocument {
        var merged = self
        let pristine = EQDocument.initial
        for profile in other.profiles {
            if let index = merged.profiles.firstIndex(where: { $0.id == profile.id }) {
                if merged.profiles[index] == pristine.profile(profile.id) { merged.profiles[index] = profile }
            } else {
                merged.profiles.append(profile)
            }
        }
        for binding in other.bindings where merged.binding(binding.key) == nil {
            merged.bindings.append(binding)
        }
        if merged.pin == nil, let pin = other.pin, merged.profile(pin.profileID) != nil { merged.pin = pin }
        if merged.enabledByUser != true, other.enabledByUser == true {
            merged.enabled = other.enabled
            merged.enabledByUser = true
        }
        return merged
    }
}
