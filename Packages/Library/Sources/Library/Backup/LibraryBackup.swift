import Foundation

/// Уровень экспорта: только `library.json`, плюс обложки, плюс музыка.
public enum BackupLevel: String, Codable, Sendable, CaseIterable {
    case data, covers, full

    public var includesCovers: Bool { self != .data }
    public var includesMusic: Bool { self == .full }
}

/// `library.json` — резервная копия библиотеки (спека `2026-12-06-plastinka-library-json.md`). Версия 1.
/// Таблицы — по именам, строки — «столбец → значение»; ключи, которых декодер не знает, терпятся (вперёд-совместимость).
public struct LibraryBackup: Codable, Sendable, Equatable {
    public static let formatName = "plastinka-library"
    public static let currentVersion = 1
    /// Имя файла внутри папки экспорта.
    public static let fileName = "library.json"

    public var format: String
    public var version: Int
    public var appVersion: String?
    public var appBuild: String?
    /// ISO-8601 UTC с миллисекундами.
    public var exportedAt: String
    public var level: BackupLevel
    /// Миграции, применённые в базе-источнике («v1» … «v11»): для чтения человеком и будущих версий.
    public var schema: [String]
    /// Сколько строк в каждом разделе — только для показа.
    public var counts: [String: Int]
    /// Таблица → строки по порядку вставки (rowid).
    public var tables: [String: [BackupRow]]
    /// Переносимые идентификаторы источников всех треков (производное: паспорт и ожидающие строки).
    public var sources: [BackupSource]
    /// Ручные правки анализа: «Темп ×2/÷2», сдвиг сильной доли (сам анализ пересчитывается).
    public var analysisEdits: [AnalysisEdit]
    /// Файлы рядом с `library.json`.
    public var files: BackupFiles
    /// Настройки приложения (формат — пакет Settings, `SettingsBackup`).
    public var settings: BackupValue?
    /// `equalizer.json` как есть (формат — пакет Equalizer).
    public var equalizer: BackupValue?
    /// Прочие разделы владельцев вне базы: имя → значение (формат — у владельца). Сейчас: `mashupStyles`
    /// (стили миксапов, план 24: {id проекта: стили}), `sourceAliases` ({строка: ключ трека библиотеки}).
    /// Незнакомый раздел читатель пропускает — точка расширения для данных, которые живут файлами.
    public var sections: [String: BackupValue]

    public init(appVersion: String?, appBuild: String?, exportedAt: String, level: BackupLevel, schema: [String] = [],
                counts: [String: Int] = [:], tables: [String: [BackupRow]] = [:], sources: [BackupSource] = [],
                analysisEdits: [AnalysisEdit] = [], files: BackupFiles = BackupFiles(), settings: BackupValue? = nil,
                equalizer: BackupValue? = nil, sections: [String: BackupValue] = [:]) {
        format = Self.formatName
        version = Self.currentVersion
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.exportedAt = exportedAt
        self.level = level
        self.schema = schema
        self.counts = counts
        self.tables = tables
        self.sources = sources
        self.analysisEdits = analysisEdits
        self.files = files
        self.settings = settings
        self.equalizer = equalizer
        self.sections = sections
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        version = try c.decode(Int.self, forKey: .version)
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion)
        appBuild = try c.decodeIfPresent(String.self, forKey: .appBuild)
        exportedAt = try c.decode(String.self, forKey: .exportedAt)
        level = (try? c.decodeIfPresent(BackupLevel.self, forKey: .level)) ?? .data
        schema = try c.decodeIfPresent([String].self, forKey: .schema) ?? []
        counts = try c.decodeIfPresent([String: Int].self, forKey: .counts) ?? [:]
        tables = try c.decodeIfPresent([String: [BackupRow]].self, forKey: .tables) ?? [:]
        sources = try c.decodeIfPresent([BackupSource].self, forKey: .sources) ?? []
        analysisEdits = try c.decodeIfPresent([AnalysisEdit].self, forKey: .analysisEdits) ?? []
        files = try c.decodeIfPresent(BackupFiles.self, forKey: .files) ?? BackupFiles()
        settings = try c.decodeIfPresent(BackupValue.self, forKey: .settings)
        equalizer = try c.decodeIfPresent(BackupValue.self, forKey: .equalizer)
        sections = try c.decodeIfPresent([String: BackupValue].self, forKey: .sections) ?? [:]
    }

    /// Только заголовок: проверить формат и версию до разбора остального.
    private struct Header: Decodable {
        var format: String?
        var version: Int?
    }

    /// Разбор `library.json`: чужой файл — `.notABackup`, версия новее — `.newerVersion`, битый — `.corrupt`.
    public static func decode(_ data: Data) throws -> LibraryBackup {
        guard let header = try? JSONDecoder().decode(Header.self, from: data), header.format == formatName,
              let version = header.version else {
            throw BackupError.notABackup
        }
        guard version >= 1 else { throw BackupError.corrupt("version \(version)") }
        guard version <= currentVersion else { throw BackupError.newerVersion(version) }
        do {
            return try JSONDecoder().decode(LibraryBackup.self, from: data)
        } catch {
            throw BackupError.corrupt(String(describing: error))
        }
    }

    /// JSON для записи: с отступами и ключами по алфавиту — читается глазами и сравнивается диффом.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public func rows(_ table: String) -> [BackupRow] { tables[table] ?? [] }
}

