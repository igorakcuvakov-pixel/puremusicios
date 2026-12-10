# Пластинка — эквалайзер (план 10) — Design Spec

**Goal:** продвинутый эквалайзер внутри существующего `AVQueuePlayer` без потери склейки треков. В него входят:
- коррекция наушников по AutoEQ;
- вкусовой слой, который подбирается A/B-тестом с байесовской оптимизацией;
- тонкомпенсация от громкости;
- громкость как без эквалайзера (авто-громкость в tap, §11.2; было — честный преамп), мягкий лимитер на −1 dBFS и bypass, выровненный по громкости;
- профили, которые сами выставляются по выходу звука (наушники, CarPlay, Bluetooth-машина).

**Status:** draft
**From:**
- запрос пользователя 2026-12-06 (дословно в §1);
- ресерч [`../research/2026-12-06-equalizer-research.md`](../research/2026-12-06-equalizer-research.md) — все решения ниже взяты из него, ссылки вида «ресерч §N»;
- заметки к планам 10 и 11 в [`../plans/2026-12-05-plastinka-00-roadmap.md`](../plans/2026-12-05-plastinka-00-roadmap.md);
- решение пользователя об объёме v1 («Твой вариант»): все Must, плюс тест для машины с профилем «Машина», плюс тонкомпенсация.

Строки `file:line` указаны по коммиту `fb38774`. Файлы `App/*`, `Packages/Player`, `Packages/Sourcing` сейчас параллельно меняют другие задачи, поэтому при написании плана номера строк нужно сверить.

---

## 1. Problem & context

**Запрос пользователя:**

> «дальше нужен максимально продвинутый эквалайзер. Не дефолтный, а прям с продвинутыми опциями, сохранением пресетов и их автовыставлению для режимов (наушники, cayplay), и тестом для подбора идеальной конфигурации, поресерчи какие есть методологии.»

**Что есть сейчас:**
- **Громкость трека.** `PlayerEngine.makeItem` (`Packages/Player/Sources/Player/PlayerEngine.swift:483–506`) ставит `AVMutableAudioMixInputParameters.setVolume(10^(gain/20))`. Делает это только при `volume < 1` (строки 491–504). Громкость берётся из `LibraryTrack.gainDB` (`Packages/Library/Sources/Library/Models.swift:59`) и только ослабляет: `min(0, −14 − I)` (`Packages/Packer/Sources/Packer/Loudness.swift:94–96`).
- **Поток.** `PlayerEngine.playStream` (`PlayerEngine.swift:179–227`) вставляет `AVPlayerItem` без `AVAudioMix` (строка 222): это прогрессивный MP4/AAC, itag 140, 44,1 кГц (`Packages/Sourcing/Sources/Sourcing/YouTube/YouTubeStreamPicker.swift:32`).
- **Обработки звука нет.** Маршрут вывода никто не слушает, `outputVolume` никто не читает. Сессия — `.playback, .default` (`App/PlastinkaApp.swift:11`).
- **Склейка без пауз работает и проверена.** Признаки: `gaplessEdit`, `playerfig_doingGapless: YES` ([`results/s1-s2-gates.md`](../results/s1-s2-gates.md), раздел «Склейка»). Рецепт фикстуры уже есть: `LabRuns.gapless` (`App/Lab/LabRuns.swift:104–118`) — свип 200→2000 Hz, 6 с, разрез на кадре 144 123. Дорожная карта прямо требует встроить обработку, не ломая склейку (roadmap, заметка к плану 10).
- **В ядре эквалайзер был non-goal** (core spec §2). План 10 его вводит, и пользователь поставил его сразу после плана 02.

**Почему не «стандартный» EQ.** `AVAudioUnitEQ` требует `AVAudioEngine`, то есть отказа от `AVQueuePlayer` со склейкой по `pakt`. Графический EQ на 10–31 полосу ресерч относит к «Не делать» (§6.5). Доказательная часть ресерча — это три слоя:
- объективная коррекция по модели наушника (Harman/AutoEQ, ресерч §2.3);
- выученный вкус в двух осях (бас и верх — главные оси индивидуальных различий, ресерч §2.2);
- поправка на громкость (ресерч §2.5).

Каждый слой по отдельности есть у Wavelet, SoundID и Neutron, но все три вместе с автопрофилями по маршруту на iOS — только у Neutron (ресерч §6.1).

**Ограничения платформы, от которых зависит дизайн:**
- `MTAudioProcessingTap` с флагом `PreEffects` работает на `AVPlayerItem` файлов и прогрессивного HTTP. Не работает с HLS до iOS 27 — нам HLS не нужен.
- Склейка с tap, время жизни tap и задержка смены параметров не проверены (ресерч §3.1, риски 1–4). Поэтому **фаза 0 — блокирующий спайк** (§3.7).
- Swift в аудиопотоке формально не RT-безопасен (ресерч §3.2). Ядро пишется на C.
- `.carAudio` виден без CarPlay-entitlement. Bluetooth-машина выглядит как обычный `.bluetoothA2DP` (ресерч §4.1).
- Симулятор (iOS 27.2) не играет googlevideo с этого Mac (403 без VPN), а телефон пользователя — iOS 26.0. Поэтому проверки потока и повтор блокирующих замеров делаются на iPhone.

---

## 2. Goals / Non-goals

**Goals** (каждый проверяем, номера используются в §7):

- **G1 Движок.** На каждом `AVPlayerItem` очереди и потока висит `MTAudioProcessingTap` (`PreEffects`). В нём C-ядро на `vDSP_biquadm`: до 16 RBJ-секций на канал. Громкость трека считается внутри tap, `AVAudioMix.volume` больше не задаётся. Склейка не хуже, чем без tap: зазор на стыке ≤ 2 мс сверх базового, кадры на стыке совпадают с эталоном (S10.1).
- **G2 Параметры без блокировок.** Swift публикует блок параметров через кольцо из 8 слотов с seqlock. Аудиопоток читает без блокировок и аллокаций. Коэффициенты меняются плавно: `vDSP_biquadm_SetTargetsSingle`, τ = 20 мс. Громкость сглаживается с τ = 10 мс. Резкие смены (профиль, bypass) идут через «провал»: 15 мс вниз и 15 мс вверх.
- **G3 Цепочка.** Громкость трека → вкус (LSC 105 Hz, HSC 3 kHz) → тонкомпенсация (полка 1-го порядка, 130 Hz) → коррекция AutoEQ (≤ 10 фильтров) → преамп → лимитер. Порядок взят из ресерча §3.3 без crossfeed и баланса.
- **G4 AutoEQ.** Импорт `ParametricEQ.txt` вставкой текста или из файла. Встроенные профили AirPods Pro 2, AirPods Max, AirPods 4 и AirPods 4 (ANC). Обрезка огромных фильтров по правилам C1–C6 (§4.3).
- **G5 Преамп, лимитер, bypass.**
  - ~~Преамп = −max(0, максимальный подъём суммарной кривой) на сетке 480 точек плюс центры PK-фильтров.~~ Заменено авто-громкостью (§11.2): честный преамп делал «Машину» после теста тише на 8,6 LU. Максимальный подъём по той же сетке остаётся границей усиления.
  - Лимитер с мягким коленом: порог −1 dBFS, колено 2 dB, атака мгновенная, отпускание τ = 100 мс. Индикатор горит, если ослабление > 0,1 dB.
  - Кнопка «Сравнить» включает bypass той же громкости. Его усиление = преамп + K-взвешенный сдвиг громкости кривой.
- **G6 Профили и маршруты.**
  - Профиль = коррекция + вкус + флаг тонкомпенсации.
  - Привязка к выходу — по ключу `portType + uid`, `portName` служит подписью.
  - `.carAudio` всегда получает профиль «Машина». Bluetooth-машину пользователь помечает один раз.
  - Есть закрепление профиля до отключения.
  - Профиль сам переключается по `routeChangeNotification`, при смене показывается тост.
  - Всё хранится в `Application Support/Equalizer/equalizer.json`, `schemaVersion 1`.
- **G7 Тонкомпенсация.** Полка 1-го порядка 130 Hz, усиление G = 0,52 × ΔL, где ΔL = clamp(48 × (v_ref − v), 0, 24) dB. Отклонение от ISO 226:2003 ≤ 0,82 dB на 20 Hz–1 kHz. v_ref — эталонная громкость, своя для каждого маршрута. В наушниках по умолчанию выключена; для машины и динамика недоступна.
- **G8 Тест для наушников.**
  - 2 оси: бас −6…+10 dB, верх −6…+6 dB.
  - 12 сравнений, из них 2 контрольные; ответ по 5-ступенчатой шкале.
  - GP-модель предпочтений с ordinal-probit и аппроксимацией Лапласа; новая пара выбирается по Expected Improvement над текущим лучшим.
  - Отрывки: 3 по 10 с из своей библиотеки, выровненные по BS.1770 с точностью до 0,1 LU.
  - Стенд на `AVAudioEngine`, переключение A↔B за 15 мс.
  - В конце — слепое подтверждение.
- **G9 Тест для машины.** Стоянка, бас −6…+12 dB, верх −6…+4 dB, 12 сравнений, без коррекции. Результат пишется в профиль «Машина».
- **G10 График.** Три слоя — «Коррекция», «Вкус», «Итог» — на логарифмической оси 20 Hz–20 kHz, 121 точка (20 · 2^(i/12), i = 0…119, плюс 20 000 Hz). Подпись показывает преамп и тонкомпенсацию.
- **G11 Шов для плана 11.** Лента измерителей уровня без блокировок: RMS, пик и 3 полосы каждые 1024 кадра. Включается флагом, по умолчанию выключена, визуализации нет.

**Non-goals v1** (вторая волна; где подключается — §9.2):
- расширенный тест на 3 оси (+ середина);
- баланс L/R и разный EQ по каналам;
- ручной PEQ-редактор;
- аудиограмма из HealthKit;
- экспорт и импорт профилей;
- вариант AutoEQ для режимов ANC и Transparency (и по уровню громкости);
- дообучение теста с тёплым стартом (данные проб сохраняются уже в v1).

**Later (не в плане 10):**
- crossfeed (bs2b);
- грубый RTA машины с микрофона iPhone;
- 2D-пэд «теплее/ярче»;
- динамический EQ и многополосная компрессия;
- модель громкости Zwicker для выравнивания уровня;
- tap для HLS через TrackMixID (iOS 27);
- компенсация шума дороги по GPS.

**Не делать** (ресерч §6.5):
- виртуалайзер, «3D», реверб, «surround»;
- жанровые пресеты и «Bass Boost»;
- графический EQ на 31 полосу как основной интерфейс;
- апсемплинг, «hi-res», дизеринг;
- собственный пороговый тест слуха;
- «DSP score».

**Не входит и в план 11:**
- вкладка «Настройки»;
- раскладка экрана «Сейчас играет»;
- быстрый переключатель EQ на плеере;
- визуализация «живой обложки».

---

## 3. Architecture

### 3.1 Модули и швы

Новый локальный пакет `Packages/Equalizer` состоит из двух целей:
- **`CEQ`** (C) — всё, что работает в аудиопотоке, и вся математика фильтров. Один источник правды: Swift вызывает те же C-функции для графика и преампа.
- **`Equalizer`** (Swift) — модели, хранилище, маршруты, контроллер, тест.

Пакет собирается и тестируется `swift test` на Mac, как остальные (core spec §3.1). `MediaToolbox` и `Accelerate` есть и в macOS.

| Компонент | Файл (NEW, если не сказано иное) | Ответственность |
|---|---|---|
| Дизайн фильтров | `Packages/Equalizer/Sources/CEQ/eq_design.c` | RBJ PK/LSC/HSC, полка 1-го порядка, АЧХ, K-взвешивание |
| RT-ядро | `…/CEQ/eq_rt.c` | обработка буфера, чтение seqlock, лимитер, измерители. Отдельная единица трансляции, чтобы проверить символы (§7.1) |
| Движок | `…/CEQ/eq_engine.c` | создание, кольцо параметров (писатель), таблица сетапов `vDSP_biquadm` |
| Tap | `…/CEQ/eq_tap.c` | колбэки `MTAudioProcessingTap` целиком на C, `eq_tap_create` |
| Стенд A/B | `…/CEQ/eq_ab.c` | офлайн-рендер, RT-рендер двух буферов с кроссфейдом |
| Заголовок | `…/CEQ/include/ceq.h` | C-ABI (§4.4) |
| Модели и хранилище | `…/Equalizer/Model/EQDocument.swift`, `EQStore.swift` | Codable-документ, атомарная запись JSON |
| Математика | `…/Equalizer/Math/Curve.swift`, `Preamp.swift`, `LoudnessComp.swift`, `AutoEQ.swift` | обёртки над `eq_design`, преамп, bypass, тонкомпенсация, разбор и обрезка AutoEQ |
| Маршруты | `…/Equalizer/Routing/RouteResolver.swift` (чистая логика), `RouteMonitor.swift` | правила 1–7 (§3.5), `routeChangeNotification`, KVO `outputVolume` |
| Движок (Swift) | `…/Equalizer/Engine/EQEngine.swift` | `@MainActor`: собирает и публикует блок, фабрика `AVAudioMix` |
| Тест | `…/Equalizer/Test/PreferenceModel.swift`, `TestSession.swift`, `Stimuli.swift`, `ABRig.swift` | GP, сессия, отрывки и выравнивание, стенд `AVAudioEngine` |
| Контроллер | `…/Equalizer/EQController.swift` | `@MainActor @Observable`: документ, активный профиль, тост, статус, лимитер |
| Ресурсы | `…/Equalizer/Resources/AutoEQ/*.txt` | 4 встроенных `ParametricEQ.txt` (§4.3) |
| UI | `App/Equalizer/EQScreen.swift`, `EQGraph.swift`, `EQImportSheet.swift`, `EQTestFlow.swift`, `EQToastView.swift` | SwiftUI, стиль B |
| Спайк | `Spikes/EQTap/` (отдельный проект XcodeGen) | фаза 0 (§3.7), вне основного таргета |

