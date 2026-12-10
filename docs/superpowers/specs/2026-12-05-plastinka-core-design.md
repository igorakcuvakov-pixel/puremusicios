# Пластинка — ядро приложения (подпроект 1) — Design Spec

**Goal:** личное iOS-приложение (ставится со своей подписью, не через App Store), которое находит музыку на YouTube, Bandcamp, Internet Archive и Jamendo прямо с телефона. Оно хранит её с максимальным качеством на байт (Opus в CAF, правило «не пережимать хуже», битрейт под каждый трек, слайдер качества с перепаковкой), само чистит названия и подбирает обложки, даёт библиотеку («Мне нравится», плейлисты, артисты, альбомы), плеер и с первого дня ведёт журнал прослушиваний для будущих рекомендаций.
**Status:** draft
**From:** брейншторм 2026-12-05 (сессия Claude Code), два исследовательских отчёта (on-device sourcing; SOTA-хранение), выбранные макеты в [`mockups/`](mockups/).
**Рабочее название:** «Пластинка», папка `~/Desktop/plastinka`. Переименование ни на что не влияет.

---

## 1. Problem & context

Код с нуля, существующей кодовой базы нет. Все seams в спеке **NEW** и названы будущими путями файлов (§3.2). EXISTS здесь означает только сторонние библиотеки и фреймворки iOS.

**Зачем.** Проприетарные музыкальные приложения не дают своих источников, своего качества хранения и своей логики рекомендаций. Нужно приложение «только для себя и на своих условиях»: скачать звук с видео YouTube как песню, легко заменить обложку с подсказками из поиска, чистый интерфейс, свой механизм рекомендаций, максимальное соотношение качество/место с выбором слайдером и перекачкой.

**Факты, на которых стоит дизайн** (проверено 2026-12-05):
- **iOS не даёт приложению запускать процессы.** yt-dlp для YouTube с 2025.11 требует внешний JS-рантайм (Deno или Node) как подпроцесс, поэтому на телефоне его не запустить. На телефоне YouTube работает через **YouTubeKit** (alexeichhorn, 0.4.11 от 2026-11-30, «fixed local signature solving»). Мобильный IP YouTube почти не банит, а у IP дата-центров капча «Sign in to confirm you're not a bot» встречается часто.
- **YouTube отдаёт звук двумя потоками:** itag **251** (Opus в WebM, около 130–160 kbps VBR, 48 kHz) и itag **140** (AAC-LC в MP4, около 129 kbps). itag 141 больше нет. SABR понемногу отрезает простые форматы, это риск R4.
- **Opus в iOS встроен целиком:** AudioToolbox `kAudioFormatOpus` кодирует и декодирует. **AVPlayer играет Opus только в CAF или MP4, WebM и Ogg не понимает.** Поэтому itag 251 надо перекладывать в CAF.
- **Где Opus становится «прозрачным».** Исследование Deezer по BS.1116 (2026-10, 21 слушатель): 128 kbps неотличим для всей панели. Самые придирчивые на трудных фрагментах замечают разницу на 128 и не замечают на 160.
- **Нейрокодеки не годятся.** Для музыки нет прозрачности ни на каком битрейте. EnCodec тратит около 0,59 Дж на секунду аудио против 0,012 у Opus. DAC и SNAC на CPU телефона медленнее реального времени.
- **Лучшая открытая метрика восприятия — Zimtohrli** (Google, 2025). Средняя корреляция с оценками слушателей 0,68, у ViSQOL-audio 0,48. Сборки под iOS нет, это риск R3.
- **Слушатель — AirPods/Bluetooth и машина.** По Bluetooth iOS всё равно перекодирует звук в AAC примерно 256 kbps, так что хранение без потерь на телефоне не нужно. CarPlay-интерфейс требует отдельного разрешения Apple, с бесплатным Apple ID его не получить. Экран «Сейчас играет» в CarPlay работает через `MPNowPlayingInfoCenter`.
- **Подпись — бесплатный Apple ID.** Подписи хватает на 7 дней, продление по Wi-Fi делает SideStore. Данные при продлении сохраняются. iCloud, push, App Groups и CarPlay-entitlement не используем.
- **Инструменты.** MacBook Pro M1 Pro, macOS 14.4, Xcode **не установлен**, свободно 33 ГБ. Нужно освободить место, обновиться до macOS 26 и поставить Xcode 26 (§9, P0).

---

## 2. Goals / Non-goals

**Goals** (каждый проверяем):
- **G1 Поиск.** Одна строка ищет параллельно в YouTube Music (песни), YouTube (видео), Bandcamp, Internet Archive и Jamendo, плюс по своей библиотеке. На каждый источник не больше 10 результатов и не больше 8 с ожидания. Тап по результату включает прослушивание потоком без скачивания.
- **G2 Скачать и упаковать.** ⤓ скачивает, ♥ скачивает и ставит лайк. Трек упаковывается по `PackDecision` (§4.3): remux, passthrough или encode в Opus/CAF. Громкость измеряется по EBU R128.
- **G3 Слайдер качества.** Четыре ступени (§4.2), по умолчанию «Прозрачно». При сдвиге показывается прогноз перепаковки (треки, освобождаемые байты, сколько скачать), после подтверждения перепаковка идёт в фоне. Перекачка из источника идёт по паспорту.
- **G4 Битрейт под трек** (фаза 1b, если спайк S3 прошёл). Когда трек кодируется, `BitrateProbe` выбирает минимальный битрейт из сетки ступени, при котором дистанция Zimtohrli не больше порога ступени.
- **G5 Распознавание.** Заголовок чистится, ищутся кандидаты в iTunes, MusicBrainz и Deezer (Discogs — только по токену пользователя). Если совпадение уверенное (§4.5), поля отмечены ✓. Обложки хранятся в HEIC 1200 px с миниатюрой 200 px и цветом подложки для стиля B.
- **G6 Замена обложки.** Шторка выбора открывается долгим нажатием на трек или альбом. В ней все найденные варианты, поиск в Google или Яндекс Картинках во встроенном WebView (тап по картинке → обрезка → готово), выбор из Фото или Файлов и переключатель «только трек / весь альбом».
- **G7 Библиотека во вкладке «Моё».** «Мне нравится» (лента лайков, новые сверху), плейлисты (ручные, с перетаскиванием), артисты, альбомы, загрузки (очередь и статусы). Поиск по своей библиотеке через FTS5.
- **G8 Плеер.** Фоновое воспроизведение, экран блокировки и Пункт управления, CarPlay «Сейчас играет», очередь, альбомы без пауз, выравнивание громкости (только ослабление, цель −14 LUFS).
- **G9 Журнал.** С первого дня пишутся `journal_play` (одна строка на прослушивание) и `journal_mark` (лайк, снятие лайка, «не предлагать»).
- **G10 Главная v1.** «Недавнее» (последние 20 разных треков из журнала) и кнопка «Перемешать всё».
- **G11 Импорт.** Файлы открываются через `CFBundleDocumentTypes` (mp3, m4a, flac, opus, wav, caf) из «Файлов» и через «Поделиться → Открыть в Пластинке», например из Telegram. Расширение не нужно.
- **G12 Резерв на случай удаления приложения.** `Documents/Music/` и `Documents/Backup/` видны в приложении «Файлы». Каждые 7 дней делается снимок базы, хранятся последние 4.

