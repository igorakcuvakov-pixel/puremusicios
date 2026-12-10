import Foundation
import GRDB

/// Значение JSON резервной копии (`library.json`, спека 2026-12-06-plastinka-library-json): ячейка строки таблицы или
/// непрозрачный раздел (настройки, эквалайзер). BLOB базы — объект `{"base64": "…"}`.
public indirect enum BackupValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([BackupValue])
    case object([String: BackupValue])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([BackupValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: BackupValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    // MARK: - JSON целиком (разделы, которыми владеют другие пакеты)

    /// Любой JSON (настройки, `equalizer.json`) → значение.
    public init(jsonData: Data) throws {
        self = try JSONDecoder().decode(BackupValue.self, from: jsonData)
    }

    /// Обратно в JSON (ключи по алфавиту).
    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    // MARK: - Ячейки базы

    /// Ячейка SQLite → значение. BLOB — `{"base64": …}`.
    public init(_ value: DatabaseValue) {
        switch value.storage {
        case .null: self = .null
        case .int64(let int): self = .int(int)
        case .double(let double): self = .double(double)
        case .string(let string): self = .string(string)
        case .blob(let data): self = .object(["base64": .string(data.base64EncodedString())])
        }
    }

    /// Значение → ячейка SQLite (тип ячейки уточнит аффинность столбца). Массив и объект, кроме BLOB, — текст JSON.
    public var databaseValue: DatabaseValue {
        switch self {
        case .null: return .null
        case .bool(let value): return (value ? 1 : 0).databaseValue
        case .int(let value): return value.databaseValue
        case .double(let value): return value.databaseValue
        case .string(let value): return value.databaseValue
        case .object(let fields):
            if fields.count == 1, case .string(let base64)? = fields["base64"], let data = Data(base64Encoded: base64) {
                return data.databaseValue
            }
            return ((try? jsonData()).map { String(decoding: $0, as: UTF8.self) } ?? "").databaseValue
        case .array:
            return ((try? jsonData()).map { String(decoding: $0, as: UTF8.self) } ?? "").databaseValue
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var intValue: Int64? {
        switch self {
        case .int(let value): return value
        case .double(let value) where value == value.rounded(): return Int64(exactly: value)
        case .bool(let value): return value ? 1 : 0
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .double(let value): return value
        default: return nil
        }
    }

    public var isNull: Bool { self == .null }
}

/// Строка таблицы в копии: столбец → значение. Ключи — имена столбцов схемы приложения.
public typealias BackupRow = [String: BackupValue]

extension Dictionary where Key == String, Value == BackupValue {
    func string(_ column: String) -> String? { self[column]?.stringValue }
    func int(_ column: String) -> Int64? { self[column]?.intValue }
    func double(_ column: String) -> Double? { self[column]?.doubleValue }
}