**Швы в существующем коде** (EXISTS → что меняется):
- `PlayerEngine.init(paths:)` (`PlayerEngine.swift:67`) → `init(paths:audioMix:)`. Новый параметр — `public typealias AudioMixFactory = @MainActor (AVAssetTrack, _ gainDB: Double) throws -> AVAudioMix`. Player **не импортирует** Equalizer, фабрику подставляет App.
- `PlayerEngine.makeItem` (`PlayerEngine.swift:483–506`) → загружает аудиодорожку всегда, а не только при `volume < 1`, и ставит `item.audioMix = try factory(track, gainDB)`. Если фабрика бросила ошибку, работает старая ветка `setVolume` (строки 499–503), строка уходит в `DebugLog.append`, статус EQ становится «не применяется к этому треку».
- `PlayerEngine.playStream` (`PlayerEngine.swift:179–227`) → после `readiness == .playable` (строка 200) делает `asset.loadTracks(withMediaType: .audio).first` и ставит `audioMix = factory(track, 0)` на `AVPlayerItem` (строка 222). Если S10.2 провален — шаг выключается флагом `streamsUseTap = false` (§3.7).
- `PlayerEngine.start(at:)` (`:300`), `stop()` (`:384`), `rebuildUpcoming()` (`:364`), `itemFailed` (`:510`) → у снятого элемента `audioMix = nil` через 1 с (`TapReleaser`, ресерч §3.1 «время жизни»). Точный протокол фиксирует S10.4.
- `AppModel.init` (`App/AppModel.swift:78–87`) → создаёт `EQController(paths:)` до `PlayerEngine` и передаёт `audioMix: eq.audioMixFactory`.
- `RootView` (`App/RootView.swift:9–19`) → `.overlay(alignment: .top) { EQToastView() }`.
- `NowPlayingView.moreMenu` (`App/NowPlaying/NowPlayingView.swift:122–146`) → пункт «Эквалайзер…» открывает `EQScreen` в шторке. Условие показа меню (строка 125) становится «всегда»: пункт EQ есть у любого трека и потока.
- `MineView` (`App/Mine/MineView.swift:44–45`) → `ToolbarItem(placement: .topBarLeading)` с `slider.vertical.3` ведёт на `EQScreen`. Справа живёт Lab (Debug).
- `StoragePaths` (`Packages/Core/Sources/Core/StoragePaths.swift:28–32`) → `public var equalizerURL: URL { applicationSupport.appending(path: "Equalizer/equalizer.json") }`.
- Переиспользуются без изменений:
  - `LoudnessMeter` (`Loudness.swift:6–97`, BS.1770-4, только 48 кГц);
  - `PCM48.forEachChunk` (`Packages/Packer/Sources/Packer/Resampler.swift:5–11`);
  - `DiagnosticSignals` (`Packages/Packer/Sources/Packer/DiagnosticSignals.swift`: `sine` :10, `pinkNoise` :24, `sweep` :45, `split` :56, `writeWAV` :79, `decodeAll` :96);
  - `OpusEncoder.encode` (`Packages/Packer/Sources/Packer/OpusEncoder.swift:15`);
  - `YouTubeSource.playableStream` (`Packages/Sourcing/Sources/Sourcing/YouTube/YouTubeSource.swift:34`);
  - `DebugLog.append` (`Packages/Core/Sources/Core/DebugLog.swift:18`).

**Зависимости:** `Equalizer` → `CEQ`, `Core`, `Packer`. От `Packer` нужны `LoudnessMeter` и `PCM48` для стимулов теста. `App` → `Equalizer`. `Player` от `Equalizer` не зависит.

### 3.2 Цепочка v1 и бюджет секций

| № | Звено | Секции на канал | Значения |
|---|---|---|---|
| 1 | громкость трека | — (скаляр в tap) | `gainDB ≤ 0`, постоянная на item |
| 2 | вкус: бас | 1 | LSC 105 Hz, Q 0,70, −6…+10 (машина −6…+12) |
| 3 | вкус: верх | 1 | HSC 3000 Hz, Q 0,70, −6…+6 (машина −6…+4) |
| 4 | тонкомпенсация | 1 | полка 1-го порядка (b2 = a2 = 0), 130 Hz, 0…+12,48 dB |
| 5 | коррекция AutoEQ | ≤ 10 | PK, LSC, HSC после правил C1–C6 |
| 5а | ручные полосы (§11.5) | 10 | LSC угол 44,5 Hz, PK 63…8000 Hz Q 1,41, HSC угол 11,3 kHz; ±12 dB шагом 0,5 |
| 6 | авто-громкость (§11.2; было — преамп) | — (скаляр в tap) | K-громкость выхода = входа, в границах запаса по пику |
| 7 | лимитер | — | порог −1 dBFS, колено 2 dB |
| | **итого** | **≤ 23 из 32** (было ≤ 13 из 16) | 9 свободны под вторую волну |

Все линейные звенья при L = R коммутируют, поэтому порядок секций 2–5 в каскаде на результат не влияет (ресерч §3.3). Внутри float32 промежуточного клиппинга нет, преамп стоит в конце. ~~Если эквалайзер выключен, публикуются 16 тождественных секций и преамп 0 dB.~~ Пересмотрено (§11.1): выключенный эквалайзер и профиль «Без обработки» — элемент без tap (громкость трека через `AVAudioMix.volume`); у потока, где tap уже стоит, — блок bypass, тождество бит-в-бит без лимитера.

### 3.3 Block-scheme — обзор (воспроизведение, управление, тест)

```mermaid
flowchart LR
    subgraph exists["EXISTS"]
      LT["LibraryTrack.gainDB · Models.swift:59<br/>«Звезда по имени Солнце»: −5,1 дБ"]
      PE["PlayerEngine.makeItem · PlayerEngine.swift:483<br/>playStream · :179 (itag 140, 44,1 кГц)"]
      AQ["AVQueuePlayer<br/>склейка по pakt: priming 312"]
      LM["LoudnessMeter · Loudness.swift:6<br/>PCM48 · Resampler.swift:5"]
    end
    LT -->|"gainDB −5,1"| PE
    PE -->|"AudioMixFactory(track, −5,1) · NEW шов"| TF["EQEngine.audioMix → eq_tap_create<br/>PreEffects · gain 0,5559"]:::new
    TF -->|"item.audioMix (по одному tap на item)"| AQ
    AQ -->|"буферы ~10 мс, float32, не перемежённые"| TAP["eq_tap_process · eq_rt.c<br/>9 из 16 секций · преамп −10,57 · лимитер −1 dBFS"]:::new
    TAP --> OUT[/"ВЫХОД: AirPods / CarPlay / динамик"/]:::io

    RN[/"routeChangeNotification<br/>BluetoothA2DPOutput «AirPods Pro»"/]:::io --> RR["RouteResolver · правила 1–7"]:::new
    VOL[/"KVO outputVolume 0,375 (6/16)"/]:::io --> LC["LoudnessComp<br/>ΔL 12 → G +6,24 дБ"]:::new
    ST["EQStore · equalizer.json<br/>профили · привязки · закрепление"]:::new --> CTL
    RR --> CTL["EQController · @MainActor<br/>активный профиль «AirPods Pro 2»"]:::new
    LC --> CTL
    CTL -->|"секции + преамп + переход"| PUB["EQEngine.publish → кольцо 8 слотов, seqlock"]:::new
    PUB -.->|"atomic latest, читает каждый process"| TAP
    CTL --> TOAST[/"тост «AirPods Pro 2»"/]:::io
    CTL --> UI[/"EQScreen: график · Бас/Верх · AutoEQ · Сравнить · Лимитер"/]:::io

    UI -->|"«Подобрать по слуху»"| TS["TestSession · 12 сравнений<br/>GP + EI"]:::new
    TS --> STIM["Stimuli: 3 × 10 с из библиотеки<br/>рендер C-ядром → BS.1770 → ±0,1 LU"]:::new
    LM --> STIM
    STIM --> AB["ABRig · AVAudioEngine + AVAudioSourceNode<br/>A↔B 15 мс · основной плеер на паузе"]:::new
    AB --> ANS[/"ответ: A заметно / A чуть / одинаково / B чуть / B заметно"/]:::io
    ANS --> TS
    TS -->|"вкус (3, 1) → профиль"| CTL

    TAP -.->|"eq_meter_frame каждые 1024 кадра (флаг выкл.)"| P11[/"план 11: «живая обложка»"/]:::io

    LG[/"LEGEND · ▱ ввод/вывод · ▭ seam · оранжевый = NEW · серый блок = EXISTS · пунктир = без блокировок или будущий потребитель"/]:::legend
    classDef io fill:#e7c9a6,stroke:#b3560f,color:#241f1a;
    classDef new fill:#b3560f,stroke:#7a3a0a,color:#fff;
    classDef legend fill:#ece4d6,stroke:#8a7c60,color:#241f1a;
```

### 3.4 Block-scheme — один вызов `eq_tap_process` (аудиопоток)

Значения в узлах взяты из Example A (§5): AirPods, профиль с коррекцией, вкус (+4, −1), громкость 6/16 при эталоне 10/16, трек с громкостью −5,1 дБ, 48 кГц.

```mermaid
flowchart TD
    IN[/"MTAudioProcessingTapGetSourceAudio<br/>480 кадров × 2 канала, float32, timeRange 12,340 с, flags 0"/]:::io
    IN --> RD["прочитать latest · eq_rt.c<br/>seqlock: seq1 чётный → memcpy блока → seq2 == seq1"]:::new
    RD --> T1{"seq совпал?<br/>(не больше 3 попыток)"}
    T1 -->|"нет 3 раза"| KEEP["оставить прошлый блок<br/>(звук не прерывается)"]:::new
    T1 -->|"да"| V{"block.version ≠ applied?"}
    KEEP --> CONT
    V -->|"нет"| CONT{"непрерывность:<br/>timeRange.start == ожидаемый?"}
    V -->|"да, переход smooth (ползунок, громкость)"| SM["для каждой секции eq_design(spec, fs 48000)<br/>SetTargetsSingle, rate 0,001041 (τ 20 мс)"]:::new
    V -->|"да, переход dip (профиль, bypass, вкл/выкл)"| DIP["провал: 720 кадров вниз по старым коэф.<br/>SetCoefficientsSingle + ResetState<br/>720 кадров вверх"]:::new
    SM --> CONT
    DIP --> CONT
    CONT -->|"нет: перемотка или пропуск"| RST["vDSP_biquadm_ResetState<br/>ожидаемый = start + кадры"]:::new
    CONT -->|"да"| BQ
    RST --> BQ["vDSP_biquadm · 16 секций × 2 канала<br/>9 рабочих: 6 AutoEQ + LSC 105 +4 + HSC 3k −1 + LS1 130 +6,24"]:::new
    BQ --> GN["усиление: item −5,1 дБ × блок −10,57 дБ<br/>= −15,67 дБ (0,1647), сглаживание τ 10 мс"]:::new
    GN --> LIM{"пик кадра по модулю &gt; 0,7943 (−2 dBFS)?"}
    LIM -->|"нет (−6,37 dBFS на 50 Hz)"| MET
    LIM -->|"да"| GR["колено: gr = −(x+2)²/4 при −2…0 dBFS<br/>gr = −(x+1) выше 0 dBFS · атака мгн., отпуск τ 100 мс<br/>gr &lt; −0,1 дБ → limiter_hits++"]:::new
    GR --> MET
    MET{"meters_enabled?<br/>(в v1 выкл.)"}
    MET -->|"да, каждые 1024 кадра"| MF["eq_meter_frame: rms, peak, 3 полосы, item_time<br/>сигнал ДО эквалайзера, ПОСЛЕ громкости трека"]:::new
    MET -->|"нет"| OUT
    MF --> OUT[/"буфер на месте → AVAudioMix → выход"/]:::io

    n1[/"NOTE — в process нет malloc, free, mutex, dispatch и Objective-C; это проверяется сканом символов eq_rt.o (§7.1).<br/>Сетап vDSP_biquadm с 16 секциями создаётся вне аудиопотока"/]:::note
    BQ -.-> n1
    n2[/"NOTE — состояние фильтров: P2 (общее на движок для пары fs×каналы), если спайк S10.5 не нашёл чередования tap.<br/>Иначе P1 (своё у каждого tap) и известный переходный процесс на стыке (§3.7)"/]:::note
    CONT -.-> n2
    n3[/"NOTE — граница лимитера: −1,5 dBFS → gr −0,0625 → −1,5625 (не считается срабатыванием)<br/>+0,5 dBFS → gr −1,5 → −1,0 dBFS (индикатор горит)"/]:::note
    GR -.-> n3
    LG[/"LEGEND · ▱ данные на входе и выходе · ◇ решение · ▭ seam (C, NEW) · ┈ пояснение"/]:::legend
    classDef io fill:#e7c9a6,stroke:#b3560f,color:#241f1a;
    classDef new fill:#b3560f,stroke:#7a3a0a,color:#fff;
    classDef note fill:#faf6ee,stroke:#c3b499,color:#4b4237;
    classDef legend fill:#ece4d6,stroke:#8a7c60,color:#241f1a;
```

### 3.5 Block-scheme — выбор профиля по маршруту

```mermaid
flowchart TD
    RC[/"routeChangeNotification (любая причина) или запуск<br/>outputs.first = {portType, portName, uid}"/]:::io
    RC --> R1{"1. закрепление есть<br/>и pin.routeKey == ключ?"}
    R1 -->|"да"| PIN["профиль из pin"]:::new
    R1 -->|"нет; pin другого ключа → снять"| R2{"2. привязка по portType+uid?<br/>BluetoothA2DPOutput · AA:BB:CC:DD:EE:FF-tacl"}
    R2 -->|"да"| BIND["binding.profileID → «AirPods Pro 2»"]:::new
    R2 -->|"нет"| R3{"3. portType == CarAudio?"}
    R3 -->|"да"| CAR["профиль car «Машина»<br/>новая привязка kind car"]:::new
    R3 -->|"нет"| R4{"4. тот же portType и portName,<br/>но другой uid?"}
    R4 -->|"да: «AirPods Pro», uid …:00-tacl"| SAME["профиль старой привязки сразу<br/>тост «Похоже, это «AirPods Pro» — тот же профиль? Да / Нет»"]:::new
    R4 -->|"нет"| R5{"5. наушники по типу?<br/>A2DP · LE · HFP · Headphones · USBAudio"}
    R5 -->|"да: «Kia Ceed», A2DP"| NEWD["профиль headphones «Наушники»<br/>тост «Новое устройство «Kia Ceed» — Настроить / Это машина»"]:::new
    R5 -->|"нет"| R6{"6. Speaker?"}
    R6 -->|"да"| FLAT1["профиль flat «Без обработки»"]:::new
    R6 -->|"нет: AirPlay, HDMI, LineOut"| FLAT2["7. профиль flat"]:::new
    PIN --> AP
    BIND --> AP
    CAR --> AP
    SAME --> AP
    NEWD --> AP
    FLAT1 --> AP
    FLAT2 --> AP
    AP{"профиль ≠ активного?"}
    AP -->|"нет"| NOP[/"ничего не меняется, без тоста"/]:::io
    AP -->|"да"| PUBL["EQEngine.publish(transition: dip)<br/>+ v_ref маршрута для тонкомпенсации"]:::new
    PUBL --> TST[/"тост 2,5 с «Профиль: Машина»<br/>(с кнопками — 6 с)"/]:::io

    n1[/"NOTE — uid назначает система, стабильность не обещана (ресерч §4.1, риск 9).<br/>portName переименовывает пользователь, поэтому это подпись, а не ключ; правило 4 спрашивает подтверждение"/]:::note
    R4 -.-> n1
    n2[/"NOTE — «Это машина» меняет binding.kind на car и profileID на car — один раз и навсегда для этого uid"/]:::note
    NEWD -.-> n2
    LG[/"LEGEND · ▱ событие или вывод · ◇ правило · ▭ результат (NEW) · ┈ пояснение"/]:::legend
    classDef io fill:#e7c9a6,stroke:#b3560f,color:#241f1a;
    classDef new fill:#b3560f,stroke:#7a3a0a,color:#fff;
    classDef note fill:#faf6ee,stroke:#c3b499,color:#4b4237;
    classDef legend fill:#ece4d6,stroke:#8a7c60,color:#241f1a;
```

### 3.6 Block-scheme — сессия теста (наушники; машина — те же шаги, другие оси)

