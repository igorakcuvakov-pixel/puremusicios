import Foundation

/// Честные ошибки разделения — текст для пользователя по-русски (`errorDescription`).
public enum SeparationError: Error, Equatable, Sendable, LocalizedError {
    /// Модели нет в сборке приложения — это ошибка сборки, а не действие пользователя.
    case modelMissing
    /// Модель есть, но Core ML её не загрузил.
    case modelLoadFailed(String)
    /// Модель другой версии: входы/выходы не те, что ждёт обвязка.
    case modelMismatch(String)
    /// Свободной памяти меньше, чем нужно модели.
    case insufficientMemory(availableBytes: Int64, requiredBytes: Int64)
    /// Не хватает места под временный файл и стемы.
    case insufficientDisk(availableBytes: Int64, requiredBytes: Int64)
    /// Файл трека не читается или не декодируется.
    case unreadableAudio(String)
    /// В файле нет ни одного кадра.
    case emptyAudio
    /// Core ML упал на куске.
    case inferenceFailed(String)
    /// Не записались стемы (диск, права).
    case writeFailed(String)
    /// Ключ кэша (id версии файла) не годится в имя папки.
    case invalidCacheKey(String)

    public var errorDescription: String? {
        switch self {
        case .modelMissing:
            "Модель разделения не найдена в приложении"
        case .modelLoadFailed(let detail):
            "Не получилось загрузить модель разделения: \(detail)"
        case .modelMismatch(let detail):
            "Модель разделения в приложении не той версии: \(detail)"
        case .insufficientMemory(let available, let required):
            "Недостаточно памяти для разделения: нужно \(Self.gigabytes(required)), свободно \(Self.gigabytes(available)). "
                + "Закройте другие приложения и повторите."
        case .insufficientDisk(let available, let required):
            "Недостаточно места для разделения: нужно \(Self.gigabytes(required)), свободно \(Self.gigabytes(available))"
        case .unreadableAudio(let detail):
            "Не получилось прочитать трек: \(detail)"
        case .emptyAudio:
            "В треке нет звука — разделять нечего"
        case .inferenceFailed(let detail):
            "Не получилось разделить трек: ошибка модели (\(detail))"
        case .writeFailed(let detail):
            "Не получилось сохранить стемы: \(detail)"
        case .invalidCacheKey(let key):
            "Неверный идентификатор версии файла «\(key)»"
        }
    }

    /// «0,45 ГБ» — как в спеке (§5, Example C).
    static func gigabytes(_ bytes: Int64) -> String {
        let value = Double(bytes) / 1_000_000_000
        return value.formatted(.number.precision(.fractionLength(2)).locale(Locale(identifier: "ru_RU"))) + " ГБ"
    }
}