**Non-goals** (в этот подпроект не входят):
- Рекомендации: волна, миксы, «Новое для тебя», режим «бюджет места». Это подпроект 2.
- Домашний сервер, Soulseek, торренты, SoundCloud, запасной YouTube через yt-dlp. Это подпроект 3.
- Хранение без потерь (FLAC/ALAC) на телефоне. Слушаем через Bluetooth, см. §1.
- Нейросетевые аудиокодеки.
- Полноценный CarPlay-интерфейс, виджеты, iCloud-синхронизация, второе устройство, Mac-версия.
- Тексты песен, эквалайзер, кроссфейд.
- Свои теги и настроения (пользователь их не выбрал).
- Запись тегов внутрь аудиофайлов и экспорт с тегами: метаданные живут в базе.
- FLAC с Bandcamp для бесплатных и «плати сколько хочешь» релизов: там email-гейт. В v1 с Bandcamp берётся только поток mp3-128.
- App Store и TestFlight.

---

## 3. Architecture

### 3.1 Модули

Приложение — тонкий слой SwiftUI поверх локальных Swift-пакетов в `Packages/`. Каждый пакет собирается и тестируется на Mac через `swift test`, без симулятора. AudioToolbox Opus, AVFoundation и ImageIO есть и в macOS, поэтому `Packer` и `Recognizer` проверяются на настоящих файлах.

| Пакет | Ответственность | Главный интерфейс | Зависит от |
|---|---|---|---|
| `Core` | модели, лестница качества, константы | `QualityStep`, `QualityLadder`, `Passport`, `Track`, `FileVersion` | — |
| `Library` | SQLite (GRDB), миграции, FTS5, атомарная смена версии | `LibraryStore` | Core, GRDB |
| `Sourcing` | источники | протокол `MusicSource` | Core, YouTubeKit |
| `Downloader` | загрузки и цепочка сохранения (resolve → загрузка → pack → `commitVersion`) | `DownloadQueue` | Core, Sourcing, Packer, Library, Recognizer |
| `Packer` | разбор, решение, кодирование, CAF, громкость, подбор битрейта | `Packer`, `PackDecision`, `BitrateProbe`, `Loudness` | Core, AudioToolbox, AVFoundation, CZimtohrli (1b) |
| `Recognizer` | чистка названий, поиск метаданных, обложки | `TitleCleaner`, `MetadataLookup`, `Matcher`, `CoverStore` | Core, ImageIO |
| `Player` | воспроизведение, Now Playing, громкость | `PlayerEngine` | Core, Library, Journal |
| `Journal` | журнал, куда только дописывается | `Journal` | Core, Library |
| `Repacker` | план и фоновая перепаковка | `RepackPlanner`, `RepackRunner` | Core, Library, Downloader, Packer |
| `Presentation` | подписи экранов и модели экранов без SwiftUI, чтобы их проверял `swift test` | `Formatting`, `SearchModel` | Core, Sourcing, Downloader |

### 3.2 Seams (все NEW)

- `App/PlastinkaApp.swift`: корень, `TabView` из трёх вкладок, `BGTaskScheduler` (ids `plastinka.repack`, `plastinka.refine`).
- `App/Home/HomeView.swift`: «Недавнее» и «Перемешать всё».
- `App/Search/SearchView.swift`: поиск, секции по источникам, ⤓ и ♥.
- `App/Mine/MineView.swift`, `LikedView.swift`, `PlaylistsView.swift`, `ArtistsView.swift`, `AlbumsView.swift`, `DownloadsView.swift`.
- `App/NowPlaying/NowPlayingView.swift`: стиль B, размытая обложка, подложка цвета `cover.tint_hex`.
- `App/Sheets/SaveTrackSheet.swift`, `CoverPickerSheet.swift`, `ImageSearchWebView.swift`, `CropView.swift`.
- `App/Settings/QualitySettingsView.swift`: слайдер и прогноз перепаковки.
- `Packages/Core/Sources/Core/QualityLadder.swift`: ступени, сетки, `reencodeRatio = 0.8`, `loudnessTargetLUFS = -14`.
- `Packages/Library/Sources/Library/Database.swift` (миграции `v1`), `LibraryStore.swift` (`commitVersion(_:)`), `StartupSweep.swift`.
- `Packages/Sourcing/Sources/Sourcing/MusicSource.swift`:
  ```swift
  protocol MusicSource: Sendable {
    var provider: Provider { get }
    func search(_ query: String) async throws -> [Candidate]   // ≤10
    func previewURL(_ c: Candidate) async throws -> URL         // играбельно в AVPlayer
    func resolve(providerID: String) async throws -> ResolvedStream  // URL + SourceInfo (codec, kbps, container)
  }
  ```
  `resolve` принимает id у источника, а не `Passport`: при первой загрузке паспорта ещё нет, он собирается из `ResolvedStream.source`. Перекачка по паспорту вызывает `resolve(providerID: passport.providerID)`.
  Реализации: `YouTube/YouTubeSource.swift` (YouTubeKit), `YouTube/InnerTubeSearch.swift` (минимальный клиент `/youtubei/v1/search` для клиентов WEB и WEB_REMIX), `Bandcamp/BandcampSource.swift`, `Archive/ArchiveSource.swift`, `Jamendo/JamendoSource.swift`, `Import/FileImportSource.swift`.
  > **Заметка (2026-12-06, план 02 раунд 4): resolve = InnerTube VISIONOS → фолбэк YouTubeKit `.local`.** Поток для
  > прослушки и для сохранения добывает наш `YouTube/InnerTubePlayer.swift`: `POST music.youtube.com/youtubei/v1/player`
  > клиентом VISIONOS 1.02 с `X-Goog-Visitor-Id` из ответов поиска (только в памяти). Ссылки прямые, без `n` и подписи,
  > без рекламной задержки; выбранная проверяется запросом хвоста файла (206). Любой сбой (не OK, нет 140/251, `n` или
  > `signatureCipher`, проверка хвоста не 206, бот-проверка после одного повтора) — фолбэк на YouTubeKit, только `.local`
  > (удалённого режима нет). Ссылки — в кэш по videoId в памяти до `expire − (dur + 5 мин)`, смена сети сбрасывает его.
  > Замеры: VISIONOS 0,2–0,5 с против 6–7 с YouTubeKit (`.superpowers/sdd/p02-resolve-speed-findings.md`). Новых
  > зависимостей и чужих хостов нет. Длительность потока — `dur` ссылки: AVPlayer у itag 140 считает ~2× неё.
- `Packages/Downloader/Sources/Downloader/DownloadQueue.swift`: `URLSessionConfiguration.background(withIdentifier: "plastinka.download")`.
- `Packages/Packer/Sources/Packer/`:
  - `PackDecision.swift`: `decide(source:step:) -> PackPlan` (на вход — `passport.source`).
  - `WebMOpusDemuxer.swift`: EBML → Opus-пакеты и `OpusHead`.
  - `OggOpusDemuxer.swift`: Ogg-страницы → Opus-пакеты и `OpusHead` (импорт `.opus`).
  - `CAFWriter.swift`: `AudioFileCreateWithURL(kAudioFileCAFType)` и `AudioFileWritePackets`.
  - `OpusEncoder.swift`: AudioToolbox, запасной вариант — libopus.
  - `Resampler.swift`: `AVAudioConverter` 44,1 → 48 kHz.
  - `Loudness.swift`: `LoudnessMeter` — BS.1770-4 на Swift (K-фильтр 48 kHz, блоки 400 мс, гейты −70 LUFS и −10 LU), плюс пик сэмплов.
  - `BitrateProbe.swift`: Zimtohrli.
  - `Packer.swift`: `pack(raw:source:step:outputBase:) throws -> PackedFile`. Метод синхронный, вызывается из фоновой задачи и пишет `<outputBase>.tmp.<ext>`.
