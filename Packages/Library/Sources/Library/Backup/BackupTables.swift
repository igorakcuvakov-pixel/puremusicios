import Foundation
import GRDB

/// Какие таблицы и как идут в копию. Точка расширения формата:
/// - доменные — у импорта свои правила (совпадения, переназначение id), порядок — по внешним ключам;
/// - пропускаемые — кэш и производное, в копию не идут;
/// - всё остальное (таблицы будущих миграций) — общим путём: экспорт `SELECT *`, импорт по первичному ключу
///   пересечением столбцов, битая строка пропускается и считается.
/// Новые столбцы известных таблиц (v12 у plays) идут сами: вставка — пересечение столбцов строки и базы.
/// Новую таблицу можно сделать доменной, дописав её сюда и правило в `BackupImporter`.
public enum BackupTables {
    /// В порядке вставки при импорте (сначала то, на что ссылаются).
    public static let domain: [String] = [
        "artist", "cover", "album", "track", "passport", "file_version", "track_pending",
        // v16: правка трека руками — к своему треку (id трека копии переназначается), свой ручной остаётся.
        "track_edit",
        "playlist", "playlist_item", "journal_mark", "plays",
        "mashup_project", "mashup_lane", "mashup_clip", "mashup_source",
        "yandex_track", "yandex_entry", "yandex_playlist", "yandex_mark",
        "followed_artist", "artist_release",
        // v12 (план 21), v13 (план 22), v14 (распознавание): события «Итогов», «Плейлист дня», «Распознанное».
        "stat_event", "daily_mix", "recognized_song",
    ]

    /// Кэш и производное: поиск (FTS), тексты LRCLIB (перезапросятся), анализ (пересчитается, правки — отдельно),
    /// очередь загрузок (собирается заново), `journal_play` (v1, не пишется), служебная таблица миграций.
    public static let skipped: Set<String> = [
        "track_fts", "lyrics_fts", "track_lyrics", "track_analysis", "download_job", "journal_play", "grdb_migrations",
    ]

    /// Таблицы базы, которые идут в копию: доменные (что есть в базе) и затем остальные по алфавиту.
    static func exportable(_ db: Database) throws -> [String] {
        let all = try userTables(db)
        let present = Set(all)
        let generic = all.filter { !skipped.contains($0) && !domain.contains($0) }.sorted()
        return domain.filter { present.contains($0) } + generic
    }

    /// Обычные таблицы схемы: без `sqlite_*`, без виртуальных (FTS) и их теневых таблиц.
    static func userTables(_ db: Database) throws -> [String] {
        let rows = try Row.fetchAll(db, sql: "SELECT name, sql FROM sqlite_master WHERE type = 'table'")
        var virtual: [String] = []
        var names: [String] = []
        for row in rows {
            let name: String = row["name"]
            let sql: String? = row["sql"]
            if name.hasPrefix("sqlite_") { continue }
            if sql?.uppercased().hasPrefix("CREATE VIRTUAL TABLE") == true {
                virtual.append(name)
                continue
            }
            names.append(name)
        }
        return names.filter { name in !virtual.contains { name.hasPrefix($0 + "_") } }
    }

    static func isGeneric(_ table: String) -> Bool {
        !domain.contains(table) && !skipped.contains(table)
    }
}