```mermaid
flowchart TD
    S0[/"0. Условия: тихо, режим ANC как обычно,<br/>«Адаптация наушников» выключена (прочитать её приложение не может)"/]:::io
    S0 --> S1["1. Маршрут и модель: коррекция AirPods Pro 2 или «без коррекции»"]:::new
    S1 --> S2["2. Отрывки: 3 трека из «Моё» → окно 10 с с наибольшей громкостью<br/>PCM48 → 48 кГц стерео float32"]:::new
    S2 --> G0{"скачанных треков ≥ 1?"}
    G0 -->|"нет"| NO[/"«Скачай хотя бы один трек» — тест не начинается"/]:::io
    G0 -->|"да"| S3["3. Громкость: нейтраль на L_T = −14 + преамп коррекции = −16,85 LUFS<br/>«поставь удобную громкость» → v_ref = 0,625 для маршрута"]:::new
    S3 --> LOOP["проба i из 12: отрывок ((i−1) mod 3)+1<br/>пара = (лучший, кандидат), порядок A/B случайный"]:::new
    LOOP --> CT{"i == 4 или i == 8?"}
    CT -->|"4: проба 1 наоборот<br/>8: из проб 5–7 с самым сильным ответом, наоборот"| REND
    CT -->|"нет"| REND["рендер A и B C-ядром (eq_render_offline)<br/>BS.1770: L_A −10,95, L_B −11,01 → усиления −5,90 / −5,84 дБ"]:::new
    REND --> PK{"пик после усиления ≤ −1 dBFS?"}
    PK -->|"нет: превышение e дБ"| LOW["оба варианта ниже на e (L_T − e)"]:::new
    PK -->|"да"| PLAY
    LOW --> PLAY[/"ABRig: петля 10 с, шов 50 мс, A↔B 15 мс"/]:::io
    PLAY --> ANS[/"ответ r ∈ {−2…+2} (положительный — за B)"/]:::io
    ANS --> FIT["PreferenceModel.fit: Лаплас, Ньютон ≤ 50 итераций<br/>μ, σ на сетке 17×13 = 221"]:::new
    FIT --> ACQ["лучший = argmax μ; кандидат = argmax EI(разность)<br/>Чебышёв ≥ 2 дБ, пара ещё не задавалась"]:::new
    ACQ --> ST{"i ≥ 8, лучший не менялся 4 пробы<br/>и max EI &lt; 0,05 — или i == 12?"}
    ST -->|"нет"| LOOP
    ST -->|"да"| CC{"контрольные противоречат?<br/>r_ориг × (−r_повтор) &lt; 0"}
    CC -->|"да, хотя бы одна"| SH["s = 8 → 4, пересчёт; сообщение<br/>«различия слабые — оставляю ближе к нейтрали»"]:::new
    CC -->|"нет"| RES
    SH --> RES["x* = argmax μ на сетке 1 дБ: (3, 1)"]:::new
    RES --> SK{"бас и верх x* оба в пределах ±1 дБ?"}
    SK -->|"да"| SAVE
    SK -->|"нет"| CF["подтверждение: x* против (0, 0) вслепую, отрывки 1 и 2<br/>счёт = сумма ответов за x*"]:::new
    CF --> CS{"счёт ≥ 0?"}
    CS -->|"да (+2)"| SAVE["вкус профиля = x*; lastTest сохранён; привязка к маршруту"]:::new
    CS -->|"нет"| ZERO["вкус = (0, 0): «найденное не победило коррекцию»"]:::new
    ZERO --> SAVE2[/"график и сохранение"/]:::io
    SAVE --> SAVE2

    n1[/"NOTE — модель (§4.5): GP, SE-ядро σ_f 1,5 и ℓ 4 дБ, prior mean −(b²+t²)/(2s²) с s = 8;<br/>ordinal-probit, шум 1, пороги ±0,5 и ±1,5"/]:::note
    FIT -.-> n1
    n2[/"NOTE — машина: сетка 19×11 (бас −6…+12, верх −6…+4), без коррекции, L_T = −14 LUFS, тонкомпенсации нет"/]:::note
    S1 -.-> n2
    LG[/"LEGEND · ▱ шаг пользователя или звук · ◇ правило · ▭ seam (NEW) · ┈ пояснение"/]:::legend
    classDef io fill:#e7c9a6,stroke:#b3560f,color:#241f1a;
    classDef new fill:#b3560f,stroke:#7a3a0a,color:#fff;
    classDef note fill:#faf6ee,stroke:#c3b499,color:#4b4237;
    classDef legend fill:#ece4d6,stroke:#8a7c60,color:#241f1a;
```

### 3.7 Фаза 0 — блокирующий спайк S10

**Что строим.** Отдельный проект `Spikes/EQTap/project.yml` (XcodeGen, `EQTapSpike.xcodeproj` в `.gitignore` по маске `*.xcodeproj`). В нём:
- приложение `EQTapSpike` (iOS 26.0) с хост-тестами `EQTapSpikeTests`;
- своя крошечная C-цель `Spikes/EQTap/CSpike/`: tap с режимами `passthrough` и `biquad` (одна секция `vDSP_biquadm`), предвыделенный буфер захвата (2 канала × 20 с × 48 000 float), журнал вызовов `{item, seq, timeRange.start, кадры, flags, mach_absolute_time}` на 100 000 записей, атомарные счётчики живых контекстов.

Зависимости — только `Packages/Core`, `Packages/Packer` (фикстуры) и `Packages/Sourcing` (поток на устройстве). Основной таргет `Plastinka` и `project.yml` спайк не трогает. В спайке нет кода, который потом переносится как есть: продовое ядро пишется в фазе 1.

**Запуск.**
- Симулятор: `xcodegen generate --spec Spikes/EQTap/project.yml && xcodebuild test -project Spikes/EQTap/EQTapSpike.xcodeproj -scheme EQTapSpike -destination 'platform=iOS Simulator,name=iPhone 17'`. Строки результата `S10.x <метрика>=<значение> PASS|FAIL` пишутся в лог теста и в `Documents/s10-results.json`.
- iPhone 17 Pro (iOS 26.0): тот же app, экран с кнопками, как у Lab. Журнал — `Documents/s10-log.txt`.
- Итог записывается в `docs/superpowers/results/s10-eq-tap.md`.
- Симулятор — iOS 27.2, телефон — iOS 26.0. Поэтому S10.1 и S10.4 повторяются на устройстве, и **решение принимается по устройству**.

**Фикстуры** (генерируются в тесте, как в `LabRuns.gapless`):
- (a) свип 200→2000 Hz, 6 с, −6 dBFS, разрез на кадре 144 123 → `A.caf` (144 123 кадра) + `B.caf` (143 877 кадров), `OpusEncoder.encode(kbps: 128)`;
- (b) синус 50 Hz, −6 dBFS, тот же разрез;
- (c) 200 файлов по 1 с (копии одного CAF);
- (d) `Packages/Packer/Tests/PackerTests/Fixtures/aac-10s.m4a` (AAC, 44 100 Hz, 2 канала, 10 с) отдаётся через `AVAssetResourceLoaderDelegate` по схеме `spike-stream://`: куски по 64 КБ с задержкой 20 мс. Так имитируется прогрессивный HTTP без сети.

| ID | Что проверяем | Где | Как меряем | PASS | Если FAIL |
|---|---|---|---|---|---|
| **S10.1** | склейка с tap | симулятор, затем iPhone (авто) + 1 прослушивание | (a) в `AVQueuePlayer`, tap passthrough на обоих item. **M1:** сумма кадров tap: A == 144 123, B == 143 877. **M2:** захват A‖B против `DiagnosticSignals.decodeAll(A)+decodeAll(B)`: SNR ≥ 60 dB в окне ±50 мс вокруг стыка, скачок \|x[n]−x[n−1]\| на стыке ≤ 1,5 × максимума скачка свипа. **M3:** таймер 200 Hz пишет `(CACurrentMediaTime, currentItem, currentTime)`; по последней секунде A и первой секунде B строится линейная подгонка; зазор = t_host(B, 0) − t_host(A, конец). Прогон без tap даёт базу. **M4** (только симулятор): в системном журнале есть `playerfig_doingGapless: YES` | M1 точно; M2; \|зазор_tap − зазор_без\| ≤ 2 мс и \|зазор_tap\| ≤ 5 мс; на слух на iPhone стык ровный | **блокирует** → S10.8 |
| **S10.2** | tap на потоке itag 140 | симулятор (d); iPhone: 3 реальных видео через `YouTubeSource.playableStream` | вызваны `prepare` и `process`; `mSampleRate` == 44 100, 2 канала, float32 не перемежённый; кадров за 10 с = 441 000 ± 1 024; перемотка на 5,0 с → первый `timeRange.start` ∈ [4,95; 5,05], обработка идёт дальше; на iPhone LSC +10 dB слышен | все условия у (d) и у 3 из 3 видео | **не блокирует движок:** поток играет без tap (`streamsUseTap = false`), на экране EQ подпись «На поток эквалайзер не действует» |
| **S10.3** | задержка смены параметра | симулятор + iPhone | раз в 2 с громкость блока меняется 0 ↔ −6 dB. t0 — публикация; t1 и τ_buf — первый буфер с новой версией; τ_play(t1) — из подгонки M3. Задержка = (t1 − t0) + (τ_buf − τ_play) | p95 ≤ 300 мс | не блокирует. 300–1000 мс: в плане пометка «Сравнить с задержкой». Больше 1000 мс: «Сравнить» работает, но с подписью «≈ N мс». Тест не затронут — он в своём стенде |
| **S10.4** | время жизни, утечки | симулятор, затем iPhone | (c): `advanceToNextItem` каждые 250 мс по 200 item; 20 перестроек `removeAllItems` + 3 новых item (как `start(at:)`, `PlayerEngine.swift:300`); снятым item `audioMix = nil` через 1 с; затем `removeAllItems` и 3 с ожидания. Меряем живые контексты (init++ / finalize--), вызовы `process` после `finalize`, `phys_footprint` до и после. На iPhone — один прогон Instruments Leaks на 2 мин | живых = 0; process-после-finalize = 0; прирост ≤ 5 МБ; Leaks — 0 контекстов tap | **блокирует** → S10.8 |
| **S10.5** | переходный процесс на стыке | симулятор | (b) с LSC 105 Hz +10 dB и преампом −10 dB. Эталон — тот же сигнал целиком через одну непрерывную секцию. e = захват − эталон в первые 50 мс B. Чередование: был ли `process` B раньше последнего `process` A (по журналу вызовов, 50 стыков) | выбор политики, не PASS/FAIL | пик e ≤ −50 dBFS → **P1** (своё состояние у tap). Иначе, если чередований 0 → **P2** (общее состояние на движок). Иначе P1 и прослушивание на iPhone альбома с басом на стыке: слышно → S10.8 |
| **S10.6** | `prepare` при смене маршрута | iPhone | AirPods ↔ динамик во время игры: сколько раз вызван `prepare` и какой `processingFormat` | — | только информация: ядро в любом случае берёт fs из `prepare` |
| **S10.7** | RTSan в Xcode | Mac | `clang -fsanitize=realtime` на `CSpike` | — | есть → включить в Debug-тесты `CEQ`; нет → остаётся скан символов (§7.1) |
| **V1** | кривая громкости iOS | iPhone, динамик + микрофон (`.measurement`, только в спайке) | розовый шум 10 с на каждом из 16 шагов (пользователь жмёт «−»), уровень с микрофона | наклон в диапазоне шагов 6…14 = 3,0 ± 0,75 dB на шаг | константа `R = 48 dB` (§4.6) заменяется измеренной × 16 |

Предварительная оценка S10.5 (Python-прототип этой спеки). Синус 50 Hz −6 dBFS, LSC +10 dB, обнуление состояния на стыке:
- пик ошибки **−23,3 dBFS** в первую 1 мс;
- −31,8 dBFS к 5 мс;
- −51,1 dBFS к 10 мс.

Для синуса 997 Hz пик −36,7 dBFS. Значит, P1 на басовом материале, скорее всего, даст слышимый «тук», и ожидаемый исход — **P2**.

**Политика P2** (общее состояние):
- Движок держит по одному сетапу `vDSP_biquadm` на каждую пару (fs, каналы): заранее созданы {48 000, 44 100} × {1, 2}; новые добавляются в `prepare`, не больше 8, только добавление, указатель публикуется атомарно.
- Tap продолжает состояние, только если прошлый пользователь сетапа закончил с `kMTAudioProcessingTapFlag_EndOfStream`, а этот tap начинает с `timeRange.start == 0`. Иначе `ResetState`.

**S10.8 — запасной путь «одна композиция»** (полдня, только если S10.1, S10.4 или S10.5 упёрлись):
- `AVMutableComposition`: A и B вставлены `insertTimeRange` в одну аудиодорожку, один `AVPlayerItem`, один tap;
- те же M1–M3 и прогон S10.4 на 200 перестройках композиции.

PASS → вариант **C1**:
- `PlayerEngine` собирает композицию-окно из текущего и 4 следующих треков;
- перемешивание и удаление пересобирают окно с `seek` на текущую позицию;
- поток остаётся отдельным item.

FAIL → вариант **B** (весь плеер на `AVAudioEngine`: своя склейка с priming/remainder из `pakt`, свой HTTP-стриминг, ресерч §3.1). Это отдельная переработка спеки и плана; фазы 1 и 3 (ядро, математика, тест) от выбора не зависят.

```mermaid
flowchart TD
    A[/"S10 на симуляторе (авто), затем на iPhone"/]:::io
    A --> B{"S10.1 склейка PASS<br/>и S10.4 время жизни PASS?"}
    B -->|"да"| C{"S10.5: пик e ≤ −50 dBFS?"}
    C -->|"да"| P1["P1: состояние у каждого tap"]:::new
    C -->|"нет"| D{"чередований process 0 из 50?"}
    D -->|"да"| P2["P2: общее состояние для fs×каналы"]:::new
    D -->|"нет"| E{"на iPhone стык альбома с басом слышен?"}
    E -->|"нет"| P1
    E -->|"да"| F
    B -->|"нет"| F["S10.8: одна композиция, один tap"]:::new
    F --> G{"M1–M3 и время жизни PASS?"}
    G -->|"да"| C1["вариант C1: окно-композиция из 5 треков"]:::new
    G -->|"нет"| VB["вариант B: AVAudioEngine-плеер<br/>переработка спеки, фазы 1 и 3 без изменений"]:::new
    P1 --> S2{"S10.2 поток PASS?"}
    P2 --> S2
    C1 --> S2
    S2 -->|"да"| OK[/"фаза 2: tap на всех item"/]:::io
    S2 -->|"нет"| NS[/"фаза 2: tap только на треках библиотеки, поток без EQ"/]:::io
    n1[/"NOTE — S10.3, S10.6, S10.7 и V1 исход не меняют: они задают константы и подписи"/]:::note
    A -.-> n1
    LG[/"LEGEND · ▱ этап · ◇ критерий · ▭ решение (NEW) · ┈ пояснение"/]:::legend
    classDef io fill:#e7c9a6,stroke:#b3560f,color:#241f1a;
    classDef new fill:#b3560f,stroke:#7a3a0a,color:#fff;
    classDef note fill:#faf6ee,stroke:#c3b499,color:#4b4237;
    classDef legend fill:#ece4d6,stroke:#8a7c60,color:#241f1a;
```

### 3.8 RT-безопасность и передача параметров