- `Packages/Recognizer/Sources/Recognizer/TitleCleaner.swift`, `MetadataLookup.swift` (клиенты iTunes, MusicBrainz, Deezer, Discogs), `Matcher.swift`, `CoverStore.swift`.
- `Packages/Player/Sources/Player/PlayerEngine.swift` (`AVQueuePlayer`, `AVAudioMix`), `NowPlaying.swift` (`MPNowPlayingInfoCenter`, `MPRemoteCommandCenter`).
- `Packages/Journal/Sources/Journal/Journal.swift`: `record(_ play: PlayRecord)`, `mark(_:)`.
- `Packages/Repacker/Sources/Repacker/RepackPlanner.swift` (`plan(to:) -> RepackPlan`), `RepackRunner.swift`.
- Вендорный C++-таргет: `Packages/Packer/Sources/CZimtohrli` (фаза 1b, после S3). Громкость на чистом Swift, без C-зависимостей.

### 3.3 Экраны (утверждены на макетах)

- **Стиль B «Обложка правит»** ([mockups/visual-style.html](mockups/visual-style.html), карточка B). Тёмная тема, подложка экрана — градиент от `cover.tint_hex` к `#0e0e0f`. На «Сейчас играет» размытая обложка на весь фон.
- **Навигация A, три вкладки «Главная · Поиск · Моё»** ([mockups/navigation.html](mockups/navigation.html), карточка A). В v1 на Главной нет волны, миксов и «Нового для тебя», это подпроект 2. Остаются «Недавнее» и «Перемешать всё».
- **Сценарий обложки** ([mockups/covers.html](mockups/covers.html)): 1) шторка «Скачано с YouTube» с распознанными полями и лентой обложек; 2) шторка «Обложка» с сеткой источников, Google, Яндексом, Фото и переключателем «трек / альбом»; 3) встроенные Картинки с нижней плашкой «нажми на картинку».
- **Архитектура** ([mockups/architecture.html](mockups/architecture.html)).

### 3.4 Block-scheme — обзор

```mermaid
flowchart LR
    Q[/"ПОИСК «кино звезда по имени солнце»"/]:::io
    Q --> SR["MusicSource.search × 5 · Sourcing<br/>YT Music · YT · Bandcamp · Archive · Jamendo<br/>≤10 на источник · таймаут 8 с"]:::new
    Q --> FTS["LibraryStore.search · FTS5<br/>секция «В библиотеке»"]:::new
    SR -->|"тап → previewURL: itag 140 AAC"| PV["PlayerEngine.preview<br/>поток, без записи на диск"]:::new
    SR -->|"⤓ / ♥ → Passport{youtube, id, 225 с}"| DL["DownloadQueue · URLSession background<br/>resolve → itag 251 Opus/WebM 137 kbps"]:::new
    DL -->|"staging/raw.webm · 3,85 МБ полезной нагрузки"| PK["Packer.pack · PackDecision.decide<br/>remux | passthrough | encode<br/>+ LoudnessMeter (EBU R128 / BS.1770-4)"]:::new
    PK -->|"Music/‹uuid›.caf · I = −8,9 LUFS"| CV["LibraryStore.commitVersion<br/>одна транзакция GRDB"]:::new
    DL -->|"сырой заголовок + 225 с"| RC["Recognizer<br/>TitleCleaner → MetadataLookup → Matcher → CoverStore"]:::new
    RC -->|"Кино · Звезда по имени Солнце · 1989 · cover.heic"| SS[/"Шторка «Сохранить трек»"/]:::io
    SS --> CV
    CV --> LIB["Library: track · album · artist · passport · file_version · cover"]:::new
    LIB --> PE["PlayerEngine · AVQueuePlayer<br/>audioMix volume = 0,556 (−5,1 дБ)"]:::new
    PE -->|"PlayRecord{ratio 0,93, complete}"| JR["Journal.record → journal_play"]:::new
    SL[/"СЛАЙДЕР Прозрачно → Компакт"/]:::io --> RPL["RepackPlanner.plan<br/>340 треков · −0,39 ГБ · скачать 1,31 ГБ"]:::new
    RPL -->|"Passport → resolve (только Wi-Fi)"| DL
    PK -.->|"encode + S3 пройден → задача plastinka.refine"| BP["BitrateProbe · Zimtohrli<br/>минимальный битрейт сетки с d ≤ T(ступень)"]:::new
    BP -.-> CV

    EX["EXISTS: YouTubeKit · GRDB · AudioToolbox Opus · AVFoundation · ImageIO HEIC · Zimtohrli"]:::exists
    LG[/"LEGEND · ▱ ввод/вывод пользователя · ▭ seam (NEW, оранжевый) · серый = EXISTS · пунктир = фаза 1b"/]:::legend

    classDef io fill:#e7c9a6,stroke:#b3560f,color:#241f1a;
    classDef new fill:#b3560f,stroke:#7a3a0a,color:#fff;
    classDef exists fill:#d9d9de,stroke:#8a8a92,color:#1d1d1f;
    classDef legend fill:#ece4d6,stroke:#8a7c60,color:#241f1a;
```

### 3.5 Block-scheme — упаковка трека (ядро SOTA-хранения)

```mermaid
flowchart TD
    IN[/"сырой файл в staging/ + Passport<br/>{codec: opus, kbps: 137, lossless: false, container: webm, 225 с}<br/>ступень = Прозрачно (номинал 128)"/]:::io
    IN --> D0["PackDecision.decide · Packer/PackDecision.swift"]:::new
    D0 --> G1{"исходник без потерь?<br/>(flac / wav / alac)"}
    G1 -->|"да"| ENC
    G1 -->|"нет (opus 137)"| G2{"цель ≤ 0,8 × kbps источника?<br/>128 ≤ 109,6 ?"}
    G2 -->|"да → пережать вниз"| ENC
    G2 -->|"нет → хранить как есть"| G3{"контейнер играет AVPlayer?"}
    G3 -->|"m4a/AAC, mp3 → да"| PT["passthrough: копия файла<br/>mode = passthrough"]:::new
    G3 -->|"webm/ogg Opus → нет"| RM["WebMOpusDemuxer | OggOpusDemuxer → CAFWriter<br/>11 250 пакетов по 20 мс · pre-skip 312 → pakt.mPrimingFrames<br/>mode = remux, без перекодирования"]:::new
    ENC["Декодирование в PCM → Resampler → 48 kHz"]:::new
    ENC --> G4{"BitrateProbe доступен?<br/>(S3 пройден, фаза 1b)"}
    G4 -->|"нет / первичная упаковка"| NOM["OpusEncoder: номинал ступени<br/>VBR, 48 kHz, stereo"]:::new
    G4 -->|"да (задача refine на зарядке)"| PR["BitrateProbe.choose<br/>старт с номинала: прошёл → вниз, не прошёл → вверх<br/>по сетке ступени, ≤3 кодирования"]:::new
    NOM --> CW["CAFWriter → Music/‹uuid›.tmp.caf"]:::new
    PR --> CW
    PT --> LM
    RM --> LM
    CW --> LM["LoudnessMeter (BS.1770-4, Swift)<br/>I = −8,9 LUFS, пик = −0,3 dBFS<br/>gain = min(0, −14 − I) = −5,1 дБ"]:::new
    LM --> VF{"проверка: файл открывается AVAudioFile,<br/>|Δ длительности| ≤ 50 мс?"}
    VF -->|"нет"| FAIL[/"track.status = unpacked · сырой файл остаётся<br/>играет, если формат понятен AVPlayer"/]:::io
    VF -->|"да"| CMT["LibraryStore.commitVersion<br/>tmp → rename → транзакция: is_current ↔<br/>→ удалить старый файл · очистить staging"]:::new
    CMT --> OUT[/"трек в библиотеке: 3,88 МБ, Opus 137 (remux), −5,1 дБ"/]:::io

    n1[/"NOTE — правило «не пережимать хуже»: сжатый исходник кодируем заново, только если цель ≤ 0,8 × его битрейта.<br/>Иначе повторное сжатие даёт двойную потерю почти без выигрыша в месте.<br/>Граница: источник 120, цель 96 → 96 ≤ 96,0 → encode"/]:::note
    G2 -.-> n1
    n2[/"NOTE — AVPlayer не играет Opus в WebM/Ogg, только в CAF/MP4 (iOS 17+).<br/>Поэтому remux обязателен, а для прослушки потоком берём itag 140 (AAC)"/]:::note
    RM -.-> n2
    n3[/"NOTE — громкость только ослабляем: громкость AVAudioMix в диапазоне 0…1.<br/>Тихие треки не поднимаем (gain = 0)"/]:::note
    LM -.-> n3
    n4[/"NOTE — атомарность: до коммита старая версия не трогается.<br/>Если упали между записью .tmp и транзакцией, StartupSweep удалит *.tmp.*, старая версия продолжит играть"/]:::note
    CMT -.-> n4

    LG[/"LEGEND · ▱ ввод/вывод · ◇ решение · ▭ seam (NEW, оранжевый) · ┈ пояснение"/]:::legend
    classDef io fill:#e7c9a6,stroke:#b3560f,color:#241f1a;
    classDef new fill:#b3560f,stroke:#7a3a0a,color:#fff;
    classDef note fill:#faf6ee,stroke:#c3b499,color:#4b4237;
    classDef legend fill:#ece4d6,stroke:#8a7c60,color:#241f1a;
```

