import Foundation

/// Честные ошибки миксапов — текст для пользователя по-русски.
public enum MashupError: Error, Equatable, Sendable, LocalizedError {
    /// Источник клипа удалён из библиотеки.
    case sourceMissing(title: String)
    /// Клипу нужны стемы, а трек ещё не разделён.
    case stemsNotReady(title: String)
    /// Файл источника не читается.
    case unreadableSource(title: String, detail: String)
    /// Растяжение или запись клипа не удались.
    case clipFailed(title: String, detail: String)
    /// В проекте нечего сводить.
    case emptyProject
    /// Сведение не записалось.
    case mixFailed(String)
    /// Упаковка рендера не удалась.
    case packFailed(String)
    /// Трек не лёг в библиотеку.
    case commitFailed(String)
    /// Стилю нужна сетка долей (Chopped & Screwed рубит по тактам), а у трека её нет.
    case styleNeedsGrid(title: String, style: String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .sourceMissing(let title):
            "Трека «\(title)» больше нет в библиотеке — уберите его клипы"
        case .stemsNotReady(let title):
            "Стемы «\(title)» ещё не готовы — сначала разделите трек"
        case .unreadableSource(let title, let detail):
            "Не получилось прочитать «\(title)»: \(detail)"
        case .clipFailed(let title, let detail):
            "Не получилось подготовить клип «\(title)»: \(detail)"
        case .emptyProject:
            "В миксапе нет ни одного клипа"
        case .mixFailed(let detail):
            "Не получилось свести миксап: \(detail)"
        case .packFailed(let detail):
            "Не получилось упаковать миксап: \(detail)"
        case .commitFailed(let detail):
            "Не получилось сохранить миксап в библиотеку: \(detail)"
        case .styleNeedsGrid(let title, let style):
            "\(style) рубит по тактам, а ритм «\(title)» не найден — без анализа трека этот стиль не сделать"
        case .cancelled:
            "Отменено"
        }
    }
}