- **Колбэки tap целиком на C** (`eq_tap.c`): `init` выделяет контекст, `prepare` берёт fs, каналы и сетап, `process` обрабатывает, `unprepare` и `finalize` освобождают. Tap создаёт `eq_tap_create(engine, item_gain_db, &ref)` с `kMTAudioProcessingTapCreationFlag_PreEffects`. Swift вызывает `ref.takeRetainedValue()` ровно один раз: лишний release — известный краш (SO 46890403, ресерч §3.1). В аудиопотоке нет ни одной Swift-функции.
- **Кольцо параметров.**
  - 8 слотов `eq_block` (~600 Б, POD), у каждого `_Atomic uint32_t seq`.
  - Писатель — один поток, `@MainActor`. Пишет в слот `(latest+1) mod 8`: seq становится нечётным → поля → seq чётный (release), затем `atomic_store(latest, release)`.
  - Читатель: `atomic_load(latest, acquire)` → seq1 → `memcpy` → `atomic_thread_fence(acquire)` → seq2. Если seq1 нечётный или ≠ seq2, повтор, не больше 3 раз, иначе остаётся прошлый блок.
  - Писатель сливает публикации до ≤ 60 в секунду, поэтому слот переиспользуется не раньше чем через 8 × 16,7 = 133 мс. Копия занимает около 1 мкс.
  - Схема многочитательская, а значит выдерживает одновременную работу tap текущего и следующего item.
- **Коэффициенты считаются в аудиопотоке** из спецификаций секций (`eq_design`: до 16 × sin, cos, pow, sqrt ≈ 5 мкс, без аллокаций). Каждый tap считает их под свой fs (48 000 у Opus, 44 100 у потока). Поэтому склейка трека 48 кГц с треком 44,1 кГц не требует кэшей по частоте.
- **Сетап `vDSP_biquadm` всегда на 16 секций.** Неиспользуемые секции — тождество `[1, 0, 0, 0, 0]`. `CreateSetup` вызывается только вне аудиопотока.
- **Swift 6.** `EQEngine` — `@MainActor final class`, единственный писатель. Офлайн-рендер теста — чистые C-функции со своим состоянием, их можно звать из `Task.detached`. В рендер-блок `AVAudioSourceNode` указатель на `eq_ab_state` передаётся в обёртке `struct ABHandle: @unchecked Sendable`; блок только вызывает `eq_ab_render`.

### 3.9 Где живёт эквалайзер до плана 11

- **«Сейчас играет» → «⋯» → «Эквалайзер…»** открывает `EQScreen` в шторке поверх шторки плеера.
- **«Моё» → кнопка `slider.vertical.3` слева в навигации** открывает тот же `EQScreen` через `NavigationLink`.
- **Тост** — сверху поверх `RootView`.

Экран `EQScreen` (стиль B, тёмный, одна прокрутка, сверху вниз):
1. «Сейчас: AirPods Pro · Bluetooth» и выбор профиля (`Picker`) с переключателем «Только до отключения». Включён — это закрепление; выключен — смена привязки устройства.
2. Переключатель «Эквалайзер».
3. График (Swift Charts, `LineMark`). Ось X логарифмическая, 20 Hz–20 kHz, 121 точка (1/12 октавы, как в G10); ось Y −15…+15 dB. Серии «Коррекция», «Вкус», «Итог». Подпись: «Преамп −10,6 дБ · тонкомпенсация +6,2 дБ (громкость 6/16)».
4. Ползунки «Бас» и «Верх», шаг 0,5 dB, диапазоны по виду профиля (§3.2).
5. Строка «Коррекция: AirPods Pro 2 (crinacle 711, ANC)» → встроенные / «Вставить текст» / «Из файла…» / «Без коррекции»; ниже — заметки обрезки, если есть.
6. «Тонкомпенсация» — переключатель и «Эталон: 10/16 · Задать сейчас». Для машины и динамика выключено с подписью «громкость машины приложению не видна» или «на динамике не нужна».
7. Кнопка «Сравнить» (удерживать — bypass той же громкости) и точка «Лимитер».
8. «Подобрать по слуху» (полноэкранный `EQTestFlow`).
9. «Устройства»: список привязок с профилем и видом (наушники / машина / колонка), переключатель «Это машина», удаление свайпом.

План 11 перенесёт экран в «Настройки → Звук» и добавит быстрый переключатель на плеер. Сам `EQScreen` при этом не меняется.

### 3.10 Шов для плана 11 («живая обложка»)

Лента измерителей уже в v1 считается в `eq_rt.c`, но только при `eq_meters_enable(engine, true)`. В v1 никто её не включает, поэтому расход нулевой.

- **Сигнал** — после громкости трека и **до** эквалайзера. Анимация не прыгает при переключении EQ и bypass, а громкость между треками уже выровнена. Моно: (L+R)/2.
- **Кадр** — каждые 1024 сэмпла (21,3 мс при 48 кГц):
  ```c
  typedef struct { double item_time_s; float rms_db, peak_db, band_db[3]; uint32_t item_serial; } eq_meter_frame;
  ```
  Полосы (RMS, dBFS): бас — LP2 Баттерворта 250 Hz; середина — HP2 250 + LP2 4000; верх — HP2 4000. Это 4 дополнительные моно-секции.
- **Кольцо** — 64 кадра. Запись: `atomic_fetch_add` индекса + seqlock на кадре, что безопасно и при двух tap. Чтение: `eq_meters_latest(engine, &frame)` — последний целый кадр.
- **Синхронизация с выходом.** `item_time_s` берётся из `timeRange` буфера, а tap опережает вывод на величину из S10.3. План 11 сдвигает анимацию на неё: показывает кадр, у которого `item_time_s ≈ player.currentTime`.
- Spectral flux план 11 считает сам по разности `band_db` соседних кадров. FFT в tap не добавляется.

---

## 4. Data model

### 4.1 Swift-модели (`Equalizer/Model/EQDocument.swift`, все `Codable, Sendable, Equatable`)

```swift
public enum FilterKind: String, Codable, Sendable { case peak = "PK", lowShelf = "LSC", highShelf = "HSC" }
public struct FilterSpec: Codable, Sendable, Equatable { var kind: FilterKind; var freqHz: Double; var gainDB: Double; var q: Double }

public enum CorrectionSource: Codable, Sendable, Equatable {
  case builtin(id: String)                   // "airpods-pro-2" | "airpods-max" | "airpods-4" | "airpods-4-anc"
  case imported(name: String, text: String)  // исходный ParametricEQ.txt целиком, чтобы перечитать новым парсером
}
public struct Correction: Codable, Sendable, Equatable {
  var source: CorrectionSource
  var filters: [FilterSpec]                  // после C1–C6, ≤ 10, одинаково для L и R
  var declaredPreampDB: Double?              // строка «Preamp:» из файла — только для показа
  var clampNotes: [String]                   // «Фильтры 1 и 2 (+12,7 / −13,2 дБ) ослаблены ×0,61»
}
public struct Taste: Codable, Sendable, Equatable { var bassDB: Double; var trebleDB: Double }   // волна 2: + midDB: Double? (nil = 0)

public enum ProfileKind: String, Codable, Sendable { case flat, headphones, car, speaker }
public struct EQProfile: Codable, Sendable, Equatable, Identifiable {
  var id: String                             // "flat" | "headphones" | "car" | "p-<uuid>"
  var name: String
  var kind: ProfileKind
  var builtin: Bool                          // встроенные не удаляются, только «Сбросить»
  var correction: Correction?
  var taste: Taste
  var loudness: Bool
  var lastTest: TestRecord?
}
public struct TestRecord: Codable, Sendable, Equatable {
  var at: Date; var axes: String              // "headphones2" | "car2"
  var trials: [Trial]                         // данные для тёплого старта (волна 2)
  var controlsInconsistent: Int; var confirmScore: Int?
  var result: Taste
}
public struct Trial: Codable, Sendable, Equatable { var a: [Double]; var b: [Double]; var answer: Int; var excerpt: Int; var control: Bool }

public enum RouteKind: String, Codable, Sendable { case headphones, car, speaker, other }
public struct RouteKey: Codable, Sendable, Hashable { var portType: String; var uid: String }  // AVAudioSession.Port.rawValue
public struct RouteBinding: Codable, Sendable, Equatable {
  var key: RouteKey; var label: String        // portName на момент последней встречи
  var kind: RouteKind; var profileID: String
  var modelHint: String?                      // "airpods-pro-2"
  var referenceVolume: Float?                 // v_ref ∈ 0…1, у каждого маршрута своя; nil — не откалибровано
  var lastSeen: Date
}
public struct Pin: Codable, Sendable, Equatable { var key: RouteKey; var profileID: String }
public struct EQDocument: Codable, Sendable, Equatable {
  var schemaVersion: Int                      // 1
  var enabled: Bool                           // общий переключатель; первый запуск — false (§11.3)
  var enabledByUser: Bool?                    // nil — пользователь переключатель не трогал (§11.3)
  var profiles: [EQProfile]
  var bindings: [RouteBinding]
  var pin: Pin?
}
```

**Встроенные профили** создаются при первом запуске:
- `flat` «Без обработки»;
- `headphones` «Наушники» — вкус (0, 0), без коррекции;
- `car` «Машина» — вкус (0, 0) до теста.

Тонкомпенсация у всех трёх выключена.

**Пример `equalizer.json`** — после Example B и Example D (§5):

```json
{
  "schemaVersion": 1,
  "enabled": true,
  "pin": null,
  "profiles": [
    {"id": "flat", "name": "Без обработки", "kind": "flat", "builtin": true, "correction": null,
     "taste": {"bassDB": 0, "trebleDB": 0}, "loudness": false, "lastTest": null},
    {"id": "car", "name": "Машина", "kind": "car", "builtin": true, "correction": null,
     "taste": {"bassDB": 0, "trebleDB": 0}, "loudness": false, "lastTest": null},
    {"id": "p-5c1e0a7e", "name": "AirPods Pro 2", "kind": "headphones", "builtin": false,
     "correction": {"source": {"builtin": {"id": "airpods-pro-2"}}, "declaredPreampDB": -3.3, "clampNotes": [],
                    "filters": [{"kind": "LSC", "freqHz": 105, "gainDB": 0.5, "q": 0.7}, "…ещё 5…"]},
     "taste": {"bassDB": 3, "trebleDB": 1}, "loudness": true,
     "lastTest": {"at": "2026-12-07T19:40:00Z", "axes": "headphones2", "controlsInconsistent": 0,
                  "confirmScore": 2, "result": {"bassDB": 3, "trebleDB": 1}, "trials": ["…12 записей…"]}}
  ],
  "bindings": [
    {"key": {"portType": "BluetoothA2DPOutput", "uid": "AA:BB:CC:DD:EE:FF-tacl"}, "label": "AirPods Pro",
     "kind": "headphones", "profileID": "p-5c1e0a7e", "modelHint": "airpods-pro-2",
     "referenceVolume": 0.625, "lastSeen": "2026-12-07T19:41:02Z"},
    {"key": {"portType": "CarAudio", "uid": "CarAudio-7F3A"}, "label": "CarPlay",
     "kind": "car", "profileID": "car", "modelHint": null, "referenceVolume": null, "lastSeen": "2026-12-08T08:12:40Z"}
  ]
}
```

Встроенный профиль `headphones` в примере опущен, чтобы сократить его.

### 4.2 Хранение и миграция

- **Где:** `Library/Application Support/Equalizer/equalizer.json` (`StoragePaths.equalizerURL`). Не в `library.sqlite`, потому что:
  - данных несколько КБ, и они всегда читаются целиком при старте;
  - нет связи с таблицами библиотеки;
  - свой `DatabasePool` на тот же файл GRDB не советует, а `LibraryStore.db` закрыт (`LibraryStore.swift:8`);
  - JSON сразу готов для экспорта во второй волне;
  - тот же приём у плана 11 (раскладка в JSON).
- **Запись:** `JSONEncoder` с `.prettyPrinted, .sortedKeys` → `Data.write(to:options: .atomic)`. При движении ползунка — с задержкой 0,5 с после последнего изменения. После теста, импорта и смены привязки — сразу. Пишет только `@MainActor EQStore`. Ошибка записи видна на экране (тост через `EQErrorText`, «Настройки эквалайзера не сохранились: …»), а не только в `DebugLog`.
- **Чтение при старте:**
  - файла нет → встроенные профили, `enabled = false` (версия на tap: пауза ≈ 0,4 с на стыке у элемента с tap; план 10b на `AVAudioEngine` пересмотрит), `enabledByUser` нет (§11.3);
  - файл не прочитался по другой причине (ошибка ввода-вывода, запуск до первой разблокировки) → встроенные в памяти, **файл не перезаписывается**, баннер «Настройки эквалайзера не прочитались — изменения не сохраняю». Встроенные профили пишутся только при «файла нет» (`NSFileReadNoSuchFileError`, `ENOENT`);
  - JSON не разбирается → файл переименовывается в `equalizer.corrupt-2026-12-07T19-40-00Z.json`, работа идёт со встроенными, в `DebugLog` уходит строка, один раз показывается баннер «Настройки эквалайзера повреждены — начаты заново, копия сохранена»;
  - `schemaVersion > 1` (откат версии приложения) → документ живёт в памяти со встроенными профилями, **файл не перезаписывается**, баннер «Настройки из более новой версии — не изменяю их».
- **Миграции:**
  - v1 — первая версия, предшественника нет. Будущие версии мигрируют в коде: `EQDocument.migrate(fromVersion:)`. Новые поля опциональны (например, `Taste.midDB: Double?`) и декодируются из v1 без шага миграции.
  - **Миграции базы нет.** `track.gain_db` читается как раньше через `LibraryTrack.gainDB`; меняется только место, где громкость применяется (tap вместо `AVAudioMix.volume`).
- **Резервные копии:** снимок базы раз в 7 дней (план 07, core spec G12) копирует рядом и `Equalizer/equalizer.json`. Это пометка для плана 07.

### 4.3 AutoEQ: формат, встроенные профили, правила обрезки

**Грамматика** (подмножество Equalizer APO, которое пишет AutoEQ):
- регистр ключевых слов не важен;
- запятая в числе превращается в точку;
- строки на `#` и пустые пропускаются.

```
Preamp: <число> dB                                        → declaredPreampDB
Filter <n>: ON <PK|LSC|HSC> Fc <число> Hz Gain <число> dB Q <число>   → FilterSpec
Filter <n>: OFF …                                         → пропуск без заметки
Filter <n>: ON <другой тип> …                             → пропуск + заметка «фильтр n: тип LP не поддерживается»
прочее                                                    → заметка «строка k не распознана»
0 фильтров после разбора                                  → ошибка «Не нашёл ни одного фильтра в формате AutoEQ ParametricEQ»
```

Шелфы реализуются в той же Q-конвенции, что у Equalizer APO: RBJ с Q (ресерч §2.3, заметка oratory1990).

**Встроенные профили** — файлы `ParametricEQ.txt` из репозитория AutoEQ, скопированные дословно на шаге плана с одного закреплённого коммита. Путь и коммит записываются в первой строке комментарием `# source: <путь> @ <commit>`. Источник выбирается по приоритету ресерча §5.1 (oratory1990 → crinacle → Rtings):

| id | Модель | Источник (ресерч §2.3) | Preamp в файле |
|---|---|---|---|
| `airpods-pro-2` | AirPods Pro 2 | crinacle, стенд 711, режим ANC | −3,3 |
| `airpods-max` | AirPods Max | oratory1990 | −4,9 |
| `airpods-4` | AirPods 4 | Rtings, B&K 5128 earbud, стандарт | из файла |
| `airpods-4-anc` | AirPods 4 (ANC on) | Rtings, B&K 5128 earbud, ANC on | −6,2 |

Подсказка модели по `portName`:
- содержит «AirPods Pro» → `airpods-pro-2`;
- «AirPods Max» → `airpods-max`;
- «AirPods» → `airpods-4` с выбором «с ANC / без».