### 3.6 Block-scheme — распознавание и подтверждение

```mermaid
flowchart TD
    T[/"заголовок YouTube: «КИНО – Звезда по имени Солнце (Official Video) [HD 1080p]»<br/>канал «KINO official», 225 с"/]:::io
    T --> C1["TitleCleaner.clean · Recognizer/TitleCleaner.swift<br/>1) убрать скобки со словами-шумом<br/>2) делить по « – » « - » « — » « | »<br/>3) канал «X - Topic» → артист X"]:::new
    C1 -->|"artist «КИНО», title «Звезда по имени Солнце»"| L["MetadataLookup.candidates — параллельно, таймаут 6 с<br/>iTunes Search (entity=song, country=US, limit 10)<br/>MusicBrainz recording · Deezer search · Discogs (если есть токен)"]:::new
    L --> M["Matcher.score · нормализация: нижний регистр, ё→е, без пунктуации<br/>sim = 1 − Левенштейн / max(len)"]:::new
    M --> G{"title sim ≥ 0,90 и artist sim ≥ 0,85<br/>и |Δдлительности| ≤ 3 с?"}
    G -->|"да: 1,00 / 1,00 / 0 с"| OK["поля с ✓, лучший кандидат подставлен:<br/>Кино · Звезда по имени Солнце · альбом 1989"]:::new
    G -->|"нет"| RV["поля из TitleCleaner, кандидаты списком<br/>в фоне → track.status = needs_review"]:::new
    OK --> CS["CoverStore.ingest<br/>artworkUrl100 → 3000x3000bb → вниз до 1200 → HEIC q 0,8<br/>миниатюра 200 px q 0,7 · tint_hex = CIAreaAverage"]:::new
    RV --> CS
    CS --> SH[/"шторка «Сохранить трек» (приложение открыто)<br/>или тихое сохранение (фон)"/]:::io

    n1[/"NOTE — слова-шум (без учёта регистра): official video, official audio, official music video, lyric video, lyrics, visualizer, audio, hd, hq, 4k, 1080p, 720p, клип, премьера, live session.<br/>Скобка удаляется, только если она целиком из таких слов. «Судно (Борис Рыжий)» сохраняется"/]:::note
    C1 -.-> n1
    n2[/"NOTE — граница: Δ = 3 с → авто-✓, Δ = 4 с → на проверку"/]:::note
    G -.-> n2
    classDef io fill:#e7c9a6,stroke:#b3560f,color:#241f1a;
    classDef new fill:#b3560f,stroke:#7a3a0a,color:#fff;
    classDef note fill:#faf6ee,stroke:#c3b499,color:#4b4237;
```

---

## 4. Data model

### 4.1 Хранилище на телефоне

| Путь | Что | Видно в «Файлах» |
|---|---|---|
| `Documents/Music/<file_version-uuid>.caf` / `.m4a` / `.mp3` | текущие версии аудио; у каждой версии свой файл, поэтому перепаковка никогда не пишет поверх живого | да |
| `Documents/Backup/library-2026-12-05.sqlite` | снимок базы раз в 7 дней, хранятся последние 4 | да |
| `Library/Application Support/library.sqlite` | база GRDB (WAL) | нет |
| `Library/Application Support/Covers/<sha256>.heic`, `<sha256>_t.heic` | обложка 1200 px и миниатюра 200 px | нет |
| `Library/Caches/Staging/<job-uuid>.<ext>` | сырые исходники; лимит 2 ГБ, срок 72 ч, вытеснение FIFO | нет |

Info.plist: `UIFileSharingEnabled = YES`, `LSSupportsOpeningDocumentsInPlace = YES`, `UIBackgroundModes = [audio, fetch, processing]`, `BGTaskSchedulerPermittedIdentifiers = [plastinka.repack, plastinka.refine]`, `CFBundleDocumentTypes` для `public.mp3`, `public.mpeg-4-audio`, `org.xiph.flac`, `org.xiph.opus`, `com.microsoft.waveform-audio`, `com.apple.coreaudio-format`.

### 4.2 Лестница качества (`Core/QualityLadder.swift`)

| Ступень | id | Номинал, kbps | Сетка `BitrateProbe` | 4-мин трек на номинале | 1000 треков |
|---|---|---|---|---|---|
| Эконом | `economy` | 64 | 48, 56, 64, 80, 96 | 1,92 МБ | 1,92 ГБ |
| Компакт | `compact` | 96 | 64, 80, 96, 112, 128 | 2,88 МБ | 2,88 ГБ |
| **Прозрачно** (по умолчанию) | `transparent` | 128 | 96, 112, 128, 144, 160 | 3,84 МБ | 3,84 ГБ |
| Максимум | `max` | 160 | 128, 144, 160, 192 | 4,80 МБ | 4,80 ГБ |

Размер = kbps × 1000 / 8 × секунды. Для 4 минут (240 с) на 128 kbps: 128 000 / 8 × 240 = 3 840 000 Б.
Константы: `reencodeRatio = 0.8`, `loudnessTargetLUFS = -14.0`, `opusSampleRate = 48_000`, `minFreeBytes = 1_000_000_000`, `stagingCapBytes = 2_000_000_000`, `stagingTTL = 72 h`.
**Порог ступени** `T(step)` — медиана дистанции Zimtohrli на калибровочном корпусе (§7.2), закодированном номиналом ступени. По построению медианный трек корпуса проходит ровно на номинале. Лёгкие треки уходят ниже, тяжёлые выше.

### 4.3 `PackPlan` (результат `PackDecision.decide`)