/// Переносимый источник трека: по нему трек находится заново и перекачивается.
public struct BackupSource: Codable, Sendable, Equatable {
    public var trackId: String
    /// `youtube`, `archive`, `jamendo`, `bandcamp`, `import`, `mashup`.
    public var provider: String
    /// id у провайдера: видео YouTube, «идентификатор/файл» Internet Archive, id Jamendo…
    public var providerId: String
    /// Ссылка на страницу источника, если её можно построить.
    public var url: String?
    /// ISRC, если известен (сейчас приложение его не хранит — ключ отсутствует).
    public var isrc: String?
    /// Можно перекачать: есть сетевой источник.
    public var redownloadable: Bool

    public init(trackId: String, provider: String, providerId: String, url: String?, isrc: String? = nil,
                redownloadable: Bool) {
        self.trackId = trackId
        self.provider = provider
        self.providerId = providerId
        self.url = url
        self.isrc = isrc
        self.redownloadable = redownloadable
    }

    /// "<provider>:<providerId>" — тот же ключ, что `LibraryTrack.sourceKey`.
    public var key: String { "\(provider):\(providerId)" }
}

/// Правка анализа версии файла трека. `source` — ключ источника: по нему правка находит перекачанный трек.
public struct AnalysisEdit: Codable, Sendable, Equatable {
    public var trackId: String
    public var fileVersionId: String
    public var source: String?
    /// NULL | 'x2' | 'half'.
    public var tempoFix: String?
    public var downbeatShift: Int

    public init(trackId: String, fileVersionId: String, source: String?, tempoFix: String?, downbeatShift: Int) {
        self.trackId = trackId
        self.fileVersionId = fileVersionId
        self.source = source
        self.tempoFix = tempoFix
        self.downbeatShift = downbeatShift
    }
}

/// Файлы рядом с `library.json` (пути — относительно папки экспорта).
public struct BackupFiles: Codable, Sendable, Equatable {
    /// Звук версий файлов (уровень «полный»).
    public var music: [BackupMusicFile]
    /// Обложки: `covers/<sha256>.heic` и `covers/<sha256>_t.heic` (уровни «обложки» и «полный»).
    public var covers: [String]
    /// Свои обложки плейлистов: id плейлиста → `covers/playlist-<id>.jpg`.
    public var playlistCovers: [String: String]

    public init(music: [BackupMusicFile] = [], covers: [String] = [], playlistCovers: [String: String] = [:]) {
        self.music = music
        self.covers = covers
        self.playlistCovers = playlistCovers
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        music = try c.decodeIfPresent([BackupMusicFile].self, forKey: .music) ?? []
        covers = try c.decodeIfPresent([String].self, forKey: .covers) ?? []
        playlistCovers = try c.decodeIfPresent([String: String].self, forKey: .playlistCovers) ?? [:]
    }
}

public struct BackupMusicFile: Codable, Sendable, Equatable {
    public var fileVersionId: String
    /// `music/<file_version.id>.<ext>` в папке экспорта.
    public var path: String
    public var sizeBytes: Int64
    /// SHA-256 содержимого (hex): импорт сверяет копию.
    public var sha256: String

    public init(fileVersionId: String, path: String, sizeBytes: Int64, sha256: String) {
        self.fileVersionId = fileVersionId
        self.path = path
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
    }
}

public enum BackupError: Error, Equatable, Sendable {
    /// Не `library.json` Пластинки.
    case notABackup
    /// Копия из более новой версии приложения: формат N.
    case newerVersion(Int)
    /// Файл повреждён (разбор или строка таблицы).
    case corrupt(String)
    /// В выбранной папке или архиве нет `library.json`.
    case missingLibraryJSON
    /// Файл копии не совпал с манифестом (размер или SHA-256).
    case fileMismatch(String)
    /// Экспорт или импорт отменён.
    case cancelled
    /// Архив: неподдерживаемое сжатие, шифрование, битый каталог, путь наружу.
    case zip(String)

    /// Причина по-русски.
    public var messageRU: String {
        switch self {
        case .notABackup: "Это не резервная копия Н.Музыки"
        case .newerVersion(let version):
            "Копия сделана более новой версией приложения (формат \(version)) — обновите приложение"
        case .corrupt(let detail): "Копия повреждена: \(detail)"
        case .missingLibraryJSON: "В папке нет library.json"
        case .fileMismatch(let name): "Файл копии повреждён: \(name)"
        case .cancelled: "Отменено"
        case .zip(let detail): "Архив не распаковался: \(detail)"
        }
    }
}