Пользователь подтверждает выбор: имя устройства он мог переименовать.

**Правила обрезки** (выполняются по порядку, каждое срабатывание пишет `clampNotes`):

| № | Правило | Значения |
|---|---|---|
| C1 | только PK, LSC, HSC | прочие пропускаются |
| C2 | диапазоны | Fc ∈ [20; 20 000] Hz, Q ∈ [0,2; 8] |
| C3 | противонаправленная пара | если \|g_i\| > 8 dB и есть j с противоположным знаком, \|g_j\| ≥ 4 dB, \|log2(Fc_i/Fc_j)\| ≤ 1,5 октавы → g_i и g_j × s, где s = 8 / max(\|g_i\|, \|g_j\|) |
| C4 | одиночный фильтр | \|g\| > 8 dB → ±8 dB |
| C5 | число | больше 10 включённых → оставить 10 с наибольшим \|g\| (при равенстве — с меньшим номером) |
| C6 | итог коррекции | собственный максимальный подъём коррекции > 10 dB (сетка §4.6) → все g × (10 / подъём) |

### 4.4 C-ABI (`CEQ/include/ceq.h`)

```c
#define EQ_MAX_SECTIONS 32   // было 16; 23 занято с ручными полосами (§11.5)
#define EQ_MAX_CHANNELS 2
typedef enum { EQ_IDENTITY = 0, EQ_PK = 1, EQ_LSC = 2, EQ_HSC = 3, EQ_LS1 = 4 } eq_kind;  // LS1 — полка 1-го порядка
typedef struct { uint8_t kind; float freq_hz, gain_db, q; } eq_section_spec;
typedef enum { EQ_SMOOTH = 0, EQ_DIP = 1 } eq_transition;
typedef struct eq_engine eq_engine;

eq_engine *eq_engine_create(void);                                  // один раз, не RT, не освобождается
// писатель (один поток — MainActor):
void eq_publish(eq_engine *, const eq_section_spec specs[EQ_MAX_CHANNELS][EQ_MAX_SECTIONS],
                float chain_gain_db, eq_transition t);               // chain_gain = преамп или усиление bypass
// дизайн (чистые функции, любой поток):
void   eq_design(eq_section_spec s, double fs, double coeffs_out[5]); // [b0 b1 b2 a1 a2], a0 = 1
double eq_response_db(const eq_section_spec *s, int n, double fs, double freq_hz);
double eq_kweight_db(double freq_hz);                               // K-фильтр BS.1770 на 48 кГц
// tap:
OSStatus eq_tap_create(eq_engine *, float item_gain_db, MTAudioProcessingTapRef *out); // PreEffects
// диагностика (атомарное чтение, любой поток):
int32_t  eq_live_taps(void);
uint64_t eq_limiter_hits(eq_engine *);                              // счётчик сэмплов с gr < −0,1 дБ
// план 11:
void eq_meters_enable(eq_engine *, bool on);
bool eq_meters_latest(eq_engine *, eq_meter_frame *out);
// тест:
void eq_render_offline(const eq_section_spec *specs, int n, double fs,
                       const float *const *in, float *const *out, int channels, int frames, float gain_db);
typedef struct eq_ab_state eq_ab_state;                             // два буфера, позиция, выбор, кроссфейд
void eq_ab_render(eq_ab_state *, float *const *out, int channels, int frames);  // RT
void eq_ab_select(eq_ab_state *, int which);                        // 0 = A, 1 = B; атомарно
```

Спецификации идут по каналам `[2][16]` с первого дня. В v1 оба канала заполняются одинаково, а раздельный EQ по каналам во второй волне — это просто разные данные, ABI не меняется.

### 4.5 Модель предпочтений (`Test/PreferenceModel.swift`)

Модель полностью определена ниже, поэтому числа Example B воспроизводятся до 1e−3.

| Элемент | Значение |
|---|---|
| Область, наушники | x = (b, t), b ∈ [−6; 10], t ∈ [−6; 6] dB; сетка кандидатов 1 dB: b по возрастанию, внутри — t по возрастанию, 17 × 13 = **221** точка |
| Область, машина | b ∈ [−6; 12], t ∈ [−6; 4]; 19 × 11 = **209** точек |
| Латентная полезность | f(x) ~ GP(m, k) |
| Априорное среднее | m(x) = −(b² + t²) / (2s²), s = 8. После противоречивого контроля s = 4. Пример: m(8, −4) = −80/128 = −0,625 |
| Ядро | k(x, x′) = σ_f² · exp(−½ · ‖x − x′‖² / ℓ²), σ_f = 1,5, ℓ = 4 dB по обеим осям. Пример: k((0,0), (8,−4)) = 2,25 · e^(−2,5) = 0,1847. Гиперпараметры фиксированы, не подбираются (Brochu, ресерч §2.2) |
| Ответ | r ∈ {−2, −1, 0, +1, +2} = «A заметно лучше», «A чуть лучше», «одинаково», «B чуть лучше», «B заметно лучше» |
| Правдоподобие | d = f(B) − f(A) + ε, ε ~ N(0, 1). Пороги c = [−∞, −1,5, −0,5, 0,5, 1,5, +∞]; P(r \| d) = Φ(c_{r+3} − d) − Φ(c_{r+2} − d) |
| Апостериор | Лаплас по f в различных показанных точках (n ≤ 25). Ньютон: f ← K(I + WK)⁻¹(Wf + ∇) + (I + KW)⁻¹m, где W = −∇² log p. Старт f = m. Не больше 50 итераций или до max\|Δf\| < 1e−9. К диагонали K добавляется 1e−6 |
| Прогноз | μ(x) = m(x) + k_xᵀ∇(f̂); cov(x, y) = k(x, y) − k_xᵀ(I + WK)⁻¹W k_y |
| Лучший | x_best = argmax μ на сетке; при равенстве — меньший индекс |
| Кандидат | argmax EI на сетке по **разности** с лучшим: Δμ = μ(x) − μ(x_best), σ_d² = σ²(x) + σ²(x_best) − 2·cov(x, x_best), EI = Δμ·Φ(Δμ/σ_d) + σ_d·φ(Δμ/σ_d). Только точки с max(\|Δb\|, \|Δt\|) ≥ 2 dB, пара с лучшим ещё не задавалась; при равенстве — меньший индекс |
| Первая пара | (0, 0) против случайной точки сетки с max(\|b\|, \|t\|) ≥ 4 (`SystemRandomNumberGenerator`; в тестах — сид) |
| Контрольные | проба 4 = проба 1 в обратном порядке; проба 8 = из проб 5–7 та, у которой max \|r\| (при равенстве — последняя), в обратном порядке. Противоречие: r_ориг · (−r_повтор) < 0 |
| Остановка | 12 проб, или после пробы ≥ 8, если x_best не менялся 4 пробы подряд и max EI < 0,05 |
| Результат | x* = argmax μ (после пересчёта с s = 4, если было противоречие) |
| Подтверждение | пропускается, если max(\|b*\|, \|t*\|) ≤ 1. Иначе 2 слепые пробы x* против (0, 0) на отрывках 1 и 2; счёт = сумма ответов за x*; счёт ≥ 0 → x*, < 0 → (0, 0) |

**Почему EI по разности, а не по σ(x).** Сравнения задают только разности полезностей, поэтому общий сдвиг уровня f остаётся неопределённым. Из-за этого σ(x) после 1–3 проб почти одинакова везде (1,26–1,50). EI по маргинальной σ гнал прототип по соседям на 1 dB: при оптимуме (5, 1) он закончил в (2, 2). EI по σ_d нашёл (3, 1), а это в зоне неразличимости оптимума (§5, Example B).

**Почему порог 2 dB.** Пары с разницей в 1 dB на шелфе дают «одинаково» и почти не несут информации.

### 4.6 Константы (`Equalizer/Math/Constants.swift` и `ceq.h`)

| Константа | Значение | Откуда |
|---|---|---|
| Вкус: бас | LSC 105 Hz, Q 0,70 | шелф Harman 105 Hz (ресерч §5.2) |
| Вкус: верх | HSC 3000 Hz, Q 0,70 | ресерч §5.2 |
| Тонкомпенсация | полка 1-го порядка, f_c = 130 Hz, G = 0,52 × ΔL | подгонка минимакс к ISO 226:2003 при L_ref = 80 phon, ΔL 6–30 dB, 18 третьоктавных частот 20 Hz–1 kHz: макс. ошибка **0,82 dB**. Оптимум без округления — 132,5 Hz и 0,518 (0,75 dB); при L_ref 75 и 83 phon ошибка 0,88 и 0,79 dB. Это подход Fierro, Rämö, Välimäki 2019 (ресерч §2.5) с нашими константами |
| ΔL | clamp(R × (v_ref − v), 0, 24) dB, R = 48 dB (3 dB на шаг 1/16) | R — допущение, проверяется в V1; ΔL ≤ 24 → G ≤ 12,48 dB |
| Полка 1-го порядка, цифровая | билинейное преобразование с предыскажением: W = tan(π f_c / fs), √g = 10^(G/40); b0 = (1 + W√g)/a0, b1 = (W√g − 1)/a0, a1 = (W/√g − 1)/a0, a0 = 1 + W/√g, b2 = a2 = 0 | DC = G, Найквист = 0 dB |
| Сетка преампа | 20 · 2^(i/48), i = 0…478, плюс 20 000 Hz = **480 точек**, плюс Fc каждого PK | ресерч §2.7 |
| Сдвиг для bypass | ΔL_eq = 10·lg(Σ w_b·10^(H_b/10) / Σ w_b), w_b = 10^(K(f_b)/10), 29 третьоктавных полос 25 Hz–16 kHz (розовый шум: равная мощность на полосу) | K-фильтр — `Loudness.swift:20–28` |
| Сглаживание | коэффициенты τ = 20 мс (rate = 1 − e^(−1/(0,02·fs)) = 0,001041 при 48 кГц и 0,001133 при 44,1 кГц, threshold 1e−5); усиление τ = 10 мс; провал 15 + 15 мс (720 кадров при 48 кГц, 662 при 44,1 кГц) | ресерч §3.4 |
| Лимитер | T = −1 dBFS, колено W = 2 dB (−2…0 dBFS), сцепка по каналам, атака мгновенная, отпускание τ 100 мс; индикатор при gr < −0,1 dB, горит 1 с, опрос 10 Hz | ресерч §2.7 |
| Тест | 12 проб, 3 × 10 с, окно: шаг 1 с, начало ≥ 15 с, конец ≤ длительность − 10 с; L_T = −14 + преамп коррекции (машина: −14); точность выравнивания 0,1 LU; пик ≤ −1 dBFS; A↔B 15 мс; шов петли 50 мс | ресерч §5.3–5.4 |
| Тост | 2,5 с; с кнопками — 6 с | — |
| Запись JSON | задержка 0,5 с | — |
| Освобождение tap | `item.audioMix = nil` через 1 с после снятия | ресерч §3.1 |

---

## 5. Behavior — worked examples

Python-прототип этой спеки (RBJ, ISO 226, GP) посчитал все числа ниже. Юнит-тесты (§7.1) проверяют те же значения.

### Example A — сквозной расчёт цепочки: AutoEQ + вкус + тонкомпенсация → преамп → лимитер

**Входные данные:**
- маршрут: `BluetoothA2DPOutput`, «AirPods Pro», uid `AA:BB:CC:DD:EE:FF-tacl`, привязка → профиль «AirPods Pro 2»;
- коррекция — профиль в формате AutoEQ. Строки 1, 2 и 6 взяты из образца формата в ресерче §2.3, строки 3–5 иллюстративные; реальный файл подставит план:
  ```
  Preamp: -3.3 dB
  Filter 1: ON LSC Fc 105 Hz Gain 0.5 dB Q 0.70
  Filter 2: ON PK Fc 427 Hz Gain -2.6 dB Q 0.80
  Filter 3: ON PK Fc 2400 Hz Gain 3.0 dB Q 2.00
  Filter 4: ON PK Fc 5600 Hz Gain -3.4 dB Q 3.50
  Filter 5: ON PK Fc 8200 Hz Gain 2.5 dB Q 2.00
  Filter 6: ON HSC Fc 10000 Hz Gain -1.8 dB Q 0.70
  ```
- вкус (+4,0; −1,0), тонкомпенсация включена, v_ref = 0,625 (10/16), текущая `outputVolume` = 0,375 (6/16);
- трек «Звезда по имени Солнце» (core spec, Example A): CAF Opus 48 кГц, `gain_db −5,1`, `peak_db −0,3`.

| Шаг | Функция / правило | Вход | Выход |
|---|---|---|---|
| 1 | `RouteResolver.resolve` (правило 2) | ключ `BluetoothA2DPOutput` + uid | профиль `p-5c1e0a7e` «AirPods Pro 2» |
| 2 | `AutoEQ.parse` + C1–C6 | 6 строк `ON`, \|g\| ≤ 3,4 | 6 фильтров без изменений, `clampNotes = []`, `declaredPreampDB = −3,3` (только показ) |
| 3 | `LoudnessComp.deltaL` | 48 × (0,625 − 0,375) | ΔL = **12,0 dB** (не больше 24) |
| 4 | `LoudnessComp.gain` | 0,52 × 12,0 | G = **+6,24 dB** → секция `LS1 130 Hz +6,24` |
| 5 | сборка секций | 6 + 2 + 1 | 9 из 16, ещё 7 — тождество |
| 6 | `Curve.total` (`eq_response_db`, fs 48 000) | 9 секций | 20 Hz: коррекция +0,49 · вкус +3,99 · тонкомпенсация +6,08 = **+10,57**; 50 Hz +9,59; 100 Hz +6,12; 1 kHz −0,50; 2,4 kHz +2,58; 5,6 kHz −3,70; 16 kHz −2,64 dB |
| 7 | `Preamp.compute` | 480 точек + Fc PK {427, 2400, 5600, 8200} | максимум **+10,57 dB на 20 Hz** → преамп **−10,57 dB** |
| 8 | `Preamp.bypassOffset` | K-взвешенный розовый, 29 полос | ΔL_eq = **+1,56 dB** → усиление bypass = −10,57 + 1,56 = **−9,00 dB** |
| 9 | `EQEngine.publish(transition: .smooth)` (менялась громкость) | specs[2][16], chain_gain −10,57 | слот (latest+1) mod 8, версия n+1 |
| 10 | `eq_tap_process` → `eq_design` под fs 48 000 | LSC 105 +4 Q 0,7 | `[1.00226761, −1.98246024, 0.98042839, −1.98250374, 0.98265249]`; `LS1 130 +6,24` → `[1.00620811, −0.98197998, 0, −0.9881881, 0]`; `SetTargetsSingle` rate 0,001041 |
| 11 | усиление в tap | item −5,1 dB (0,5559 — то же число, что сегодня даёт `setVolume`) × блок −10,57 dB (0,2963) | **−15,67 dB = 0,1647**, сглаживание τ 10 мс |
| 12 | лимитер: худший сэмпл трека на 50 Hz | −0,3 − 5,1 + 9,591 − 10,566 | **−6,37 dBFS** < −2 dBFS → gr = 0, индикатор не горит |
| 13 | `EQScreen` | — | график трёх слоёв; подпись «Преамп −10,6 дБ · тонкомпенсация +6,2 дБ (громкость 6/16)». После §11.2: «Громкость как без эквалайзера · тонкомпенсация +6,2 дБ (громкость 6/16)», усиление считает tap |