```swift
enum PackPlan: Equatable {
  case remux                      // webm/Opus → CAF, без перекодирования
  case passthrough                // m4a/AAC, mp3, caf: копия как есть
  case encode(nominalKbps: Int)   // PCM → Opus/CAF; потом refine, если есть BitrateProbe
}
// Правила по порядку:
// 1) source.lossless                                   → .encode(step.nominal)
// 2) step.nominal ≤ reencodeRatio × source.kbps        → .encode(step.nominal)
// 3) source.codec == .opus && source.container ∈ {.webm, .ogg} → .remux
// 4) иначе (m4a/AAC, mp3, caf)                         → .passthrough
```

**Предпочтение формата у источника** (`resolve` выбирает первый доступный вариант):

| Источник | Порядок | Чего не берём |
|---|---|---|
| YouTube | itag 251 (Opus/WebM) → itag 140 (AAC/m4a) | видеопотоки |
| Bandcamp | `mp3-128` из `data-tralbum` | — |
| Internet Archive | FLAC → VBR MP3 → MP3 320 | Ogg Vorbis (в iOS нет декодера Vorbis) |
| Jamendo | `flac`, если `audiodownload_allowed` → иначе `mp32` | — |
| Импорт | что пришло: mp3, m4a, flac, wav, caf, opus (Ogg) | Ogg Vorbis → `failed: unsupported_codec` с сообщением |

### 4.4 Таблицы SQLite (миграция `v1`, примеры строк)

```sql
CREATE TABLE artist (id TEXT PRIMARY KEY, name TEXT NOT NULL, sort_name TEXT NOT NULL);
-- ('a1f0…', 'Кино', 'кино')

CREATE TABLE cover (id TEXT PRIMARY KEY, sha256 TEXT UNIQUE NOT NULL, source TEXT NOT NULL,
  width INT NOT NULL, height INT NOT NULL, tint_hex TEXT NOT NULL);
-- ('c7e2…', '9b41…', 'itunes', 1200, 1200, '#6b2f17')
-- source ∈ itunes|deezer|musicbrainz|discogs|bandcamp|youtube_frame|web|photos|file
-- youtube_frame — кадр видео или миниатюра YouTube Music (544 px); меньше 1200 px картинка не растягивается

CREATE TABLE album (id TEXT PRIMARY KEY, title TEXT NOT NULL, artist_id TEXT REFERENCES artist,
  year INT, cover_id TEXT REFERENCES cover);
-- ('b2d9…', 'Звезда по имени Солнце', 'a1f0…', 1989, 'c7e2…')

CREATE TABLE track (id TEXT PRIMARY KEY, title TEXT NOT NULL, artist_id TEXT REFERENCES artist,
  album_id TEXT REFERENCES album, track_no INT, year INT, duration_ms INT NOT NULL,
  cover_id TEXT REFERENCES cover,          -- переопределение обложки только для трека, иначе NULL
  liked_at TEXT,                            -- ISO-8601 или NULL; лента «Мне нравится» = ORDER BY liked_at DESC
  status TEXT NOT NULL,                     -- ok|needs_review|unpacked|source_gone
  loudness_lufs REAL, peak_db REAL, gain_db REAL NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL);
-- ('3f2a…', 'Звезда по имени Солнце', 'a1f0…', 'b2d9…', 1, 1989, 225000, NULL,
--  '2026-12-05T18:02:11Z', 'ok', -8.9, -0.3, -5.1, '2026-12-05T18:02:09Z')

CREATE TABLE passport (track_id TEXT PRIMARY KEY REFERENCES track,
  provider TEXT NOT NULL,                   -- youtube|bandcamp|archive|jamendo|import
  provider_id TEXT NOT NULL,                -- videoId | track URL | identifier/file | jamendo id | sha256 файла
  source_codec TEXT NOT NULL, source_container TEXT NOT NULL,
  source_kbps INT NOT NULL, source_lossless INT NOT NULL, source_sample_rate INT NOT NULL,
  fetched_at TEXT NOT NULL);
-- ('3f2a…', 'youtube', 'xK3pQ9mZ2aB', 'opus', 'webm', 137, 0, 48000, '2026-12-05T18:01:40Z')
CREATE INDEX passport_source ON passport(provider, provider_id);   -- «уже скачан?» при ⤓

CREATE TABLE file_version (id TEXT PRIMARY KEY, track_id TEXT NOT NULL REFERENCES track,
  rel_path TEXT NOT NULL, codec TEXT NOT NULL, kbps INT NOT NULL,
  mode TEXT NOT NULL,                       -- remux|passthrough|encode
  step TEXT NOT NULL, size_bytes INT NOT NULL,
  zimtohrli_ratio REAL,                     -- d / T(step), если работал BitrateProbe; иначе NULL
  is_current INT NOT NULL, created_at TEXT NOT NULL);
-- ('f001…', '3f2a…', 'Music/f001….caf', 'opus', 137, 'remux', 'transparent', 3876625, NULL, 1, '…')
CREATE UNIQUE INDEX one_current ON file_version(track_id) WHERE is_current = 1;

CREATE TABLE playlist (id TEXT PRIMARY KEY, name TEXT NOT NULL, created_at TEXT NOT NULL);
CREATE TABLE playlist_item (playlist_id TEXT REFERENCES playlist, track_id TEXT REFERENCES track,
  position REAL NOT NULL, PRIMARY KEY (playlist_id, track_id));
-- position REAL: при перетаскивании между 2.0 и 3.0 ставим 2.5, остальные строки не переписываем

CREATE TABLE journal_play (id INTEGER PRIMARY KEY, track_id TEXT NOT NULL,
  started_at TEXT NOT NULL, ended_at TEXT NOT NULL, listened_ms INT NOT NULL, duration_ms INT NOT NULL,
  end_reason TEXT NOT NULL,                 -- complete|skip|stop|interrupted
  context TEXT NOT NULL,                    -- liked|playlist:<id>|album:<id>|artist:<id>|search|shuffle_all|recent
  route TEXT NOT NULL,                      -- bluetooth|carplay|speaker|wired|airplay
  local_hour INT NOT NULL, weekday INT NOT NULL);
-- (1, '3f2a…', '2026-12-05T18:10:00Z', '2026-12-05T18:13:29Z', 209000, 225000, 'complete', 'liked', 'bluetooth', 21, 6)

CREATE TABLE journal_mark (id INTEGER PRIMARY KEY, track_id TEXT NOT NULL, at TEXT NOT NULL,
  kind TEXT NOT NULL);                      -- like|unlike|ban|unban

CREATE TABLE download_job (id TEXT PRIMARY KEY, track_id TEXT, provider TEXT NOT NULL, provider_id TEXT NOT NULL,
  intent TEXT NOT NULL,                     -- save|save_like|repack|refine
  state TEXT NOT NULL,                      -- queued|resolving|downloading|packing|done|needs_review|failed
  fail_reason TEXT, attempts INT NOT NULL DEFAULT 0, bytes_done INT, bytes_total INT, updated_at TEXT NOT NULL);

CREATE VIRTUAL TABLE track_fts USING fts5(track_id UNINDEXED, title, artist, album, tokenize = 'unicode61 remove_diacritics 2');
-- track_id связывает строку FTS с треком: неявный rowid таблицы track может смениться после VACUUM
-- в FTS пишется нормализованный текст (нижний регистр, ё→е), запрос нормализуется так же, поиск по префиксу: «звез*»
```

**Правило `end_reason`.** `listened_ms / duration_ms ≥ 0.90` → `complete`, даже если нажали «далее». Если `< 0.90` и пользователь перешёл к другому треку → `skip`. Пауза дольше 30 мин или закрытие → `stop`. Звонок или отключение маршрута → `interrupted`.

### 4.5 Пороги распознавания

