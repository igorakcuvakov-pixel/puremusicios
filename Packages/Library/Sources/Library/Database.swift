import GRDB

/// Схема базы (§4.4 спеки), миграция v1 целиком, чтобы следующим планам миграции не понадобились.
/// Отступления от спеки: track_fts.track_id UNINDEXED (связь строки FTS с треком) и индекс passport_source;
/// v2 — album.browse_id.
/// v3 (план 16) — track.artists, track_pending (ожидающие треки), индексы лайков и строк плейлистов.
/// v4 (план 13) — track_lyrics (текст песни у трека), lyrics_fts (поиск по строчке).
/// v5 (план 17, миксапы) — track_analysis (анализ версии файла), проекты миксапов (mashup_project, mashup_lane,
/// mashup_clip) и источники трека-миксапа (mashup_source). Только новые таблицы.
/// v6 (план 03) — plays (журнал прослушиваний: трек или поток). Поиск по библиотеке — track_fts из v1, он пишется
/// с каждым треком с самого начала.
/// v7 (план 09) — yandex_track / yandex_entry / yandex_playlist / yandex_mark (переезд из Яндекс Музыки),
/// download_job.retry_at и один источник на задачу (постоянная очередь загрузок).
/// v11 (план 20) — followed_artist (отслеживаемые исполнители) и artist_release (увиденные у них релизы). Только новые
/// таблицы.
/// v12 (план 21, «Итоги») — у plays: контекст, выход, файл или поток, смещение пояса, позиция конца, перемотки, переход
/// по битам (старые строки — NULL); stat_event (сохранения, поиски — без текста).
/// v13 (план 22) — daily_mix («Плейлист дня»: строки дня и вчерашнего). Только новая таблица.
/// v14 (распознавание песни) — recognized_song («Распознанное»). Только новая таблица.
/// v15 (план 26, «Подкасты») — у track: вид (music/podcast), ручной выбор, позиция продолжения, когда записана,
/// прослушано; шаг данных — длинные видео YouTube уже в библиотеке становятся подкастами.
/// v16 (правка трека руками) — track_edit: что пользователь написал в «Информации» и что последним сказал источник.
/// Только новая таблица (номера v16/v17 освободили yaudio и scloud — им таблицы не понадобились).
enum Schema {
    static func migrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: v1)
        }
        // План 02, раунд 5: альбом YouTube Music (MPREb_…), чтобы «Моё» → альбом открывал ровно его, без поиска.
        migrator.registerMigration("v2") { db in
            try db.execute(sql: "ALTER TABLE album ADD COLUMN browse_id TEXT")
        }
        // План 16: исполнители трека по отдельности, ожидающие треки (лайк или плейлист раньше скачивания).
        migrator.registerMigration("v3") { db in
            try db.execute(sql: v3)
        }
        // План 13: текст песни из LRCLIB у трека (офлайн, удаляется с треком) и поиск по строчке.
        migrator.registerMigration("v4") { db in
            try db.execute(sql: v4)
        }
        // План 17: анализ (темп, доли, тональность) у версии файла и проекты миксапов.
        migrator.registerMigration("v5") { db in
            try db.execute(sql: v5)
        }
        // План 03: журнал прослушиваний (G9).
        migrator.registerMigration("v6") { db in
            try db.execute(sql: v6)
        }
        // План 09: переезд из Яндекса и постоянная очередь загрузок.
        migrator.registerMigration("v7") { db in
            try db.execute(sql: v7)
        }
        // План 20: «Следить за артистами» — подписки и увиденные релизы.
        migrator.registerMigration("v11") { db in
            try db.execute(sql: v11)
        }
        // План 21: «Итоги» — подробности прослушиваний и события.
        migrator.registerMigration("v12") { db in
            try db.execute(sql: v12)
        }
        // План 22: «Плейлист дня».
        migrator.registerMigration("v13") { db in
            try db.execute(sql: v13)
        }
        // Распознавание песни с микрофона: история узнанного.
        migrator.registerMigration("v14") { db in
            try db.execute(sql: v14)
        }
        // План 26: «Подкасты» — вид записи и продолжение; разово — правило по всей библиотеке.
        migrator.registerMigration("v15") { db in
            try db.execute(sql: v15)
        }
        // Правка трека руками («Информация» → «Изменить»): переживает распознавание, перекачку, импорт копии.
        migrator.registerMigration("v16") { db in
            try db.execute(sql: v16)
        }
        // Индексы для быстрого чтения библиотеки, альбомов и поиска артистов.
        migrator.registerMigration("v17") { db in
            try db.execute(sql: v17)
        }
        return migrator
    }

    static let v1 = """
        CREATE TABLE artist (id TEXT PRIMARY KEY, name TEXT NOT NULL, sort_name TEXT NOT NULL);

        CREATE TABLE cover (id TEXT PRIMARY KEY, sha256 TEXT UNIQUE NOT NULL, source TEXT NOT NULL,
          width INT NOT NULL, height INT NOT NULL, tint_hex TEXT NOT NULL);

        CREATE TABLE album (id TEXT PRIMARY KEY, title TEXT NOT NULL, artist_id TEXT REFERENCES artist,
          year INT, cover_id TEXT REFERENCES cover);

        CREATE TABLE track (id TEXT PRIMARY KEY, title TEXT NOT NULL, artist_id TEXT REFERENCES artist,
          album_id TEXT REFERENCES album, track_no INT, year INT, duration_ms INT NOT NULL,
          cover_id TEXT REFERENCES cover,
          liked_at TEXT,
          status TEXT NOT NULL,
          loudness_lufs REAL, peak_db REAL, gain_db REAL NOT NULL DEFAULT 0,
          created_at TEXT NOT NULL);

        CREATE TABLE passport (track_id TEXT PRIMARY KEY REFERENCES track,
          provider TEXT NOT NULL,
          provider_id TEXT NOT NULL,
          source_codec TEXT NOT NULL, source_container TEXT NOT NULL,
          source_kbps INT NOT NULL, source_lossless INT NOT NULL, source_sample_rate INT NOT NULL,
          fetched_at TEXT NOT NULL);
        CREATE INDEX passport_source ON passport(provider, provider_id);

        CREATE TABLE file_version (id TEXT PRIMARY KEY, track_id TEXT NOT NULL REFERENCES track,
          rel_path TEXT NOT NULL, codec TEXT NOT NULL, kbps INT NOT NULL,
          mode TEXT NOT NULL,
          step TEXT NOT NULL, size_bytes INT NOT NULL,
          zimtohrli_ratio REAL,
          is_current INT NOT NULL, created_at TEXT NOT NULL);
        CREATE UNIQUE INDEX one_current ON file_version(track_id) WHERE is_current = 1;

        CREATE TABLE playlist (id TEXT PRIMARY KEY, name TEXT NOT NULL, created_at TEXT NOT NULL);
        CREATE TABLE playlist_item (playlist_id TEXT REFERENCES playlist, track_id TEXT REFERENCES track,
          position REAL NOT NULL, PRIMARY KEY (playlist_id, track_id));

        CREATE TABLE journal_play (id INTEGER PRIMARY KEY, track_id TEXT NOT NULL,
          started_at TEXT NOT NULL, ended_at TEXT NOT NULL, listened_ms INT NOT NULL, duration_ms INT NOT NULL,
          end_reason TEXT NOT NULL,
          context TEXT NOT NULL,
          route TEXT NOT NULL,
          local_hour INT NOT NULL, weekday INT NOT NULL);

        CREATE TABLE journal_mark (id INTEGER PRIMARY KEY, track_id TEXT NOT NULL, at TEXT NOT NULL,
          kind TEXT NOT NULL);

        CREATE TABLE download_job (id TEXT PRIMARY KEY, track_id TEXT, provider TEXT NOT NULL, provider_id TEXT NOT NULL,
          intent TEXT NOT NULL,
          state TEXT NOT NULL,
          fail_reason TEXT, attempts INT NOT NULL DEFAULT 0, bytes_done INT, bytes_total INT, updated_at TEXT NOT NULL);

        CREATE VIRTUAL TABLE track_fts USING fts5(track_id UNINDEXED, title, artist, album,
          tokenize = 'unicode61 remove_diacritics 2');
        """

    static let v3 = """
        ALTER TABLE track ADD COLUMN artists TEXT;
        CREATE TABLE track_pending (track_id TEXT PRIMARY KEY REFERENCES track,
          provider TEXT NOT NULL, provider_id TEXT NOT NULL,
          artist_name TEXT, album_title TEXT, album_browse_id TEXT, thumbnail_url TEXT,
          fail_reason TEXT, requested_at TEXT NOT NULL);
        CREATE UNIQUE INDEX track_pending_source ON track_pending(provider, provider_id);
        CREATE INDEX track_liked ON track(liked_at) WHERE liked_at IS NOT NULL;
        CREATE INDEX playlist_item_track ON playlist_item(track_id);
        """

    /// Ответ LRCLIB у трека: строка есть — спрашивали (все поля пусты — «нет текста»); нет — ещё не спрашивали.
    /// lyrics_fts — строки со словами (`LyricsRecord.searchText` → `LibraryStore.searchText`).
    static let v4 = """
        CREATE TABLE track_lyrics (track_id TEXT PRIMARY KEY REFERENCES track,
          lrclib_id INT, synced TEXT, plain TEXT, instrumental INT NOT NULL DEFAULT 0, fetched_at TEXT NOT NULL);
        CREATE VIRTUAL TABLE lyrics_fts USING fts5(track_id UNINDEXED, text,
          tokenize = 'unicode61 remove_diacritics 2');
        """

    /// Анализ привязан к версии файла: перепаковка даёт новую строку (§4.1 спеки миксапов). Проект миксапа — дорожки
    /// и клипы; клип ссылается на трек и версию без REFERENCES: источник можно удалить, клип покажет «Трек удалён».
    static let v5 = """
        CREATE TABLE track_analysis (file_version_id TEXT PRIMARY KEY REFERENCES file_version,
          track_id TEXT NOT NULL REFERENCES track,
          analyzer TEXT NOT NULL, analyzer_version INT NOT NULL,
          tempo_bpm REAL, tempo_conf REAL,
          first_downbeat_s REAL, meter INT, downbeat_conf REAL,
          key_pc INT, key_mode TEXT, key_conf REAL,
          user_tempo_fix TEXT, user_downbeat_shift INT NOT NULL DEFAULT 0,
          features BLOB NOT NULL, created_at TEXT NOT NULL);
        CREATE INDEX track_analysis_track ON track_analysis(track_id);

        CREATE TABLE mashup_project (id TEXT PRIMARY KEY, title TEXT NOT NULL, bpm REAL NOT NULL,
          meter INT NOT NULL DEFAULT 4, master_gain_db REAL NOT NULL DEFAULT 0,
          render_count INT NOT NULL DEFAULT 0, last_render_track_id TEXT,
          created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
        CREATE TABLE mashup_lane (id TEXT PRIMARY KEY,
          project_id TEXT NOT NULL REFERENCES mashup_project ON DELETE CASCADE,
          position INT NOT NULL, kind TEXT NOT NULL, name TEXT NOT NULL,
          gain_db REAL NOT NULL DEFAULT 0, mute INT NOT NULL DEFAULT 0, solo INT NOT NULL DEFAULT 0);
        CREATE INDEX mashup_lane_project ON mashup_lane(project_id, position);
        CREATE TABLE mashup_clip (id TEXT PRIMARY KEY,
          lane_id TEXT NOT NULL REFERENCES mashup_lane ON DELETE CASCADE, position INT NOT NULL,
          source_track_id TEXT NOT NULL, source_file_version_id TEXT NOT NULL,
          source_title TEXT NOT NULL, source_artist TEXT,
          in_s REAL NOT NULL, out_s REAL NOT NULL, at_beat REAL NOT NULL,
          gain_db REAL NOT NULL DEFAULT 0, fade_in_beats REAL NOT NULL DEFAULT 0, fade_out_beats REAL NOT NULL DEFAULT 0,
          stems TEXT, source_bpm REAL, rate REAL NOT NULL DEFAULT 1, rate_auto INT NOT NULL DEFAULT 1,
          pitch_semitones INT NOT NULL DEFAULT 0,
          transition_kind TEXT NOT NULL DEFAULT 'cut', transition_beats REAL NOT NULL DEFAULT 0);
        CREATE INDEX mashup_clip_lane ON mashup_clip(lane_id, position);
        CREATE INDEX mashup_clip_source ON mashup_clip(source_track_id);

        CREATE TABLE mashup_source (track_id TEXT NOT NULL REFERENCES track,
          source_track_id TEXT NOT NULL, source_title TEXT NOT NULL, source_artist TEXT,
          role TEXT NOT NULL, from_s REAL NOT NULL, to_s REAL NOT NULL,
          PRIMARY KEY (track_id, source_track_id, role, from_s));
        """

    /// Журнал прослушиваний (план 03). Заменяет `journal_play` из v1: та не знала потоков и не писалась ни разу.
    /// Строка — одно прослушивание: трек библиотеки (track_id) или поток (stream_id = Candidate.id); снимок названия,
    /// исполнителя, альбома и обложки — чтобы показать поток в «Недавнем» и не потерять историю удалённого трека
    /// (`LibraryStore.detachPlays`). started_at — ISO-8601 UTC с миллисекундами.
    static let v6 = """
        CREATE TABLE plays (id TEXT PRIMARY KEY,
          track_id TEXT REFERENCES track,
          stream_id TEXT,
          title TEXT NOT NULL, artist TEXT, album TEXT, artwork_url TEXT, duration_seconds REAL,
          started_at TEXT NOT NULL,
          played_seconds REAL NOT NULL DEFAULT 0,
          end_reason TEXT NOT NULL CHECK (end_reason IN ('finished', 'skipped', 'interrupted', 'stopped')),
          source TEXT NOT NULL CHECK (source IN ('library', 'stream', 'radio')),
          CHECK (track_id IS NOT NULL OR stream_id IS NOT NULL));
        CREATE INDEX plays_started ON plays(started_at);
        CREATE INDEX plays_track ON plays(track_id) WHERE track_id IS NOT NULL;
        CREATE INDEX plays_stream ON plays(stream_id) WHERE stream_id IS NOT NULL;
        """

    /// list в yandex_entry — 'liked' или 'playlist:<owner>:<kind>'. У yandex_playlist.playlist_id нет внешнего ключа:
    /// пользователь вправе удалить импортированный плейлист, повторный импорт его не воскрешает.
    static let v7 = """
        CREATE TABLE yandex_track (yandex_id TEXT PRIMARY KEY, album_id TEXT, title TEXT NOT NULL, version TEXT,
          artists TEXT NOT NULL, album_title TEXT, year INT, duration_ms INT NOT NULL DEFAULT 0, cover_url TEXT,
          state TEXT NOT NULL DEFAULT 'new', provider TEXT, provider_id TEXT, candidates TEXT, updated_at TEXT NOT NULL);
        CREATE INDEX yandex_track_state ON yandex_track(state);
        CREATE TABLE yandex_entry (list TEXT NOT NULL, yandex_id TEXT NOT NULL REFERENCES yandex_track,
          position INT NOT NULL, added_at TEXT, placed INT NOT NULL DEFAULT 0, PRIMARY KEY (list, yandex_id));
        CREATE TABLE yandex_playlist (key TEXT PRIMARY KEY, title TEXT NOT NULL, owned INT NOT NULL, playlist_id TEXT);
        CREATE TABLE yandex_mark (kind TEXT NOT NULL, yandex_id TEXT NOT NULL, title TEXT NOT NULL, artist TEXT,
          cover_url TEXT, at TEXT, PRIMARY KEY (kind, yandex_id));
        ALTER TABLE download_job ADD COLUMN retry_at TEXT;
        CREATE UNIQUE INDEX download_job_source ON download_job(provider, provider_id);
        """

    /// Время — секунды Unix (REAL). browse_id отслеживаемого — канал YouTube Music, NULL — пока известно только имя
    /// (из Яндекса); name_key — нормализованное имя (`LibraryStore.followKey`). checked_at NULL — не проверялся.
    /// artist_release: is_new — на полку «Новые релизы», opened — метка «новое» снята, notified — уведомление было.
    static let v11 = """
        CREATE TABLE followed_artist (id INTEGER PRIMARY KEY, browse_id TEXT UNIQUE, name TEXT NOT NULL,
          name_key TEXT NOT NULL, followed_at REAL NOT NULL, checked_at REAL, check_error TEXT);
        CREATE INDEX followed_artist_name_key ON followed_artist(name_key);
        CREATE TABLE artist_release (artist_id INTEGER NOT NULL REFERENCES followed_artist ON DELETE CASCADE,
          browse_id TEXT NOT NULL, title TEXT NOT NULL, artist TEXT, kind TEXT NOT NULL, year INT, thumbnail_url TEXT,
          release_date TEXT, first_seen_at REAL NOT NULL, is_new INT NOT NULL DEFAULT 0, opened INT NOT NULL DEFAULT 0,
          notified INT NOT NULL DEFAULT 0, PRIMARY KEY (artist_id, browse_id));
        CREATE INDEX artist_release_shelf ON artist_release(is_new, first_seen_at);
        CREATE INDEX artist_release_browse ON artist_release(browse_id);
        """

    /// Подробности прослушивания (план 21). NULL — не записывалось (строка до v12), а не ноль.
    /// context — `PlayContext`, route — `ListeningRoute`; played_file — 1 играл файл библиотеки, 0 поток (строка удалённого
    /// трека становится строкой потока — это поле помнит, как было); utc_offset — смещение пояса в начале, с;
    /// end_position — позиция в конце (у пропуска — где пропустил), с; beat_transition — 1, если ушёл в следующий
    /// переходом по битам (план 12).
    /// stat_event: at — секунды Unix; kind — `StatEventKind`; origin — `PlayContext`; subject — ключ источника сохранения.
    /// Текста поиска нет.
    static let v12 = """
        ALTER TABLE plays ADD COLUMN context TEXT;
        ALTER TABLE plays ADD COLUMN route TEXT;
        ALTER TABLE plays ADD COLUMN played_file INT;
        ALTER TABLE plays ADD COLUMN utc_offset INT;
        ALTER TABLE plays ADD COLUMN end_position REAL;
        ALTER TABLE plays ADD COLUMN seek_count INT;
        ALTER TABLE plays ADD COLUMN beat_transition INT;
        CREATE TABLE stat_event (id INTEGER PRIMARY KEY, at REAL NOT NULL, kind TEXT NOT NULL, origin TEXT, subject TEXT);
        CREATE INDEX stat_event_kind ON stat_event(kind, at);
        """

    /// Строка дня — трек библиотеки (track_id, без внешнего ключа: удалённый трек играет потоком того же источника) или
    /// новое (только снимок). day — локальная дата `yyyy-MM-dd`; created_at — секунды Unix; хранятся два дня.
    static let v13 = """
        CREATE TABLE daily_mix (day TEXT NOT NULL, position INT NOT NULL,
          kind TEXT NOT NULL CHECK (kind IN ('familiar', 'gem', 'library', 'fresh')),
          track_id TEXT, source_key TEXT NOT NULL,
          title TEXT NOT NULL, artist TEXT, album TEXT, artwork_url TEXT, duration_seconds REAL, album_browse_id TEXT,
          artists TEXT, created_at REAL NOT NULL,
          PRIMARY KEY (day, position));
        """

    /// Время — секунды Unix (REAL). item_id — строка YouTube Music («youtube:<videoId>»), найденная по названию и
    /// исполнителю; NULL — не нашли. cover_url — обложка сервиса распознавания (или открытого каталога).
    static let v14 = """
        CREATE TABLE recognized_song (id INTEGER PRIMARY KEY, recognized_at REAL NOT NULL, title TEXT NOT NULL,
          artist TEXT NOT NULL, album TEXT, cover_url TEXT, isrc TEXT, apple_music_url TEXT, shazam_key TEXT,
          item_id TEXT);
        CREATE INDEX recognized_song_at ON recognized_song(recognized_at);
        """

    /// kind — `TrackKind` ('music' | 'podcast'); kind_manual — 1, если выбрал пользователь («Перевести в подкасты» /
    /// «Вернуть в музыку»): авто-правило такую строку больше не трогает. resume_seconds — где продолжить (NULL — с начала),
    /// resume_at — когда записано (секунды Unix): по нему «Продолжить»; played — 1 «прослушано».
    /// Шаг данных — правило `PodcastRule` с порогом по умолчанию (600 с, строго больше): видео YouTube — паспорт
    /// youtube и альбом без browse_id каталога (песня YouTube Music приходит с альбомом MPREb_…).
    static let v15 = """
        ALTER TABLE track ADD COLUMN kind TEXT NOT NULL DEFAULT 'music';
        ALTER TABLE track ADD COLUMN kind_manual INT NOT NULL DEFAULT 0;
        ALTER TABLE track ADD COLUMN resume_seconds REAL;
        ALTER TABLE track ADD COLUMN resume_at REAL;
        ALTER TABLE track ADD COLUMN played INT NOT NULL DEFAULT 0;
        UPDATE track SET kind = 'podcast'
        WHERE duration_ms > 600000
          AND EXISTS (SELECT 1 FROM passport p WHERE p.track_id = track.id AND p.provider = 'youtube')
          AND NOT EXISTS (SELECT 1 FROM album al WHERE al.id = track.album_id AND al.browse_id IS NOT NULL);
        """

    /// Правка трека руками (`LibraryStore.editTrack`). title…year — что написал пользователь: живые столбцы трека
    /// держат их, пока строка есть. source_* — что последним сказал источник (загрузка, распознавание, перекачка, копия):
    /// автоматические записи идут в этот слой (`LibraryStore.underEdit`), «Вернуть исходные данные» ставит его обратно.
    /// artists / source_artists — JSON `[ArtistCredit]` (как track.artists). album_id — альбом библиотеки, выбранный в
    /// подсказке (без внешнего ключа: подсказка, а не ссылка). edited_at — секунды Unix.
    static let v16 = """
        CREATE TABLE track_edit (track_id TEXT PRIMARY KEY REFERENCES track,
          title TEXT NOT NULL, artist TEXT, artists TEXT, album TEXT, album_id TEXT, year INT,
          source_title TEXT NOT NULL, source_artist TEXT, source_artists TEXT, source_album TEXT,
          source_album_browse_id TEXT, source_year INT,
          edited_at REAL NOT NULL);
        """

    static let v17 = """
        CREATE INDEX IF NOT EXISTS track_album ON track(album_id);
        CREATE INDEX IF NOT EXISTS track_artist ON track(artist_id);
        CREATE INDEX IF NOT EXISTS track_created ON track(created_at DESC);
        CREATE INDEX IF NOT EXISTS artist_sort_name ON artist(sort_name);
        CREATE INDEX IF NOT EXISTS album_title_artist ON album(title, artist_id);
        """
}