**Что слышит пользователь.** Бас на 50 Hz поднят на 9,59 − (−0,50) = 10,1 dB относительно 1 kHz. Середина звучит на −15,67 − 0,50 = −16,2 dB цифровой шкалы. Перегрузки нет, потому что преамп честный.

**Граничные точки по громкости** (тот же профиль):

| outputVolume | ΔL | G | Макс. подъём (где) | Преамп | ΔL_eq bypass |
|---|---|---|---|---|---|
| 0,6875 (11/16) — выше эталона | 0 | 0 (секции нет) | +4,48 (20 Hz) | −4,48 | +0,04 |
| 0,625 (10/16) — ровно эталон | 0 | 0 | +4,48 | −4,48 | +0,04 |
| 0,375 (6/16) | 12,0 | +6,24 | +10,57 | −10,57 | +1,56 |
| 0,0625 (1/16) | 27 → **24** (clamp) | +12,48 | считается тем же кодом | — | — |

Переход 10/16 → 6/16 меняет преамп с −4,48 на −10,57 dB. Вместе с системными −12 dB (4 шага × 3) середина становится тише на 18,1 dB вместо 12. Это цена честного преампа при тонкомпенсации (§6.2, R18). Переход идёт рампой τ 10 мс, без щелчков.

### Example B — тест для наушников: 12 сравнений и обновления апостериора

**Входные данные:**
- профиль «AirPods Pro 2» из Example A, у коррекции максимальный подъём +2,85 dB → L_T = −14 − 2,85 = **−16,85 LUFS**;
- 3 отрывка из «Моё»;
- первая точка (случайная) = (8, −4).

Ответы даёт **модельный слушатель** из юнит-теста: полезность u(b, t) = −((b − 5)/4)² − ((t − 1)/3)², оптимум (5, 1). Ответ — разность u с порогами ±0,5 и ±1,5, без шума. В таблице A — лучший на момент пробы; на экране порядок случайный.

**Выравнивание громкости в пробе 1** (`Stimuli.levelMatch`). Иллюстративный отрывок с розовым спектром и I = −11,0 LUFS:
- A = коррекция + (0, 0): K-взвешенный сдвиг +0,049 → L_A = −10,95 LUFS → усиление −16,85 − (−10,95) = **−5,90 dB**;
- B = коррекция + (8, −4): сдвиг −0,012 → L_B = −11,01 → **−5,84 dB**;
- пики после рендера (иллюстративно) A −0,4, B +2,1 dBFS → после усиления −6,30 и −3,74 → оба ≤ −1, сдвиг не нужен.
- Граница: если бы пик B был +5,5 dBFS → −0,34 > −1, превышение 0,66 → в этой пробе L_T = −17,51, усиления −6,56 и −6,50 (разность прежняя).

**Апостериор после пробы 1:**
- ответ r = −2 («A заметно лучше»);
- f̂(0,0) = **0,810**, f̂(8,−4) = **−1,435**; d = −2,244; P(r = −2 | d) = Φ(−1,5 + 2,244) = 0,772;
- ∇ = (+0,392; −0,392); W = [[0,445; −0,445], [−0,445; 0,445]]; Ньютон сошёлся за 5 итераций;
- x_best = (0, 0), μ = 0,810;
- кандидаты:

| Точка | μ | σ_d | EI |
|---|---|---|---|
| (−4, 3) | 0,2064 | 1,5066 | **0,3470** — выбран |
| (−3, 4) | 0,2058 | 1,5065 | 0,3467 |
| (−5, 0) | 0,2058 | 1,5065 | 0,3467 |
| (−4, 2) | 0,3127 | 1,4046 | 0,3466 |
| (5, 1) — истинный оптимум | −0,1166 | 1,4034 | 0,2145 |
| (8, −4) | — | — | пара уже задавалась |
| (1, 0) | — | — | Чебышёв 1 < 2, исключена |

После первой пробы EI почти плоский по всей «другой стороне» от проигравшей точки: разница между первым и вторым местом 0,0003. Это намного больше ошибки float64, поэтому выбор детерминирован, но юнит-тест сверяет EI с допуском 1e−4, а не 1e−3.

**Ход всей сессии:**

| № | Тип | A | B | r | x_best после | μ(x_best) | Следующий кандидат | EI |
|---|---|---|---|---|---|---|---|---|
| 1 | BO | (0,0) | (8,−4) | −2 | (0,0) | 0,810 | (−4,3) | 0,347 |
| 2 | BO | (0,0) | (−4,3) | −2 | (1,0) | 1,356 | (−1,−3) | 0,320 |
| 3 | BO | (1,0) | (−1,−3) | −2 | (2,1) | 1,894 | (0,1) | 0,162 |
| 4 | контроль пробы 1 | (8,−4) | (0,0) | +2 | (1,1) | 1,991 | (3,1) | 0,172 |
| 5 | BO | (1,1) | (3,1) | +1 | (2,1) | 2,076 | (4,3) | 0,136 |
| 6 | BO | (2,1) | (4,3) | 0 | (3,1) | 2,029 | (2,3) | 0,164 |
| 7 | BO | (3,1) | (2,3) | −1 | (3,1) | 2,116 | (2,−1) | 0,109 |
| 8 | контроль пробы 7 (max \|r\| среди 5–7, последняя) | (2,3) | (3,1) | +1 | (3,1) | 2,161 | (2,−1) | 0,118 |
| 9 | BO | (3,1) | (2,−1) | −1 | (3,1) | 2,280 | (5,2) | 0,072 |
| 10 | BO | (3,1) | (5,2) | 0 | (3,1) | 2,250 | (6,2) | 0,067 |
| 11 | BO | (3,1) | (6,2) | 0 | (3,1) | 2,164 | (5,3) | 0,078 |
| 12 | BO | (3,1) | (5,3) | 0 | **(3,1)** | 2,133 | — | — |

Ранняя остановка не сработала: после пробы 8 лучший не менялся, но max EI после проб 9–11 — 0,067…0,078, выше порога 0,05. Сессия заняла все 12 проб.

**Контрольные пробы:**
- проба 1: r = −2 за (0,0); повтор: +2 за (0,0) → −2 × (−2) = 4 > 0, согласовано;
- проба 7: −1; повтор +1 → согласовано.

Противоречий 0, s = 8 остаётся. **x* = (3, 1).** Модельный слушатель оценивает его в u = −0,25: это внутри зоны неразличимости вокруг оптимума (5, 1), где разность меньше 0,5. Нейтраль (0, 0) стоит −1,674.

**Подтверждение.** max(3, 1) > 1, поэтому подтверждение нужно. Пара (3,1) против (0,0) на отрывках 1 и 2: d = 1,424 → +1 и +1, счёт **+2 ≥ 0** → принять.

**Итог:**
- `taste = {bassDB: 3, trebleDB: 1}`, `lastTest` записан, привязка AirPods ↔ профиль подтверждена, v_ref = 0,625 (с шага 3);
- новый максимальный подъём при громкости на эталоне: +3,48 dB на 20 Hz → преамп −3,48;
- время: 12 × ~25 с + 2 × 20 с ≈ **5 мин 40 с**, плюс 1,5 мин подготовки.

**Граничный случай — противоречивый контроль.** Тот же слушатель, но в пробе 8 он ответил −1 вместо +1:
- после пробы 8 x_best сдвигается на (3, 2);
- после 12 проб противоречий 1 → s = 4, пересчёт → **x* = (3, 2)**, μ = 0,453;
- пользователь видит «Различия слабые — оставляю ближе к нейтрали»;
- подтверждение идёт как обычно.

**Граничный случай — оптимум в нейтрали.** Для слушателя с оптимумом (0, 0) модель отдаёт x* = (0, 0). Подтверждение пропускается (max ≤ 1), вкус = (0, 0), профиль = только коррекция.

**Статистика прототипа.** 120 сессий со случайным оптимумом на сетке, шумом ответа N(0, 1) (как у модели) и сидом 7:
- 84 % результатов в зоне неразличимости (u ≥ −0,5);
- 98 % при u ≥ −1;
- 2,5 % хуже нейтрали;
- 14 % сессий с противоречивым контролем.

Тест в машине (оси 19×11) на оптимумах (9, −2), (12, −6), (6, 2) дал (9, −2), (11, −5), (4, 2).

### Example C — импорт AutoEQ с обрезкой (AirPods 4, ANC on) и ошибка разбора

**Вход:** вставленный текст. Фрагмент ниже содержит два фильтра из ресерча §2.3; запятая в числе — как при вставке из русской раскладки:
```
Preamp: -6,2 dB
Filter 1: ON LSC Fc 105 Hz Gain 12.7 dB Q 0.70
Filter 2: ON PK Fc 49 Hz Gain -13.2 dB Q 0.44
Filter 3: ON LP Fc 18000 Hz Gain 0 dB Q 0.71
Filter 4: OFF PK Fc 3000 Hz Gain 2.0 dB Q 1.00
```

| Шаг | Правило | Вход | Выход |
|---|---|---|---|
| 1 | разбор, «,» → «.» | 5 строк | Preamp −6,2 (показ); фильтры 1 и 2; фильтр 3 — заметка «фильтр 3: тип LP не поддерживается»; фильтр 4 OFF — молча пропущен |
| 2 | C2 | Fc 105 и 49, Q 0,70 и 0,44 | в диапазоне, без изменений |
| 3 | C3 | \|12,7\| > 8; противоположный −13,2, \|−13,2\| ≥ 4; log2(105/49) = **1,10 ≤ 1,5** | s = 8 / 13,2 = **0,606** → LSC **+7,70**, PK **−8,00**; заметка «Фильтры 1 и 2 (+12,7 / −13,2 дБ) — противонаправленная пара, ослаблены ×0,61» |
| 4 | C4, C5 | \|g\| ≤ 8, 2 фильтра | без изменений |
| 5 | C6 | собственный подъём пары | до обрезки +5,47 dB на 20 Hz; после **+3,28 dB** ≤ 10 → без изменений |
| 6 | результат | — | коррекция: 2 фильтра. Форма сохранена в пропорции: 49 Hz −1,31 → −0,72; 150 Hz −2,68 → −1,70; 400 Hz −1,17 → −0,61 dB. Минимум кривой −2,74 dB на 170 Hz → −1,70 на 158 Hz |

Если бы оба фильтра обрезались по отдельности до ±8 (C4 без C3), было бы +3,58 dB на 20 Hz и −1,64 на 160 Hz. Соотношение 12,7 : 13,2 сломалось бы. C3 его сохраняет.

**Ошибка разбора.** Вставлен `GraphicEQ: 20 -3.1; 21 -3.0; …` (другой формат AutoEQ):
- 0 фильтров → ошибка «Не нашёл ни одного фильтра в формате AutoEQ ParametricEQ. На autoeq.app выбери «Parametric EQ» (Equalizer APO)»;
- профиль не меняется, ничего не сохраняется.

### Example D — автопереключение по маршруту

| Шаг | Событие (outputs.first) | Правило §3.5 | Результат |
|---|---|---|---|
| 1 | запуск: `Speaker`, «Динамик iPhone» | 6 | `flat`; без тоста (это не смена); `EQEngine.publish(.dip)` |
| 2 | `newDeviceAvailable`: `BluetoothA2DPOutput`, «AirPods Pro», `AA:BB:CC:DD:EE:FF-tacl` | 2 | «AirPods Pro 2» ≠ `flat` → провал 15 + 15 мс → тост «Профиль: AirPods Pro 2»; v_ref = 0,625 → тонкомпенсация по `outputVolume` |
| 3 | в машине: `CarAudio`, «CarPlay», uid `CarAudio-7F3A` | 3 | `car` «Машина»; создана привязка kind `car`; тонкомпенсация выключена (громкость машины не видна) → тост «Профиль: Машина» |
| 4 | другая машина: `BluetoothA2DPOutput`, «Kia Ceed», `11:22:33:44:55:66-tacl` | 5 | `headphones` «Наушники» + тост «Новое устройство «Kia Ceed» — Настроить / Это машина» (6 с) |
| 5 | пользователь нажал «Это машина» | — | привязка: kind `car`, profileID `car` → публикация → тост «Профиль: Машина». В следующий раз срабатывает правило 2 сразу |
| 6 | закрепление: на AirPods выбран «Без обработки» с «Только до отключения» | 1 | `pin = {AirPods key, flat}`; тост «Закреплено до отключения» |
| 7 | AirPods отключились → `Speaker` | 1: ключ ≠ pin → pin снят → 6 | `flat`. При следующем подключении AirPods снова «AirPods Pro 2» |

**Граница — сменился uid.** После перепривязки AirPods приходят с `AA:BB:CC:DD:EE:00-tacl` и тем же «AirPods Pro»:
- правило 4 сразу применяет «AirPods Pro 2» и показывает тост «Похоже, это «AirPods Pro» — тот же профиль? Да / Нет»;
- «Да» → у старой привязки меняется ключ;
- «Нет» → новая привязка с `headphones`.

### Example E — граничные и отказные случаи цепочки

- **Лимитер в колене.** Тихий динамичный трек: I = −15,2 LUFS → gain = min(0, −14 + 15,2) = 0. Сэмпл на 20 Hz −0,5 dBFS, после EQ +10,57 и преампа −10,57 остаётся −0,5 dBFS. Колено: gr = −(−0,5 + 2)²/4 = −0,5625 → выход **−1,06 dBFS**. gr < −0,1 → `limiter_hits++` → точка «Лимитер» горит 1 с.
- **Выброс от сдвига фаз** (ресерч §2.7, Roon): сэмпл после цепочки +0,8 dBFS → выше колена → gr = −(0,8 + 1) = −1,8 → выход **−1,00 dBFS**.
- **Ниже колена:** −2,5 dBFS → gr = 0 → −2,5.
- **Эквалайзер выключен:** 16 тождественных секций, chain_gain 0 → выход = вход × 0,5559, то есть ровно сегодняшний `setVolume(0,556)` (core spec, Example A, шаг 14).
- **tap не создался** (`eq_tap_create` вернул OSStatus ≠ 0): `makeItem` ставит старый `setVolume(0,556)`, в `DebugLog` уходит «eq: tap create −12780 track 3f2a…», на экране EQ — «Не применяется к текущему треку». Подставного «работающего» статуса нет.

---

## 6. Edge cases & failure modes

### 6.1 Случаи и исходы