`titleSim ≥ 0.90 ∧ artistSim ≥ 0.85 ∧ |Δdur| ≤ 3 s` → авто-✓. Сходство считается так: `sim = 1 − levenshtein(a, b) / max(len a, len b)` после нормализации (нижний регистр, `ё→е`, без пунктуации, схлопнутые пробелы).

---

## 5. Behavior — worked examples

### Example A — найти на YouTube, скачать, слушать (основной путь)

Входные данные: запрос «кино звезда по имени солнце», ступень **Прозрачно** (128), сеть LTE, свободно 40 ГБ.

| Шаг | Функция / правило | Вход | Выход |
|---|---|---|---|
| 1 | `MusicSource.search` × 5, параллельно, по 8 с | запрос | секция «Песни (YouTube Music)», первый результат: `Candidate{youtube, id 'xK3pQ9mZ2aB', «Звезда по имени Солнце», «Кино», 225 с}` |
| 2 | тап → `YouTubeSource.previewURL` | кандидат | URL itag 140 (AAC 129) → `PlayerEngine.preview` играет поток, на диск ничего не пишется |
| 3 | ♥ → `DownloadQueue.enqueue(intent: save_like)`; `journal_mark(like)` пишется сразу | кандидат | `download_job` в `queued` → `resolving` |
| 4 | `YouTubeSource.resolve` (YouTubeKit) | videoId | itag **251**: Opus/WebM, 48 kHz, в среднем **137 kbps**; `Passport{youtube, 'xK3pQ9mZ2aB', opus, webm, 137, lossless 0, 48000}` |
| 5 | URLSession background | URL потока | `Staging/<job>.webm`; полезная нагрузка 137 000 / 8 × 225 = **3 853 125 Б** |
| 6 | `PackDecision.decide` | opus 137, lossy, номинал 128 | правило 2: 128 ≤ 0,8 × 137 = 109,6? нет; правило 3: webm+opus → **`.remux`** |
| 7 | `WebMOpusDemuxer` → `CAFWriter` | WebM | 225 с / 20 мс = **11 250 пакетов**, средний пакет 342,5 Б (2-байтовый varint в `pakt`), `mPrimingFrames = 312` → `Music/f001….tmp.caf` = 3 853 125 + 22 500 (`pakt`) + около 1 000 (заголовки) ≈ **3 876 625 Б (3,88 МБ)** |
| 8 | `LoudnessMeter` | PCM декода | I = **−8,9 LUFS**, пик = −0,3 dBFS → gain = min(0, −14 − (−8,9)) = **−5,1 дБ** |
| 9 | проверка | `.tmp.caf` | `AVAudioFile` открывается, длительность 225,00 с против 225,00 с (Δ 0 ≤ 50 мс) ✓ |
| 10 | `TitleCleaner.clean` | «КИНО – Звезда по имени Солнце (Official Video) [HD 1080p]» | скобки «(Official Video)» и «[HD 1080p]» целиком из слов-шума → удалены; деление по « – » → artist «КИНО», title «Звезда по имени Солнце» |
| 11 | `MetadataLookup` → `Matcher` | кандидаты iTunes | лучший: «Звезда по имени Солнце» / «Кино» / альбом «Звезда по имени Солнце» (1989) / 225 000 мс → titleSim 1,00, artistSim 1,00 («кино» = «кино»), Δ 0 с → **авто-✓** |
| 12 | `CoverStore.ingest` | `artworkUrl100` → `…/3000x3000bb.jpg` (около 1,5 МБ JPEG) | вниз до 1200 → HEIC q 0,8 ≈ 140 КБ, миниатюра 200 px ≈ 9 КБ, `tint_hex '#6b2f17'` |
| 13 | шторка «Сохранить» → `LibraryStore.commitVersion` | всё выше | одна транзакция: artist, album, track (`liked_at` проставлен, потому что был ♥), passport, `file_version{remux, 137, 3 876 625, is_current 1}`; `.tmp.caf` → `.caf`; staging очищен |
| 14 | `PlayerEngine.play` | трек | `AVMutableAudioMixInputParameters.setVolume(10^(−5,1/20) = 0,556)`; Now Playing: название, артист, обложка |
| 15 | конец трека → `Journal.record` | слушал 209 из 225 с | ratio 0,929 ≥ 0,90 → `journal_play{end_reason: complete, context: liked, route: bluetooth, local_hour 21}` |

**Что видит пользователь:** трек вверху «Мне нравится» с обложкой; рядом «Opus 137 · 3,9 МБ»; играет на 5,1 дБ тише исходника, ровно с соседними треками.

### Example B — слайдер вниз: Прозрачно → Компакт (перепаковка)

Входные данные: 340 треков из YouTube, у всех `opus 137 remux`, средняя длительность 225 с. Новая ступень **Компакт** (96).

| Шаг | Функция / правило | Вход | Выход |
|---|---|---|---|
| 1 | `RepackPlanner.plan(to: compact)` → `PackDecision.decide` по каждому треку | opus 137, цель 96 | 96 ≤ 0,8 × 137 = 109,6 → **`.encode(96)`**, план отличается от текущего `remux`, значит трек в работу (340 из 340) |
| 2 | прогноз: Σ `file_version.size_bytes` против оценки `kbps × 1000 / 8 × сек + 23 500` (накладные расходы CAF, как в Example A) | сейчас 340 × 3 876 625 Б (Example A) | сейчас **1 318 052 500 Б ≈ 1,32 ГБ**; после: (2 700 000 + 23 500) × 340 = **925 990 000 Б ≈ 0,93 ГБ** → освободится **≈ 0,39 ГБ**; скачать заново 340 × 3 853 125 Б = **≈ 1,31 ГБ**, только по Wi-Fi |
| 3 | экран показывает «340 треков · освободится 0,39 ГБ · скачать 1,31 ГБ по Wi-Fi · [Перепаковать]» | подтверждение | `download_job{intent: repack}` × 340, `BGProcessingTaskRequest(plastinka.repack, requiresNetworkConnectivity: true, requiresExternalPower: false)`; в `URLSession` `allowsExpensiveNetworkAccess = false` |
| 4 | на каждый трек: `resolve` → загрузка → декодирование в PCM → `OpusEncoder(96)` → `CAFWriter` → `commitVersion` | `Staging/*.webm` | новая `file_version{encode, 96, ≈ 2 723 500 Б}` становится текущей, старая удаляется |

Граничные случаи по правилу 0,8:
- Источник AAC 129 (itag 140, если 251 недоступен), ступень **Максимум** (160): 160 ≤ 0,8 × 129 = 103,2? нет → контейнер m4a играет AVPlayer → **`.passthrough`**. Битрейт не завышаем.
- Источник 120 kbps, ступень Компакт (96): 96 ≤ 0,8 × 120 = **96,0** → да (сравнение нестрогое) → `.encode(96)`.
- Источник 121 kbps, ступень Компакт: 96 ≤ 96,8 → `.encode(96)`. Источник 119 kbps: 96 ≤ 95,2? нет → хранить как есть.
- Ступень обратно вверх (Компакт → Прозрачно) для YouTube-трека: `decide` даёт `.remux`, источник перекачивается, CAF получается 137 kbps, то есть возврат к оригиналу без потерь от повторного сжатия.

### Example C — подбор битрейта под трек (фаза 1b, исходник без потерь)

Входные данные: Internet Archive, FLAC 44,1 kHz / 16 бит, 360 с, в среднем 880 kbps → 880 000 / 8 × 360 = **39 600 000 Б (39,6 МБ)**. Ступень **Компакт**, сетка 64/80/96/112/128, порог `T(compact)` откалиброван (§7.2). Дистанции ниже показаны как `d / T`: ≤ 1 значит прошёл. **Числа d/T иллюстративные**, реальная шкала Zimtohrli станет известна после спайка S3. Логика выбора от этого не зависит.

| Шаг | Функция / правило | Вход | Выход |
|---|---|---|---|
| 1 | `PackDecision.decide` | lossless | правило 1 → `.encode(96)` |
| 2 | первичная упаковка (сразу) | FLAC → PCM → `Resampler` 44,1 → 48 kHz | Opus 96 → 96 000 / 8 × 360 = **4 320 000 Б**; трек играет сразу; FLAC остаётся в staging (лимит 2 ГБ / 72 ч); задача `plastinka.refine` |
| 3 | `BitrateProbe.choose` (на зарядке) | PCM 48 kHz, сетка | 96 → d/T = 0,81 ✓ → вниз |
| 4 | | | 80 → d/T = 0,94 ✓ → вниз |
| 5 | | | 64 → d/T = 1,27 ✗ → стоп, выбран **80** (3 кодирования, 3 сравнения) |
| 6 | `OpusEncoder(80)` → `commitVersion` | | 80 000 / 8 × 360 = **3 600 000 Б**; против номинала экономия 720 000 Б (**16,7 %**); против FLAC в **11 раз** меньше; `zimtohrli_ratio = 0.94` |

Плотный трек (контрпример): 96 → 1,18 ✗ → вверх, 112 → 1,04 ✗ → вверх, 128 → 0,86 ✓ → выбран **128**. Если и верх сетки не проходит, берётся верх сетки и записывается фактическое `zimtohrli_ratio > 1`.

### Example D — отказы

- **YouTube изменил защиту.** `YouTubeSource.resolve` бросает `ExtractionError.signature` → `download_job{state: failed, fail_reason: youtube_extraction}` → в «Загрузках» сообщение «YouTube изменил защиту — нужно обновить YouTubeKit», задача остаётся с кнопкой «Повторить». Никаких подставных результатов. Остальные источники продолжают работать.
- **Сбой посреди перепаковки.** Записан `Music/f002….tmp.caf` (новая версия), приложение убито до транзакции. При запуске `StartupSweep.run()` удаляет все `Music/*.tmp.*` и файлы `Music/*`, на которые не ссылается ни одна `file_version`. `file_version f001` по-прежнему `is_current = 1` и играет.
- **Мало места.** Свободно 1,2 ГБ, ожидаемый сырой файл 39,6 МБ → требуется `minFreeBytes + 2 × 39,6 МБ` = 1 079 200 000 Б ≤ 1,2 ГБ → загрузка идёт. При 1,05 ГБ свободного → `failed: no_space`, в «Загрузках» «Нужно ещё ≈ 30 МБ».
- **Источник пропал.** Видео удалено, `resolve` → 404 или «video unavailable». При перепаковке вниз: `track.status = source_gone`, локальная копия `opus 137` перекодируется в 96, потому что вниз можно. При перепаковке вверх трек пропускается, в прогнозе это отдельная строка «12 треков: источник недоступен».
- **Распознавание не нашло совпадений.** Δ длительности 4 с → не авто: поля берутся из `TitleCleaner`. Если приложение открыто, шторка ждёт подтверждения. В фоне → `track.status = needs_review`, в «Загрузках» метка «проверить».

---

## 6. Edge cases & failure modes

| Случай | Конкретный исход |
|---|---|
| itag 251 недоступен (только SABR), есть 140 | скачиваем 140 (AAC 129), правило 4 → `passthrough` `.m4a` |
| Нет ни 251, ни 140 | `failed: youtube_no_audio_stream`, честное сообщение, без запасного пути (он появится в подпроекте 3) |
| Прослушка потоком: у YouTube нет 140 | кнопка прослушки недоступна, подпись «прослушка недоступна, можно скачать» |
| Нет сети | поиск выключен с подписью «нет сети»; библиотека и плеер работают полностью; загрузки ждут сети |
| Загрузка прервалась | докачка с места обрыва (resume data URLSession); 3 попытки с паузами 10 с / 60 с / 300 с, затем `failed` с причиной |
| Ссылка YouTube протухла (около 6 ч) | `resolve` вызывается прямо перед загрузкой и при каждом повторе |
| MP3 с Bandcamp в альбоме | хранится как есть (`passthrough`); AVQueuePlayer не играет MP3 без пауз, поэтому возможен зазор между треками альбома. Это осознанно в v1, исправление — `encode` такого альбома по кнопке «Склеить альбом» в подпроекте 2 |
| Тихий трек (I = −19 LUFS) | gain = min(0, −14 + 19 = +5) = **0 дБ**, громкость 1,0, не усиливаем |
| Обложка из WebView не скачивается (403 или hotlink) | `WKWebView.takeSnapshot` области картинки → обрезка → HEIC |
| Одна обложка у двух альбомов | `cover.sha256` уникален, файл на диске один |
| Удаление трека | удаляются файлы всех `file_version`, строки track, passport и playlist_item; `journal_*` остаются (история для рекомендаций) |
| Удаление приложения | `Documents/Music` и `Documents/Backup` пропадут вместе с ним. Предупреждение в Настройках: «скопируй папку Пластинка через Файлы» |
| Истекла 7-дневная подпись | приложение не запускается, данные целы; SideStore или Xcode переподписывают, данные остаются |
| Миграция схемы | перед любой миграцией GRDB копия `library.sqlite` уходит в `Documents/Backup/pre-migration-<v>.sqlite` |

---

## 7. Testing strategy

### 7.1 Unit (`swift test` на Mac, без сети)

- `PackDecision.decide(opus 137 lossy webm, .transparent) == .remux`
- `PackDecision.decide(opus 137 lossy webm, .economy) == .encode(64)`
- `PackDecision.decide(aac 129 lossy m4a, .max) == .passthrough`
- `PackDecision.decide(kbps 120 lossy, .compact) == .encode(96)`; `kbps 119 → .remux` или `.passthrough` в зависимости от контейнера
- `PackDecision.decide(flac lossless, .compact) == .encode(96)`
- `TitleCleaner`:
  - «КИНО – Звезда по имени Солнце (Official Video) [HD 1080p]» → («КИНО», «Звезда по имени Солнце»)
  - «Radiohead - Weird Fishes/Arpeggi (Official Audio)» → («Radiohead», «Weird Fishes/Arpeggi»)
  - «Molchat Doma — Судно (Борис Рыжий) | Official Lyric Video» → («Molchat Doma», «Судно (Борис Рыжий)»)
  - канал «Bonobo - Topic» + «Kerala» → («Bonobo», «Kerala»)
  - «Boards of Canada | Roygbiv» → («Boards of Canada», «Roygbiv»)
- `Matcher`: Δ 3 с → авто; Δ 4 с → проверка; «Кино» против «КИНО» → artistSim 1,0
- `LoudnessMeter`: EBU Tech 3341, тест 1 (синус 1 кГц, −23 dBFS, стерео, 20 с) → **−23,0 ± 0,1 LUFS**
- gain: I = −8,9 → −5,1 дБ → громкость 0,556 ± 0,001; I = −19,0 → 0 дБ → 1,0
- `WebMOpusDemuxer` + `CAFWriter` на фикстуре `Packages/Packer/Tests/PackerTests/Fixtures/opus251-10s.webm` (10 с, её генерирует `Tools/make-fixtures.sh`): CAF открывается `AVAudioFile`, длительность 10,00 ± 0,02 с, `mPrimingFrames == 312`
- `OpusEncoder(64)` на 225 с PCM → размер 1 800 000 Б ± 10 %
- атомарность: внедрённый сбой после записи `.tmp.caf` → `StartupSweep.run()` → `.tmp.caf` удалён, путь текущей версии не изменился
- `RepackPlanner.plan` на фикстуре из 340 треков (как в Example B) → 340 задач, Δ = −392 062 500 Б (≈ −0,39 ГБ), скачать 1 310 062 500 Б (≈ 1,31 ГБ)
- `end_reason`: 0,42 + «далее» → `skip`; 0,93 + «далее» → `complete`
- позиции плейлиста: вставка между 2.0 и 3.0 → 2.5