| Случай | Конкретный исход |
|---|---|
| Трек 44,1 кГц (passthrough AAC) склеен с Opus 48 кГц | у каждого tap свой fs из `prepare`; коэффициенты считаются под него; при P2 — разные сетапы, переход между ними = `ResetState` (стык разных fs и так не бесшовный) |
| Моно-трек | `prepare` даёт 1 канал → обрабатывается только канал 0 со спецификациями L |
| fs не 44,1 и не 48 кГц (импорт mp3 32 кГц) | сетап создаётся в `prepare` (не RT), всего ≤ 8; на девятом fs → tap в режиме «только громкость», подпись «32 кГц: эквалайзер не применён» |
| `processingFormat` не float32 или перемежённый | tap пропускает звук, только громкость; `DebugLog` «eq: format …» |
| Перемотка внутри трека | `timeRange.start` ≠ ожидаемому → `ResetState`, коэффициенты прежние |
| Смена маршрута посреди трека | новый профиль через провал 15 + 15 мс; система и так прерывает звук при смене выхода |
| Пользователь тянет «Бас» 0 → +10 за 0,5 с | публикации сливаются до ≤ 60/с (≈ 30 блоков), каждый переход `smooth`; щелчков нет; преамп идёт рампой τ 10 мс |
| outputVolume ещё не откалиброван (`referenceVolume == nil`) | переключатель «Тонкомпенсация» неактивен, подпись «Сначала задай эталон: «Задать сейчас»» |
| `outputVolume` KVO не приходит, пока сессия неактивна | значение перечитывается при `activateSession` (`PlayerEngine.swift:582`) и при смене маршрута |
| Громкость поменяли во время теста | баннер «Громкость изменилась — верни на 10/16» и предупреждающий звук; ответы принимаются (выравнивание цифровое) |
| Маршрут сменился во время теста | тест прерывается: «Наушники отключились — тест прерван», данные не сохраняются |
| Приложение ушло в фон во время теста | `ABRig` на паузе; при возврате — та же проба с начала |
| Звонок во время теста | прерывание `AVAudioSession` → пауза стенда; после звонка — «Продолжить» |
| В библиотеке 1–2 трека | 3 окна берутся из разных частей имеющихся треков: начало ≥ 15 с, окна не пересекаются; короче 45 с → окна вплотную |
| Трек короче 35 с | окно 10 с от 25 % длительности |
| Поток (не в библиотеке) как отрывок | нельзя: нужен локальный файл для офлайн-рендера; в выборе отрывков потоков нет |
| Импорт файла не UTF-8 | читаем UTF-8, затем Windows-1251; не вышло → «Файл не текстовый» |
| Профиль, на который ссылается привязка, удалён | привязки переводятся на `headphones` / `car` / `flat` по виду; тост «Профиль удалён — AirPods Pro теперь «Наушники»» |
| Два устройства с одинаковым именем «AirPods» | правило 4 спрашивает подтверждение, ничего не перепривязывает молча |
| Выход — несколько AirPlay | берётся `outputs.first`; AirPlay → `flat` (правило 7) |
| Спайк S10.2 провален | `streamsUseTap = false`: поток играет как сегодня (без `AVAudioMix`); у потока на экране EQ «На поток эквалайзер не действует» |

### 6.2 Риски ресерча §7 — что с ними в v1

| № | Риск (ресерч §7) | Применимо к v1 | Мера или измерение |
|---|---|---|---|
| 1 | склейка с tap | да | S10.1 (блокирующий), запасные пути S10.8 → C1 → B (§3.7) |
| 2 | сброс состояния фильтров на стыке | да | S10.5: оценка −23,3 dBFS на синтетическом худшем случае; политика P2 при отсутствии чередований |
| 3 | задержка смены параметров | да | S10.3; A/B-тест вынесен в стенд `AVAudioEngine` и от неё не зависит |
| 4 | время жизни и утечки tap | да | S10.4; `TapReleaser` (через 1 с); счётчик `eq_live_taps()` в Debug-диагностике; проверка на устройстве: 2 ч игры, живых tap ≤ 3 |
| 5 | RT-безопасность в Swift 6 | да | всё в C (`eq_rt.c`), скан символов (§7.1), RTSan по S10.7 |
| 6 | Adaptive EQ AirPods гасит подъём баса | да, повлиять нельзя | проверка на слух на устройстве (§7.4, п. 9); тест подбирает вкус уже поверх Adaptive EQ, то есть учитывает его |
| 7 | «Адаптация наушников» / Media Assist — двойная компенсация | да | шаг 0 теста просит выключить; прочитать состояние нельзя — так и написано |
| 8 | Spatial Audio | да | шаг 0: «слушай в том режиме, в котором обычно»; профиль от режима не зависит |
| 9 | стабильность `uid` | да | правило 4 с подтверждением (Example D, граница) |
| 10 | CarPlay: микрофон, `outputVolume` | частично | RTA нет; тонкомпенсация в машине выключена; `outputVolume` в машине не используется |
| 11 | `outputVolume` ≠ SPL, квантование | да | эталон для каждого маршрута; наклон R = 48 dB проверяется V1; квантование 1/16 даёт шаг G = 0,52 × 3 = 1,56 dB |
| 12 | BS.1770 недовзвешивает низкий бас | да | известный сдвиг в пользу подъёма баса на доли dB; модель Zwicker — Later |
| 13 | огромные фильтры AutoEQ | да | C3–C6 (Example C) |
| 14 | стенд измерений ≠ ухо выше 5–6 kHz | да | ось «Верх» в тесте частично компенсирует; коррекцию выше 10 kHz не усиливаем сверх файла |
| 15 | непроверенный преамп и цели AutoEQ, лицензия, Max 2 | частично | преамп считаем сами, `Preamp:` из файла только показываем; лицензию репозитория AutoEQ проверить при копировании файлов (личное приложение); Max 2 не встраиваем |
| 16 | iOS 26 против 27 | да | API только iOS ≤ 26; TrackMixID не используется |
| 17 | шум ответов на 4+ осях | нет (2 оси) | 3 оси — вторая волна |
| R18 (новый) | тонкомпенсация + честный преамп делают шаг громкости круче | да | Example A: на 6/16 середина ниже ещё на 6,1 dB; по умолчанию выключено; подпись на экране показывает преамп |
| R19 (новый) | поток без EQ, если S10.2 провален | условно | честная подпись, библиотека не затронута |

---

## 7. Testing strategy

### 7.1 Юнит-тесты (`swift test` в `Packages/Equalizer` на Mac, без сети и звука)

**Дизайн фильтров (`eq_design`, fs 48 000):**
- LSC 105 Hz +4 Q 0,7 → `[1.00226761, −1.98246024, 0.98042839, −1.98250374, 0.98265249]` ± 1e−7;
- тот же LSC при 44 100 → `[1.00246833, −1.98090532, 0.97871607, −1.98095682, 0.98113291]`;
- PK 2400 Hz +3 Q 2 → `[1.02517884, −1.78601936, 0.85275305, −1.78601936, 0.87793189]`;
- LS1 130 Hz +6,24 → `[1.00620811, −0.98197998, 0, −0.9881881, 0]`, АЧХ: DC +6,24, Найквист 0,00 ± 0,01.

**Знаки vDSP.** Импульс через `vDSP_biquadm` (1 секция) против прямой формы `y = b0x + b1x₁ + b2x₂ − a1y₁ − a2y₂` → max \|Δ\| ≤ 1e−6. Тест фиксирует порядок и знаки `[b0 b1 b2 a1 a2]` (ресерч §3.2).

**АЧХ (профиль Example A):**
- `eq_response_db` на 20 Hz = 10,57 ± 0,01;
- 1 kHz = −0,50 ± 0,01;
- 5,6 kHz = −3,70 ± 0,01.

**Тонкомпенсация:**
- ΔL(0,625; 0,375) = 12,0, G = 6,24;
- ΔL(0,625; 0,6875) = 0;
- ΔL(0,625; 0,0625) = 24 (clamp), G = 12,48;
- таблица ISO 226:2003 (18 частот × ΔL {6, 12, 18, 24, 30}, L_ref 80) → max \|ошибка\| ≤ 0,82 dB;
- контроль формулы ISO: 40 phon на 100 Hz = 64,37 dB SPL, на 50 Hz = 77,78.

**Преамп и bypass:**
- профиль Example A → преамп −10,57 ± 0,01, ΔL_eq = +1,56 ± 0,01;
- пустой профиль → 0 и 0;
- узкий PK 2400 Hz Q 8 +6 dB: максимум 6,00 ± 0,01 ровно на 2400 Hz. Тест проверяет, что Fc PK добавлены к сетке.

**AutoEQ:**
- Example A → 6 фильтров, `declaredPreampDB −3,3`;
- Example C → LSC +7,70 и PK −8,00 ± 0,01, 1 заметка о типе LP, OFF без заметки;
- 12 фильтров → 10 с наибольшим \|g\|;
- Fc 25 000 → 20 000; Q 0,05 → 0,2; одиночный +9,5 → +8,0;
- `GraphicEQ` → ошибка с текстом из Example C.

**Лимитер (статическая кривая):**
- −2,5 → −2,5;
- −1,5 → −1,5625;
- −0,5 → −1,0625;
- +0,5 → −1,0;
- после единичного выброса gr = −1,5 dB через 600 мс ≥ −0,005 dB (6τ: −1,5 · e⁻⁶ = −0,0037).

**Кольцо параметров.** Поток-писатель публикует 100 000 блоков, все поля = номер версии; 2 потока-читателя → 0 рваных блоков, версии не убывают.

**Измерители.** Синус 60 Hz −12 dBFS → `rms_db` −15,0 ± 0,2, бас −15,0 ± 0,5, верх < −40. Синус 8 kHz → верх −15,0 ± 0,5.

**Скан символов RT.** `Tools/check-rt-symbols.sh` на `eq_rt.o`. `nm -u` не содержит `malloc`, `calloc`, `realloc`, `free`, `pthread_mutex_*`, `os_unfair_lock_*`, `dispatch_*`, `objc_msgSend`, `printf`.

**Маршруты (`RouteResolver`, чистая логика).** Таблица Example D, шаги 1–7, плюс смена uid: ожидаемые профиль, тост и изменения привязок.

**Хранилище:**
- JSON §4.1 → декод → энкод → байты совпадают (`.sortedKeys`);
- повреждённый файл → переименован, встроенные профили;
- `schemaVersion 2` → файл не перезаписан.

**Модель предпочтений:**
- после пробы 1 Example B: f̂ = (0,810; −1,435) ± 1e−3, кандидат (−4, 3), EI 0,3470 ± 1e−4 (второе место 0,3467);
- вся сессия с модельным слушателем → x* = (3, 1), контрольные согласованы;
- противоречивая проба 8 → 1 противоречие, s = 4, x* = (3, 2);
- оптимум (0, 0) → (0, 0), подтверждение пропущено;
- Монте-Карло: 120 сессий, фиксированный сид, шум N(0, 1) → доля u ≥ −0,5 не ниже **0,75** (прототип дал 0,84), хуже нейтрали ≤ 5 % (прототип 2,5 %). Последовательность ГСЧ в Swift другая, поэтому пороги взяты с запасом.

**Выравнивание.** `DiagnosticSignals.pinkNoise` 10 с → рендер A = коррекция, B = коррекция + (10, 6) → после `levelMatch` \|L_A − L_B\| ≤ 0,1 LU (`LoudnessMeter`), пик ≤ −1 dBFS.

**Окно отрывка.** Синтетический трек: 0–60 с розовый −30 dBFS, 60–70 с −10 dBFS, 70–120 с −30 → окно начинается на 60 с.

### 7.2 Замеры спайка (фаза 0)

Это S10.1–S10.8 и V1 по таблице §3.7: строки `S10.x … PASS|FAIL` и `docs/superpowers/results/s10-eq-tap.md`. Решение — по устройству.

### 7.3 Симулятор (после фазы 2)

- **Хост-тест `PlayerEngine` с фабрикой EQ.** 3 CAF-трека, нарезанные из непрерывного свипа, + профиль Example A:
  - `playerQueueIDs` и переходы как без EQ;
  - `eq_live_taps()` ≤ 3 во время игры и 0 через 3 с после `stop`.
- **UI-тест «Моё» → «Эквалайзер»:**
  - профиль с коррекцией Example A, «Верх» 0, тонкомпенсация выключена: ползунок «Бас» 0 → +4 → подпись преампа −2,85 → −4,48 дБ;
  - «Сравнить» удерживается без падений.

### 7.4 Проверки на iPhone 17 Pro (iOS 26.0, AirPods, CarPlay)

1. Альбом из 3 CAF-треков, нарезанных из одного непрерывного файла (core spec §7.3), с «Бас» +6 → стыков не слышно.
2. Прослушка потоком, «Бас» +10 → подъём слышен; перемотка работает. Если S10.2 провален — подпись «На поток эквалайзер не действует».
3. AirPods → динамик → AirPods: тост и смена профиля за ≤ 0,5 с после события; щелчков нет.
4. CarPlay: тост «Машина»; полный тест в машине на стоянке, 12 сравнений, ≤ 7 мин; результат в профиле «Машина».
5. Bluetooth-машина: «Это машина» один раз → при следующем подключении сразу «Машина».
6. Тонкомпенсация: эталон 10/16, затем 6/16 → бас слышно плотнее, подпись «Преамп −10,6 дБ · тонкомпенсация +6,2 дБ».
7. Индикатор лимитера: синус 40 Hz 0 dBFS (фикстура, gain 0) с «Бас» +10 → точка горит.
8. «Сравнить» (удерживать): громкость на слух одинаковая.
9. Полный тест для наушников на AirPods: ≤ 7 мин, результат и график сохранены. Отдельно на слух: не гасит ли Adaptive EQ подъём баса (риск 6).
10. 2 часа игры с экраном выключенным: `phys_footprint` стабилен (датчик Xcode), `eq_live_taps()` ≤ 3 (Debug-строка в Lab).
11. Экран блокировки и фон: EQ продолжает действовать.
12. V1: кривая громкости на динамике.

---

## 8. Constraints honored

| Правило | Как выполнено |
|---|---|
| «максимально продвинутый эквалайзер. Не дефолтный, а прям с продвинутыми опциями» | своё C-ядро на 16 секций RBJ, три слоя (AutoEQ, выученный вкус, тонкомпенсация), честный преамп, лимитер с индикатором, bypass той же громкости, график слоёв. Не `AVAudioUnitEQ` и не графический EQ |
| «сохранением пресетов» | профили в `equalizer.json`, атомарная запись, защита от повреждения и отката версии (§4.2) |
| «автовыставлению для режимов (наушники, cayplay)» | `RouteResolver`: `uid`, `.carAudio` → «Машина», пометка Bluetooth-машины, закрепление, тост (§3.5, Example D) |
| «тестом для подбора идеальной конфигурации» | GP + EI, 12 сравнений, выравнивание BS.1770, контроль и подтверждение; вариант для машины (§3.6, Example B) |
| «поресерчи какие есть методологии» | ресерч 2026-12-06; каждое решение ссылается на его раздел |
| Склейка без пауз не ломается (roadmap, заметка к плану 10) | блокирующий S10.1 с порогами; P2 для непрерывного состояния; запасные пути описаны |
| Громкость трека — только ослабление (core spec §3.5, заметка n3) | `item_gain_db = track.gainDB ≤ 0` без изменений; преамп ≤ 0; усиление bypass ≤ 0 |
| Честные ошибки, без заглушек (core spec §8) | отказ tap → старый `setVolume` и видимая подпись; ошибки импорта с номером строки; тест прерывается с причиной; поток без EQ подписан |
| Бесплатный Apple ID, без новых entitlement (core spec §8) | `.carAudio` читается без CarPlay-entitlement; в основном приложении нет микрофона и HealthKit (микрофон только в спайке) |
| Swift 6 strict concurrency, iOS 26.0 | RT-путь на C; `@MainActor` контроллер и движок; модели `Sendable`; API только iOS ≤ 26 |
| Пакеты проверяются `swift test` на Mac (core spec §3.1) | `Packages/Equalizer` с `CEQ`, тесты §7.1 без звука и сети |
| Спайк вне основного таргета, без столкновений с параллельной работой | `Spikes/EQTap/` — свой `project.yml`; корневой `project.yml` и `App/*` спайк не трогает |
| Стиль B, три вкладки до плана 11 | EQ доступен из «⋯» на «Сейчас играет» и из «Моё»; новой вкладки нет |
| Коммиты без строки Co-Authored-By (правило пользователя) | так и коммитим |