### 7.2 Эталонный корпус и отчёт (Mac, вручную)

20 треков: 4 акустика/фолк, 4 рок/металл, 4 электроника, 3 хип-хоп, 3 классика, 2 русский рок. Источники: FLAC (Internet Archive, Jamendo) и YouTube 251. Скрипт `Tools/corpus-report` кодирует каждый трек всеми битрейтами сеток, считает Zimtohrli и выдаёт:
1. калибровку `T(step)` как медиану d на номинале;
2. таблицу «выбранный битрейт / размер / d/T» по трекам;
3. итоговую экономию против фиксированного номинала.

Этот отчёт — числовое доказательство G4. Если экономия меньше 5 %, `BitrateProbe` не включаем: он не окупает зарядку.

### 7.3 Живые проверки

- **Источники (смоук, вручную, нужна сеть):** по 5 запросов на YouTube, Bandcamp, Internet Archive и Jamendo. У каждого запроса есть хотя бы 1 результат, `resolve` проходит, файл упаковывается.
- **UI-тест в симуляторе:** поиск → прослушка → ⤓ → трек появляется в «Моё → Загрузки» → «Готово».
- **Чек-лист на iPhone перед каждой сборкой:**
  - фоновое воспроизведение 10 мин с выключенным экраном;
  - экран блокировки: пауза, далее, обложка;
  - CarPlay «Сейчас играет» показывает трек;
  - альбом из 3 CAF-треков, нарезанных из одного непрерывного файла, играет без слышимых пауз;
  - загрузка продолжается в свёрнутом приложении;
  - перепаковка 10 треков на зарядке;
  - импорт mp3 из Telegram через «Поделиться».

---

## 8. Constraints honored

- **«только для себя и на своих условиях»:** без App Store, без аккаунтов и телеметрии; все данные локально; в сеть уходят только запросы к источникам, метаданным и обложкам, которые запустил сам пользователь.
  Пре-резолв ссылок верхних результатов разрешён автором 2026-12-06; только ссылки, без медиа. (Когда «Лучшие
  совпадения» и результаты поиска утихли ~400 мс — ссылки потока первых трёх из каждого списка через VISIONOS, не больше
  двух запросов разом, смена текста отменяет; YouTubeKit ради догадки не зовётся.)
- **«скачать звук с видео YouTube в качестве песни»:** `YouTubeSource` (itag 251 → remux) и `TitleCleaner` с `Matcher`, который делает из видео трек с артистом, альбомом и обложкой.
- **«лёгкая замена обложки и предложение варианта по поиску в Google или ещё где»:** `CoverPickerSheet` с готовыми вариантами из 6 источников и `ImageSearchWebView` (Google / Яндекс). API не нужен: официальный Custom Search JSON API закрыт для новых клиентов.
- **«чистый интерфейс»:** стиль B, три вкладки, утверждённые макеты.
- **«свой механизм рекомендаций»:** журнал с первого дня (§4.4); сама логика с объяснением «почему» и ручками управления — подпроект 2.
- **«максимальное соотношение качество/место, выбор слайдером и перекачка, SOTA»:** Opus (лучший кодек по качеству на бит для прозрачного прослушивания); правило «не пережимать хуже» (0,8); подбор битрейта под трек по самой точной открытой метрике (Zimtohrli); перепаковка с прогнозом; перекачка по паспорту. Нейрокодеки отвергнуты с цифрами (§1).
- **Честные ошибки, без заглушек:** при отказе источника пользователь видит причину, подставных результатов не бывает (Example D).
- **Бесплатный Apple ID:** нужны только `audio`, `fetch` и `processing` в фоне, а также `CFBundleDocumentTypes`. Без App Groups, расширений, iCloud и CarPlay-entitlement.
- **Коммиты без строки Co-Authored-By Claude** (правило пользователя).

---

## 9. Scope & roadmap

- **P0 — подготовка (руками пользователя по пошаговой инструкции):**
  - освободить место до 50 ГБ свободного или больше;
  - обновить macOS 14.4 до macOS 26;
  - установить Xcode 26 и платформу iOS 26;
  - войти Apple ID в Xcode;
  - включить на iPhone «Режим разработчика»;
  - получить `client_id` на devportal.jamendo.com;
  - позже — SideStore для автопродления подписи.
- **Фаза 0 — спайки (до основной работы, каждый с критерием прохождения):**
  - **S1** — кодировщик Opus в AudioToolbox на iOS 26. Средний битрейт при 64, 96, 128 и 160 попадает в цель ±10 %, CAF играет в AVQueuePlayer. Если нет → libopus (`sbooth/opus-binary-xcframework`) с той же записью CAF.
  - **S2** — itag 251 перекладывается в CAF на устройстве для 3 реальных треков: длительность ±20 мс, pre-skip учтён, AVPlayer играет.
  - **S3** — Zimtohrli собирается под iOS arm64. Одно сравнение 4-минутного трека ≤ 10 с на устройстве, полный подбор (≤ 3 + 3) ≤ 30 с на зарядке. Если нет → `BitrateProbe` на телефоне выключен, лестница фиксирована, подбор переносится в подпроект 3 (Mac или сервер).
  - **S4** — YouTubeKit на 20 реальных видео: ≥ 18 из 20 отдают 251 или 140, и по LTE, и по Wi-Fi.
- **Фаза 1 — ядро:** Library, Sourcing (4 источника + импорт), Downloader, Packer (remux, passthrough, encode на номинале, громкость), Recognizer и обложки, Player, Journal, три вкладки, слайдер с перепаковкой.
- **Фаза 1b — подбор битрейта под трек** (если S3 пройден и корпус §7.2 показал ≥ 5 % экономии): CZimtohrli, `BitrateProbe`, задача `plastinka.refine`.
- **Подпроект 2 (отдельная спека):** рекомендации: волна со слайдером «знакомое ↔ новое», миксы, «Новое для тебя» с объяснением «почему», «не предлагать»; режим «бюджет места» с распределением качества по тому, насколько трек любимый, и выгрузкой забытого.
- **Подпроект 3 (отдельная спека):** домашний сервер (slskd, qBittorrent + Prowlarr, yt-dlp для SoundCloud и запасного YouTube, мастер-копии во FLAC, подбор битрейта на Mac), который подключается к приложению как ещё один `MusicSource` через Tailscale.

---

## 10. Open questions

1. **Если S3 не пройдёт:** держать фиксированную лестницу на телефоне до подпроекта 3 или взять на телефон ViSQOL? У ViSQOL корреляция ниже (0,48 против 0,68), и его сборка под iOS тоже не проверена.
2. **Когда добавить FLAC с Bandcamp** для бесплатных и «плати сколько хочешь» релизов (email-гейт; в этой спеке это non-goal): отдельным небольшим инкрементом сразу после фазы 1 или вместе с подпроектом 3?
3. **Финальное название приложения** (сейчас «Пластинка»).