---

## 9. Scope & roadmap

### 9.1 Фазы плана 10

1. **Фаза 0 — спайк S10** (§3.7), ~1–1,5 дня. Блокирует фазу 2. Итог — `results/s10-eq-tap.md` и выбор P1/P2/C1/B.
2. **Фаза 1 — `Packages/Equalizer` без плеера**, параллельно с фазой 0:
   - `CEQ`: дизайн, RT-ядро, кольцо, лимитер, измерители, офлайн-рендер;
   - математика: кривая, преамп, bypass, тонкомпенсация, AutoEQ и C1–C6;
   - `EQDocument` / `EQStore`;
   - `RouteResolver`;
   - юнит-тесты §7.1 без модели предпочтений.
   
   От исхода спайка фаза не зависит: ядро то же и для варианта B.
3. **Фаза 2 — интеграция** (после S10):
   - фабрика `AudioMixFactory` в `PlayerEngine`, перенос громкости в tap, `TapReleaser`;
   - `EQController`, `RouteMonitor`, KVO громкости;
   - `EQScreen` (кроме теста), тост, пункты в «⋯» и «Моё»;
   - встроенные профили AirPods;
   - проверки §7.3 и §7.4, п. 1–3, 6–8, 10–11.
4. **Фаза 3 — тест подбора:**
   - `PreferenceModel` (+ тесты §7.1), `Stimuli`, `ABRig`, `TestSession`, `EQTestFlow`;
   - вариант для машины;
   - проверки §7.4, п. 4, 5, 9.
5. **Фаза 4 — на устройстве:** полный чек-лист §7.4, правки, запись итогов.

### 9.2 Вторая волна (не v1) — куда подключается

| Функция | Точка подключения, заложенная в v1 |
|---|---|
| Расширенный тест на 3 оси | `Taste.midDB: Double?` (декодируется из v1 как nil = 0); 1 из 3 свободных секций — PK 1,5 kHz Q 0,7 ±4; `PreferenceModel` работает с x ∈ ℝᵈ, меняется только конфигурация осей (сетка 17 × 13 × 9 = 1989); пороги противоречия те же |
| Баланс L/R и разный EQ по каналам | `eq_publish` уже принимает `specs[2][16]`; баланс — тождественная секция с gain по каналу (PK с Q → 0 эквивалентна скаляру) или поле `channel_gain_db[2]` в блоке; `Correction.filtersR: [FilterSpec]?` |
| Ручной PEQ-редактор | **сделан (§11.5)** как графический 10-полосный с «Расширенно»: `EQProfile.manual: ManualEQ?`; `EQ_MAX_SECTIONS` 16 → 32 (vDSP_biquadm числом секций не ограничен; стоимость линейная) |
| Аудиограмма HealthKit | отдельная подсказка на экране EQ; capability HealthKit в `project.yml` (доступна Personal Team); движок не меняется |
| Экспорт и импорт | `EQProfile` уже Codable; экспорт коррекции — запись `ParametricEQ.txt` из `[FilterSpec]` той же грамматикой §4.3 |
| AutoEQ по режиму ANC / Transparency | `Correction.variants: [String: CorrectionSource]` + ручной выбор режима в строке устройства; движок не меняется |
| Тёплый старт теста | `TestRecord.trials` пишется уже в v1; новый тест засевает GP прошлыми пробами |

Later и «Не делать» — в §2. План 11 использует §3.10 и переносит `EQScreen` в «Настройки».

---

## 10. Open questions

1. **Если спайк провалится и «одна композиция» (S10.8) тоже не пройдёт:** идти в вариант B (плеер на `AVAudioEngine`, это отдельная переработка спеки и большой план) или выпустить EQ без гарантии склейки? Рекомендация — вариант B: склейка — явное требование дорожной карты. Решать только по итогам S10.
2. **Если tap не заработает на потоке (S10.2):** допустимо ли, что прослушка потоком идёт без эквалайзера, а скачанные треки — с ним? Рекомендация — да. Альтернатива — свой стриминг в варианте B, но это несоразмерная цена.

---

## 11. Решения после ревью ветки (правки плана 10, 2026-12-06)

Источник: `.superpowers/sdd/p10-final-review.md` (I1, M1–M18) и жалоба пользователя «Эквалайзер в машине делает тише сильно по умолчанию». Отчёт с замерами: `.superpowers/sdd/p10-fixes-report.md`.

### 11.1 Переключение эквалайзера и потоки (I1, M10, M11)

- `wantsTap = enabled && профиль ≠ «Без обработки»`. Фабрика микса не спрашивается и дорожки не грузятся, когда tap не нужен (`PlayerEngine(wantsAudioMix:)`).
- Смена `wantsTap` → `PlayerEngine.reloadAudioMix()`:
  - сохранённый трек пересобирается с той же позиции, на паузе аудиосессия не активируется (M9);
  - **поток (googlevideo) не пересобирается никогда**: повторный запрос мог бы упасть на протухшей ссылке, а старт потока с tap медленнее на ≈ 0,6 с;
  - у потока tap есть → им управляет публикация: выключили — блок `EQ_PARAMS_BYPASS` (провал, затем тождество бит-в-бит без лимитера), включили — кривая;
  - у потока tap нет → эквалайзер подключится со следующего элемента, тост «Эквалайзер включится со следующего трека». Результат `AudioMixReload.streamKept(hasMix: false)`.
- Статус под переключателем обновляется таймером 10 Гц: «Эквалайзер к звуку не подключился», если `applied_version` не догнал `published_version` за 1 с при игре.

```mermaid
flowchart TD
    T["wantsTap сменился"] --> R{"текущий элемент"}
    R -->|"сохранённый трек"| RB["пересборка с позиции<br/>(на паузе — без activateSession)"]
    R -->|"поток с tap"| BP["публикация: bypass или кривая<br/>элемент не трогаем"]
    R -->|"поток без tap"| NX["тост «включится со следующего трека»<br/>следующий элемент — с tap"]
    R -->|"ничего не играет"| ID["idle"]
```

### 11.2 Авто-громкость вместо честного преампа (баг «в машине тише»)

**Причина (замер, фикстуры aac/flac/opus 10 с, I ≈ −12,5 LUFS, пик ≈ −6 dBFS):** преамп −max(0, подъём) действовал на весь трек. «Машина» после теста (+9/−2) звучала на **−8,61 LU** тише, чем без эквалайзера; +12/+2 — на −11,34 LU; «AirPods Pro 2» с коррекцией — −4,38 LU. Ровные профили — 0,00 LU (не причина), тонкомпенсация в CarPlay и так не считалась, громкость трека не двоится, лимитер на фикстурах — 0 % сэмплов.

**Решение (`CEQ/eq_auto.c`, блок с флагом `EQ_PARAMS_AUTO_GAIN`):**
- tap меряет K-взвешенную (BS.1770, формулы под любую fs) энергию входа и выхода каскада блоками по 100 мс с гейтом −70 LUFS с начала элемента; цель = 10·log10(Σвход / Σвыход) — громкость как без эквалайзера;
- до замера — оценка по розовому шуму (−ΔL кривой) весом 2 блока; первые 20 блоков усиление догоняет цель с τ 0,1 с, дальше τ 0,5 с;
- границы: `lo = −подъём − 0,5`, `hi = min(H + 6 − подъём, min(H, 6))`, где `H = −1 − (peak_db + gain_db)` — запас трека по пику до −1 dBFS; 6 дБ — бюджет лимитера. У потока пик неизвестен (`H = NaN`) → `hi = min(6 − подъём, 0)`: частичный преамп;
- смена кривой переносит замеренное смещение на новую оценку; на дне провала и у свежего потока — сразу цель;
- «Сравнить», bypass, тест — блоки без авто-громкости (усиление ровно 1).
- Тонкомпенсация не считается ни в CarPlay, ни в Bluetooth-машине («Это машина» у привязки или профиль «Машина»): громкость машины приложению не видна. Громкость телефона в машине на звук эквалайзера не влияет.

**Пример (фикстура aac: I −12,6 LUFS, пик −6,0 dBFS, gain_db −1,4 → H = −1 − (−6,0 − 1,4) = 6,4 дБ; «Машина» +9/−2, подъём 8,98 дБ):**

| Шаг | Значение |
|---|---|
| границы | lo = −8,98 − 0,5 = −9,48; hi = min(6,4 + 6 − 8,98, min(6,4, 6)) = min(3,42; 6) = **+3,42 дБ** |
| замер tap | цель −0,38 дБ — внутри границ |
| итог EQ-вкл − EQ-выкл | **−0,06 LU** (было −8,61 LU с преампом −8,98) |
| тот же трек потоком (H неизвестен) | hi = min(6 − 8,98, 0) = −2,98 → −2,61 LU (частичный преамп) |

Подпись на экране: «Громкость как без эквалайзера · тонкомпенсация +6,2 дБ (громкость 6/16)».

### 11.3 Первый запуск (M17)

- Файла нет → `enabled = false` (`EQConstants.enabledOnFirstRun`), `EQDocument.init(enabled:)` по умолчанию берёт ту же константу. Причина — пауза ≈ 0,4 с на стыке у элемента с tap; план 10b (`AVAudioEngine`) пересмотрит.
- `enabledByUser: Bool?` — nil, пока пользователь сам не тронул переключатель (10b сможет включить по умолчанию только тем, кто не выбирал).
- Правка вкуса, тонкомпенсации или ручных полос при выключенном — подпись «Эквалайзер выключен — изменения не слышны» с кнопкой «Включить».
- Итог теста и выбор коррекции AutoEQ включают эквалайзер (тост «Эквалайзер включён»).

### 11.4 Прочее из ревью

- Тест подбора: прерывание аудиосессии (звонок без ухода в фон) — пауза, ответы не принимаются, «Продолжить» — та же проба с начала. Сбой запуска стенда не оставляет узел на движке и не теряет `eq_ab_state`.
- «Сравнить» отпускается при уходе с экрана и в фоне.
- Нечитаемый `equalizer.json` не перезаписывается (§4.2); ошибка записи видна.

### 11.5 Ручной эквалайзер (часть 2)

- **Полосы:** 10 по октавам ISO 266 — 31,5 · 63 · 125 · 250 · 500 · 1000 · 2000 · 4000 · 8000 · 16 000 Hz, подписи «31» … «1к» … «16к»; усиление ±12 dB шагом 0,5.
- **Вид:** внутренние — пики RBJ, Q 1,41 (ширина ≈ 1 октава). Крайние — полки: низкая на «31», высокая на «16к».
- **Отступление от «полка на 31 и 16к»:** угол полки по умолчанию сдвинут на ½ октавы внутрь — 44,5 Hz и 11,3 kHz. У угла RBJ-полка даёт половину усиления: на «31» при +6 звучало бы +3,0 dB, со сдвигом — +4,76 (79 %); на «16к» — +3,0 против +5,54 (92 %). Подъём всех полос на +6 на краях ровнее: 31,5 Hz +6,2 вместо +4,4; 16 kHz +6,1 вместо +3,5.
- **«Расширенно»:** частота выбранной полосы ±½ октавы (у полок — угол: 31,5…63 Hz и 8…16 kHz), Q пиков 0,3…8, Q полок 0,3…1,41 (выше — горб у угла, а не крутизна).
- **Место в цепочке:** слоты 13…22, после коррекции AutoEQ и до авто-громкости. Подъём (граница авто-громкости) и оценка до замера считаются по всем слоям вместе: ручные полосы складываются со вкусом и тонкомпенсацией. Полоса с 0 dB — тождественная секция.
- **Хранение:** `EQProfile.manual: ManualEQ?` — `{"bands": [{"gainDB": 3}, {"gainDB": -1.5, "freqHz": 70, "q": 2}, …]}`; нет поля — ровно (старые файлы читаются без миграции), полос меньше 10 — недостающие ровные; значения из файла режутся при сборке цепочки. «Сбросить» — `manual = nil`, переход провалом.
- **Экран:** раздел «Ручная настройка» под «Вкусом» — 10 строк «подпись · ползунок · значение», переключатель «Расширенно» (выбор полосы, «Частота»/«Угол полки», «Добротность»), «Сбросить» с подтверждением, где названо имя профиля. На графике — слой «Ручная», если полосы трогали. VoiceOver: «125 герц», значение «плюс 3 децибела», жест вверх/вниз — ±0,5 dB.

**Пример (профиль Example A + ручные «1к» +6 и «31» +3):** слот 18 = PK 1000 Hz +6 Q 1,41; слот 13 = LSC 44,5 Hz +3 Q 0,71; остальные ручные слоты — тождество. График «Итог» на 1 kHz = прежний итог + отклик ручного слоя на 1 kHz; подъём кривой растёт, авто-громкость держит громкость как без эквалайзера.

```mermaid
flowchart LR
    IN["вход × громкость трека"] --> T["вкус<br/>слоты 0–1"] --> L["тонкомпенсация<br/>слот 2"] --> C["коррекция AutoEQ<br/>слоты 3–12"] --> M["ручные полосы<br/>слоты 13–22"]:::new --> A["авто-громкость<br/>(подъём всех слоёв)"] --> LIM["лимитер −1 dBFS"] --> OUT["выход"]
    classDef new fill:#dff5e1,stroke:#2e7d32
```

### 11.6 Свои профили (часть 3)

- **Профиль** = вкус + ручные полосы (с частотами и Q «Расширенно») + выбор коррекции AutoEQ + тонкомпенсация вкл/выкл. Формат `equalizer.json` не меняется: новых полей нет, старые файлы читаются и правятся.
- **«Новый профиль»** (экран эквалайзера): название (пустое — «Мой профиль»; занятое — с номером: «Мой профиль 2», без учёта регистра), «Начать с»: «Копия текущего» или «Ровный», «Выбирать»: «Для этого выхода» (привязка выхода — включается сам при подключении) или «Вручную» (закрепление до отключения, выход помнит прежний). Копия «Без обработки» и «Ровный» получают вид по выходу (наушники, машина, иначе — колонка), чтобы профиль правился.
- **Несколько профилей на выход:** выход помнит последний выбранный (привязка `RouteBinding.profileID`); правило 2 автовыбора берёт запомненный.
- **Быстрый выбор:** список «Профиль» вверху экрана эквалайзера и «⋯ → Эквалайзер: <профиль>» на «Сейчас играет» (подменю: профили и «Настроить…»).
- **Действия:** свой — переименовать (имя без повторов), дублировать («Ночь» → «Ночь 2», копия становится профилем выхода), удалить с подтверждением «Удалить профиль «Ночь»?». Встроенный — дублировать и «Сбросить» к исходному (не переименовывается, не удаляется). «Без обработки» не дублируется.
- **Удаление активного:** привязки на него → встроенный по виду выхода («Наушники», «Машина», «Без обработки»), тост; закреплённый «вручную» → запомненный профиль выхода.
- **Запись:** сразу и целиком (`.atomic`), как прочие явные действия.

**Пример.** AirPods с профилем «AirPods Pro 2» (+3/+1, коррекция Pro 2). «Новый профиль» → «AirPods улица», «Копия текущего», «Для этого выхода» → привязка AirPods = `p-…` нового профиля, вкус +3/+1 и коррекция те же, тост «Профиль «AirPods улица» создан». Динамик → «Без обработки» (правило 6). «Новый профиль» → «Динамик громче», «Ровный», «Для этого выхода» → вид «колонка», у динамика появилась привязка. Снова AirPods → «AirPods улица»; снова динамик → «Динамик громче».
