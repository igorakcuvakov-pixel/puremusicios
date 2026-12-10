# Пластинка — миксапы (экспериментальная функция) — Design Spec

**Goal:** экран «Миксапы», где из треков библиотеки склеивается новый трек. Что для этого нужно:
- многодорожечная шкала времени: куски идут друг за другом с переходами (мегамикс) или лежат слоями (вокал одного трека поверх инструментала другого);
- куски можно двигать, обрезать, растягивать по темпу и сдвигать по тону;
- на устройстве трек делится на стемы: вокал, ударные, бас, остальное;
- умная помощь:
  - оценка «сочетаемости»;
  - «Подобрать»;
  - выравнивание по сильным долям;
  - авто-темп и авто-тон в безопасных пределах;
  - подсказки переходов;
- результат сохраняется в библиотеку новым треком.

**Status:** draft (экспериментальная функция, за флагом)
**From:**
- запрос пользователя 2026-12-06 (дословно в §1);
- три ответа пользователя на вопросы о дизайне (§1);
- решения пользователя 2026-12-06 по загрузкам, растягивателю и шлюзам спайков (§10.1);
- ресерч 2026-12-06 — сводка со ссылками в §1.2, все решения ниже ссылаются на неё;
- дорожная карта: [`../plans/2026-12-05-plastinka-00-roadmap.md`](../plans/2026-12-05-plastinka-00-roadmap.md) (планы 10b, 11, 12);
- план 16 (пишется): [`../plans/2026-12-06-plastinka-16-playlists.md`](../plans/2026-12-06-plastinka-16-playlists.md) — плейлисты, «Мне нравится», корень «Моё» списком экранов, миграция v3;
- движок 10b: [`../plans/2026-12-06-plastinka-10b-engine-player.md`](../plans/2026-12-06-plastinka-10b-engine-player.md);
- ядро: [`2026-12-05-plastinka-core-design.md`](2026-12-05-plastinka-core-design.md);
- эквалайзер: [`2026-12-06-plastinka-equalizer-design.md`](2026-12-06-plastinka-equalizer-design.md).

Строки `file:line` указаны по коммиту `6fbfd5b` (ветка `zachem`). Файлы плеера и эквалайзера меняет план 10b, а `App/*` — параллельные задачи. Поэтому при написании плана номера строк нужно сверить. Файлы движка 10b (`LocalEngine.swift`, `PLRenderUnit`, `pl_render.c`, `EQNode`) появятся только после 10b; их пути взяты из карты файлов плана 10b.

---

## 1. Problem & context

**Запрос пользователя:**

> «Нужна еще экспериментальная функция и экран миксапов. Хочу чтобы я мог "склеить" новый трек из тех что есть в библиотеке, двигать их куски, и помощь в матчинге кусков умную и переходам»

**Ответы пользователя на вопросы о дизайне:**
1. **И цепочка, и слои.** Многодорожечная шкала: куски идут друг за другом с переходами (DJ-мегамикс) или перекрываются (бит одного трека под мелодией другого). Умная помощь подгоняет темп и тональность и привязывает куски к сетке долей.
2. **Разделение на вокал и музыку — уже в v1.** Разделение на устройстве, чтобы класть вокал одной песни на инструментал другой. Пользователь принимает, что так дольше и рискованнее.
3. **Делать после нового движка.** Миксапы идут после плана 10b (`AVAudioEngine` для сохранённых треков).

### 1.1 Что есть сейчас

- **Упаковка декодирует весь трек.** `Packer.pack` (`Packages/Packer/Sources/Packer/Packer.swift:42`) отдаёт PCM 48 кГц float32 в `LoudnessMeter`. В ветке encode это колбэк `OpusEncoder.encode … { meter.feed($0) }` (`Packer.swift:97`). В ветках remux и passthrough — отдельный проход `PCM48.forEachChunk` в `finish` (`Packer.swift:122`). Это единственный готовый проход по звуку, и анализ подвешивается к нему же: дорожная карта прямо предлагает это для плана 11 («`Packer` и так декодирует звук ради громкости»).
- **Схема БД:** миграции v1 и v2 (`Packages/Library/Sources/Library/Database.swift:7–17`). Таблицы `playlist` и `playlist_item` есть с v1 (`Database.swift:52–54`). Плейлисты, «Мне нравится» и их экраны строит **план 16**; его миграция **v3** добавляет `track.artists`, `track_pending` и индексы, а перед миграцией делает копию базы `Documents/Backup/pre-migration-<v>.sqlite`. План 09 (переезд из Яндекса) только импортирует в эти плейлисты. План 13 (тексты песен) добавляет миграцию **v4**: `track_lyrics` и `lyrics_fts`. Анализа (темп, доли, тональность) в схеме нет.
- **Треки в библиотеку попадают одной дверью:** `LibraryStore.commitVersion` (`Packages/Library/Sources/Library/LibraryStore.swift:22`), одна транзакция. Паспорт трека описывает источник `Provider` (`Packages/Core/Sources/Core/SourceInfo.swift:3–6`): youtube, bandcamp, archive, jamendo, import. Случая «сделано в приложении» нет.
- **Звуковой движок (после 10b):** `AVAudioPlayerNode → PLRenderUnit (AUv3, C-рендер pl_render) → mainMixerNode` на очереди актора `LocalEngine`. Подача только через `scheduleBuffer`: у `scheduleFile`/`scheduleSegment` утечка ≈ 174 КБ на файл. Якорь берётся из `pl_position.node_time`, перед перемоткой нужно 160 мс предкрутки, при смене формата узлы переподключаются (10b, «Решения» 3–6). RT-путь на C проверяет `Tools/check-rt-symbols.sh`.
- **C-ядро эквалайзера** (`Packages/Equalizer/Sources/CEQ/include/ceq.h`):
  - виды фильтров только `PK/LSC/HSC/LS1` (`ceq.h:22`);
  - `eq_design` (`:69`), `eq_render_offline` (`:73`), `eq_stream_*` (`:77–85`);
  - лимитер −1 dBFS с коленом 2 dB.
  
  Срезов ВЧ и НЧ (HP/LP) нет.
- **Хранение:** Opus в CAF, ступень «Прозрачно» = 128 kbps. 240 с занимают 3 840 000 Б полезной нагрузки и ≈ 25 000 Б служебной (`pakt` 2 Б на пакет 20 мс плюс заголовки), см. core spec §4.2 и Example A.
- **Навигация:** четыре вкладки (`App/RootView.swift:12–15`). Сейчас «Моё» — сегменты «Альбомы | Треки» (`Packages/Presentation/Sources/Presentation/MineModel.swift:7–18`, `App/Mine/MineView.swift:17–31`). **План 16 убирает сегменты:** корень «Моё» становится списком строк, каждая открывает свой экран в стеке «Моё» — «Мне нравится», «Плейлисты», «Альбомы», «Треки», ниже «Недавно добавленные» (`MineRow` вместо `MineSection`, `Route.mine(MineRow)`). В «Настройках» каждая секция живёт в своём файле и объявляет свои `SettingsKey` (`App/Settings/SettingsView.swift:3–13`).
- **Фон:** `UIBackgroundModes = [audio]` (`project.yml:85`), фоновой обработки (`processing`) нет. Телефон — iPhone 17 Pro на iOS 26.0, подпись бесплатным Apple ID.

### 1.2 Ресерч (сводка; ссылки — источники решений)

**R1. Разделение на стемы на устройстве.**

| Модель | Стемы | Качество, SDR вокала | Размер, память | Core ML на iPhone | Лицензия код / веса |
|---|---|---|---|---|---|
| **HTDemucs v4 `htdemucs`** | 4 (вокал, ударные, бас, остальное) за один проход | 9,19 dB на MUSDB18-HQ test, медиана [demucs-onnx]; среднее по 4 стемам на Multisong 9,16 [sound-mod] | 42 M параметров; FP32 ≈ 168–182 МБ (zip 75 МБ); пик RAM ≈ 1 ГБ [HF-mlboy] | FP32 на GPU: 4-минутная песня разделяется «меньше чем за минуту». FP16 даёт шум ниже 200 Гц, и стемы перестают складываться в микс. На ANE модель нестабильна [reddit-htd, dexxdean] | MIT / MIT |
| Mel-Band RoFormer (Kim) | 1 (вокал) | 10,98 dB на Multisong — лучший вокал с открытой лицензией [sound-mod] | 228 M; Core ML FP16 490 МБ [TrevorJS] | скорость и память на iPhone неизвестны | MIT / MIT |
| BS-RoFormer viperx `ep_317`, BS-RoFormer-SW | 2 / 6 | 10,87 / 12,19 (среднее) | 170 M+ | — | у весов нет лицензии или она «unknown» [sound-mod] — **нельзя** |
| Open-Unmix `umxhq` / `umxl` | 4 | 6,25 / 7,21 [umx] | малые | — | код MIT; веса `umxl` — CC BY-NC-SA 4.0 |
| Spleeter | 2 / 4 | 6,9 dB [demucs-onnx] | малые | есть порты на iOS (Stemify) | MIT / MIT |
| Apple | — | — | — | Публичного API разделения нет. Music Understanding (iOS 27) отдаёт ритм, тональность, громкость, темп событий, структуру и **интервалы активности** инструментов, но не стемы [MU-doc] | — |

**Решение пользователя (§10.1, решения 1 и 3):** HTDemucs берётся только как официальный чекпоинт Meta и конвертируется своим скриптом (§3.4). Готовая Core ML-сборка [HF-mlboy] и Mel-Band RoFormer не скачиваются; их цифры выше — только ориентир.

Ограничения фона на iPhone:
- **GPU в фоне запрещён:** `Insufficient Permission (to submit GPU work from background)`. `BGContinuedProcessingTask` с `.gpu` на iPhone не поддерживается: `supportedResources.contains(.gpu) == false` [forum-797538, appdelegate].
- **ANE в фоне** требует entitlement Background Inference [ent-inference].
- **CPU в фоне** работает в 12–21 раз медленнее (continued processing). Но пока приложение **само играет или пишет звук**, CPU работает почти как на переднем плане: 7,3 с против 8,4 с [linernotes].

**R2. Доли, темп, тональность.**

| Путь | Что даёт | Цена | Ограничения |
|---|---|---|---|
| **Свой DSP** (C + vDSP) | <ul><li>огибающая атак (спектральный поток)</li><li>темп: автокорреляция + лог-гауссов приор у 120 BPM</li><li>доли: DP Эллиса [ellis07]</li><li>сильная доля: эвристика</li><li>тональность: хрома + 24 профиля Krumhansl/Temperley</li></ul> | < 1 с на трек (оценка), 0 МБ модели, iOS 26 | Ошибки октавы темпа. Тональность по шаблонам: 61 MIREX на FMAKv2 против 74 у KeyCNN [key-2611] |
| Music Understanding (iOS 27+) | доли, такты, BPM, тональность по участкам, секции/фразы, активность инструментов, громкость BS.1770 [MU-doc, wwdc26-253] | 5,5 с и ≈ 295 МБ на 4:15 на iPhone 17 Pro [kou] | <ul><li>Уверенности нет: даже в тишине находит 40 долей.</li><li>Повторный анализ сдвигает доли на 20–24 мс.</li><li>Бывает половинный темп.</li></ul>Значит: анализировать один раз и сохранять, дать кнопки ×2/÷2 [kou] |
| Beat This! `small0` | доли и сильные доли, без DBN | 8,1 МБ (`final0` — 78 МБ) [beat-this] | Без DBN сетка «дрожит» [replicate]. Код и веса — MIT (данные обучения разнородны) |

Beat This! не скачивается: разрешён только чекпоинт Meta (§10.1, решение 1). Доли и тональность — только свой DSP.

**R3. Растяжение и сдвиг тона.**

| Библиотека | Лицензия | Качество | Вывод |
|---|---|---|---|
| Signalsmith Stretch | MIT, header-only C++11 [ss-site] | Время и тон меняются в одном спектральном шаге, форманты сохраняются. Рабочий диапазон 0,75–1,5× по времени; по мнению сообщества, на уровне Rubber Band R3 [ss-deep, magda] | **не скачивается** — решение пользователя (§10.1, решение 1); вернуть можно только с его согласия через шов `TimeStretcher` |
| **`AVAudioUnitTimePitch`** | системная | фазовый вокодер: rate 1/32–32, тон −2400…+2400 цент, overlap 3–32 (по умолчанию 8). При rate > 1 «дребезг» даже на overlap 32 [apple-overlap, forum-769240]. Форманты при сдвиге тона не сохраняет | **выбор** — решение пользователя (§10.1, решение 2); пределы проверяет S-M3 |
| Rubber Band | GPL / коммерческая [tpbench] | высокое | **нельзя** |
| Bungee | MPL-2.0 [bungee] | хорошее | возможно, но копилефт на уровне файлов |
| SoundTouch | LGPL | слабое [magda] | нет |

Правила DJ-практики:
- +6 % темпа без keylock ≈ +1 полутон; +8 % ≈ +1,33 полутона [kuartz];
- сдвигать тон лучше на 1–2 полутона — дальше голос звучит неестественно [kuartz];
- шаг по колесу Camelot: +1 полутон = +7 по номеру [kuartz];
- мэшап-сервисы считают «пригодным» расхождение темпа до ~16 % [zeltor];
- Mixed In Key ставит мастер-темп посередине: 105 и 87 BPM → 95 [mik].

**R4. Прецеденты UX и умной помощи.**
- **djay Pro AI:**
  - Neural Mix — стемы в реальном времени, «перенос вокала и ритма между песнями» [algoriddim-nm, vb-2020];
  - переходы Automix: Fade, Filter, EQ, Echo, Dissolve, Neural Mix; длина в тактах или секундах; режим «Sync + Tempo Blend» [algoriddim-automix, riff].
- **Mixed In Key Mashup:** совместимость 0–100 к стартовому треку, сортировка по ней, общий мастер-темп проекта [mik].
- **Rave.DJ:** вставил ссылки — получил мэшап; контроля над стыковкой почти нет [zeltor].
- **AutoMashUpper** (Davies et al., ISMIR 2013 / TASLP 2014):
  - сочетаемость = гармоническое сходство пофразовых хромаграмм по долям в допустимом диапазоне сдвигов тона и темпа + ритмическое сходство + спектральный баланс;
  - затем растяжение, сдвиг тона и выравнивание громкости [amu-ismir, amu-taslp].
- **Ableton Live** (warp-маркеры, прибивают доли записи к сетке), **Serato Stems**, **GarageBand/Logic** (разделение и сетка тактов) — общеизвестные приёмы. От них берём:
  - выравнивание по маркерам на каждом такте;
  - стемы как источник клипа;
  - линейку тактов.
- **Кривые переходов** [riff]:
  - равная мощность `cos/sin(πx/2)` — для некоррелированных сигналов;
  - низы двух треков не смешиваются никогда: бас передаётся на одной сильной доле за 1 долю (bass swap);
  - середина и верх кроссфейдятся с равной мощностью.

Ссылки:
- [demucs-onnx] https://stemsplit.github.io/demucs-onnx/comparison
- [sound-mod] https://github.com/federbenjamin/sound-mod/blob/main/docs/research/separation-models-2026.md
- [HF-mlboy] https://huggingface.co/mlboydaisuke/HTDemucs-CoreML
- [reddit-htd] https://reddit.com/r/iOSProgramming/comments/1xihd8z/what_i_learned_running_htdemucs_ai_stem
- [dexxdean] https://github.com/dexxdean/htdemucs-coreml
- [john-rocky] https://github.com/john-rocky/CoreML-Models/blob/master/conversion_scripts/convert_htdemucs.py
- [TrevorJS] https://huggingface.co/TrevorJS/MelBandRoformer-Vocal-CoreML
- [Kim] https://huggingface.co/KimberleyJSN/melbandroformer
- [umx] https://github.com/sigsep/open-unmix-pytorch/commit/b5e590d4bf1993ddaf206eb904da6a0a11ec2cba
- [MU-doc] https://developer.apple.com/documentation/musicunderstanding
- [wwdc26-253] https://developer.apple.com/videos/play/wwdc2026/253
- [kou] https://en.kou-works.jp/blog/music-understanding-beats-in-silence
- [forum-797538] https://developer.apple.com/forums/thread/797538
- [appdelegate] https://appdelegate.co/blog/os-revokes-gpu-ios26
- [ent-inference] https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.background-tasks.continued-processing.inference
- [bg-doc] https://developer.apple.com/documentation/backgroundtasks/performing-long-running-tasks-on-ios-and-ipados
- [linernotes] https://linernotes.aves.ltd/en/blog/background-neural-engine
- [beat-this] https://github.com/CPJKU/beat_this
- [replicate] https://dev.to/aimodels-fyi/a-beginners-guide-to-the-beatthis-model-by-xavriley-on-replicate-4g44
- [ellis07] http://labrosa.org/~dpwe/pubs/Ellis07-beattrack.pdf
- [key-2611] https://arxiv.org/pdf/2611.02408
- [ss-site] https://signalsmith-audio.com/code/stretch
- [ss-deep] https://practicesession.app/blog/signalsmith-stretch-deep-dive
- [magda] https://github.com/Conceptual-Machines/magda-core/issues/1590
- [tpbench] https://github.com/syshlted/timepitch-bench
- [bungee] https://github.com/bungee-audio-stretch
- [apple-overlap] https://developer.apple.com/documentation/avfoundation/avaudiounittimepitch/1388238-overlap
- [forum-769240] https://developer.apple.com/forums/thread/769240
- [kuartz] https://kuartz.app/learn/tempo-pitch-calculator
- [zeltor] https://zeltorlabs.com/mashup-maker
- [mik] https://mashup.mixedinkey.com/how-to-make-mashups/create-epic-mashups
- [algoriddim-nm] https://algoriddim.com/neural-mix
- [vb-2020] https://venturebeat.com/2020/06/18/algoriddims-djay-pro-ai-can-transfer-vocals-and-rhythms-between-songs
- [algoriddim-automix] https://help.algoriddim.com/user-manual/djay-android/settings/automix
- [riff] https://github.com/leovaldez2k22/riff/blob/main/docs/automix-engine-report-2026-10-28.md
- [amu-ismir] https://staff.aist.go.jp/m.goto/PAPER/ISMIR2013davies.pdf
- [amu-taslp] https://doi.org/10.1109/taslp.2014.2347135
- [musdb-hq] https://zenodo.org/records/3338373
- [musdb-7s] https://zenodo.org/record/3270814

---

## 2. Goals / Non-goals

**Goals** (каждый проверяем, номера используются в §7):

- **G1 Анализ один раз, общий для планов 11, 12 и миксапов.**
  - Свой детерминированный DSP (`Packages/Analysis`) подвешен к проходу громкости в `Packer` и выдаёт:
    - темп с уверенностью;
    - сетку долей и сильных долей (размер 4/4 или 3/4);
    - тональность с уверенностью;
    - огибающую энергии в 3 полосах (50 Гц);
    - хрому и атаки по долям.
  - Результат хранится в новой таблице `track_analysis` (миграция v5 после v4 плана 13, только добавляет; §4.1) и привязан к `file_version`.
  - Старые треки анализируются фоновой задачей.
  - Правки пользователя (×2, ÷2, сдвиг сильной доли) хранятся и переживают повторный анализ.
- **G2 Стемы на устройстве.**
  - HTDemucs v4: 4 стема за один проход, FP32, Core ML `.cpuAndGPU` на переднем плане.
  - Модель — своя конвертация официального чекпоинта Meta (§3.4); в приложение попадает кнопкой «Скачать модель» с проверкой SHA-256.
  - Нарезка как в `apply_model`: кусок 343 980 сэмплов (7,8 с), перекрытие 0,25, треугольные веса.
  - Чекпоинт после каждого куска.
  - Фон: под нашу музыку — CPU; без музыки — пауза.
  - Перегрев: пауза.
  - Хранение: Opus 128 в CAF, 4 × 3 865 000 Б на 4 минуты (15,46 МБ). Кэш LRU с лимитом 2 ГБ, стемы из проектов закреплены.
- **G3 Проект.**
  - Версионированный JSON `Documents/Mashups/<id>.json`.
  - Внутри: дорожки → клипы (источник: трек или набор стемов; in/out; позиция в долях; громкость; фейды; растяжение и выравнивание; тон; срезы НЧ/ВЧ) + переходы + карта темпа (ступени на тактах) + мастер.
  - Undo/redo — снимками (200 шагов), автосохранение атомарное.
- **G4 Сетка и прилипание.**
  - Линейка «такт.доля».
  - Прилипание к такту, доле или 1/16, либо выключено.
  - К сетке прилипает **якорь клипа** (его сильная доля), а не начало клипа.
  - Выравнивание «по тактам»: warp-маркеры на каждой сильной доле источника.
- **G5 Умная помощь.**
  - Сочетаемость 0–100 (тон, темп, ритм, спектральный баланс; ролевая).
  - «Подобрать»: топ-10 из библиотеки с лучшей фразой из 8 тактов.
  - Авто-темп в пределах ±8 % на клип: общий темп — среднее геометрическое, округлённое до 0,5 BPM.
  - Авто-тон в пределах ±3 полутонов (±2, если S-M3.2 не пропустит ±3 на слух).
  - Авто-баланс громкости.
  - Советчик переходов: длина в долях, вид, причина.
- **G6 Переходы.**
  - Срез на сильной доле.
  - Кроссфейд с равной мощностью.
  - Обмен баса: LR4 на 150 Гц, бас передаётся за 1 долю на средней сильной доле окна.
  - Фильтр: ФНЧ уходящего 20 кГц → 300 Гц, ФВЧ входящего 300 → 20 Гц, Q 0,9.
  - Эхо: задержка 1 доля, обратная связь 0,55, ФВЧ 200 Гц в петле, хвост 8 долей.
- **G7 Превью на движке 10b.**
  - По `AVAudioPlayerNode` на дорожку (≤ 6) + общий якорь → `AVAudioMixerNode` → `PLRenderUnit` с `mx_master_process` (лимитер −1 dBFS) → эквалайзер слушателя → выход.
  - Клиповая обработка заранее, в фоновом потоке очереди движка; запас 341 мс.
  - Громкость, mute и solo дорожки применяются мгновенно.
- **G8 Рендер.**
  - Тот же граф в `enableManualRenderingMode(.offline)`, без эквалайзера слушателя.
  - Далее: float32 48 кГц → `Packer.pack` (PCM без потерь → `.encode(128)`) → `commitVersion`.
  - Итог — новый трек: исполнитель «Миксап», без альбома; он кладётся в обычный плейлист «Мои миксапы» плана 16; коллаж-обложка, источники в `mashup_source`, сетка из проекта.
- **G9 Экран.**
  - Флаг «Экспериментальные функции» в «Настройках» → строка «Миксапы» в корневом списке «Моё» (плана 16).
  - Список проектов.
  - Редактор: линейка, дорожки, клипы с волной, щипок, перетаскивание, обрезка, прилипание.
  - Инспектор клипа, шторка «Подобрать», выбор перехода.
  - Доступность.
- **G10 Честные отказы.** Ни одного «приблизительного» результата под видом настоящего:
  - нет стемов — нет «вокала»;
  - нет долей — нет сетки для этого клипа;
  - каждая ошибка — русской фразой с причиной и действием.
- **G11 Спайки до кода** (§3.9). Без PASS соответствующая часть не строится.
  - S-M1 — разделение: время, память, точность своей конвертации (Core ML против PyTorch ≥ 60 dB SNR), слух пользователя, фон, чекпоинт, нагрев.
  - S-M2 — анализ: стоимость при упаковке и проверка на слух на треках пользователя; числовых порогов точности нет.
  - S-M3 — `AVAudioUnitTimePitch`: точность и слух пользователя на ±2/±3 полутонах и ±8 % темпа.

**Non-goals v1** (вторая волна):
- плавные рампы темпа внутри перехода (djay «Tempo Blend») — в v1 только ступени темпа на тактах;
- автоматизация громкости и фильтров кривыми, кроме фейдов и переходов;
- эффекты, кроме срезов НЧ/ВЧ и эха в переходе (реверб, компрессия по дорожке);
- запись с микрофона;
- MIDI;
- больше 6 дорожек;
- полный авто-мэшап «одной кнопкой» (Rave.DJ): «Подобрать» предлагает, ставит пользователь;
- Music Understanding (iOS 27) как второй анализатор: шов есть (`analyzer`), включение — решение пользователя (§10.2, вопрос 2);
- запасные модели разделения (Mel-Band RoFormer и др.) и ML-трекер долей: не скачиваются (§10.1, решение 1); провал S-M1 — честное решение «v1 без стемов или медленнее» (§10.2, вопрос 5);
- сторонний растягиватель (Signalsmith и др.): только системный `AVAudioUnitTimePitch`; шов `TimeStretcher` оставлен на случай будущего согласия;
- экспорт стемов и проекта для других приложений.

**Не делать:**
- «вокал» вычитанием центрального канала или эквалайзером вместо разделения;
- выдуманная сетка, когда анализ не уверен;
- перезапуск анализа без спроса (сдвигает доли на 20–24 мс [kou], ломает ручные правки);
- Rubber Band (GPL);
- скачивать что-либо сверх разрешённого (§10.1, решение 1): готовые сборки моделей, датасеты, чужие исходники и скрипты;
- загрузка звука пользователя куда-либо (всё на устройстве).

---

## 3. Architecture

### 3.1 Модули и швы

Новые локальные пакеты:
- **`Packages/Analysis`** — общий для планов 11, 12 и миксапов.
  - `CAnalysis` (C): STFT-поток, хрома, автокорреляция темпа, DP долей, профили тональности.
  - `Analysis` (Swift): `AudioAnalyzer` (потоковый `feed`/`finish`), `TrackAnalysis` (модель и бинарный кодек §4.2).
  - Пакет без GRDB: хранит `Library`.
- **`Packages/Mashup`:**
  - `CMashup` (C, без C++ и чужих исходников): обработка клипа (фейды, LR4, срезы, свип, эхо), RT-мастер `mx_master.c`;
  - `Mashup` (Swift): модель, редактор, умная помощь, стемы, растягиватель (`TimeStretcher` над `AVAudioUnitTimePitch`), движок, рендер.

Оба пакета тестируются `swift test` на Mac, как остальные.

| Компонент | Файл (NEW, если не сказано иное) | Ответственность |
|---|---|---|
| Анализатор | `Packages/Analysis/Sources/CAnalysis/{can_onset,can_chroma,can_tempo,can_beats,can_key}.c`, `include/can.h` | STFT 2048 / hop 480, поток, хрома 12, ACF + приор, DP Эллиса, 24 профиля |
| Модель анализа | `…/Analysis/AudioAnalyzer.swift`, `TrackAnalysis.swift`, `PCMObserver` (протокол объявлен в `Packer`) | потоковый ввод кусков 48 кГц, кодек BLOB v1 |
| Хранилище анализа и стемов | `Packages/Library/Sources/Library/AnalysisRecords.swift`, `StemRecords.swift`, `MashupRecords.swift` | GRDB-записи таблиц v5 |
| Растяжение | `…/Mashup/Stretch/{TimeStretcher,AppleTimePitchStretcher}.swift` | протокол-шов + реализация на `AVAudioUnitTimePitch` (своя офлайн-цепочка на клип, overlap 32): соотношение по тактам, тон в центах (§4.5). Другой растягиватель — только с согласия пользователя |
| Обработка клипа | `…/CMashup/mx_clip.c` | гейн-рампы, фейды, LR4 150 Гц, свип, эхо, срезы (через `eq_design`) |
| Мастер (RT) | `…/CMashup/mx_master.c` | лимитер −1 dBFS / колено 2 dB / отпускание 100 мс, измерители; в списке `check-rt-symbols.sh` |
| Модель проекта | `…/Mashup/Model/{MashupProject,Lane,Clip,Transition,TempoMap,ProjectStore}.swift` | Codable v1, миграции, атомарная запись |
| Редактор | `…/Mashup/Edit/{EditorModel,Commands,Snapping}.swift` | `@MainActor @Observable`, снимки для undo, прилипание |
| Умная помощь | `…/Mashup/Smart/{Mashability,Matcher,AutoAlign,AutoBalance,TransitionAdvisor}.swift` | формулы §3.7 |
| Стемы | `…/Mashup/Stems/{StemStore,SeparationJob,ChunkPlan,HTDemucsRunner,ModelStore}.swift` | очередь, нарезка, чекпоинт, Core ML, LRU; `ModelStore` — «Скачать модель» и импорт из «Файлов», SHA-256, компиляция |
| Конвертация модели (Mac, один раз) | `Tools/convert-htdemucs/{convert.py,reference.py}` | своя конвертация чекпоинта Meta в Core ML FP32 и эталон для S-M1.3 во временном окружении Python (§3.4) |
| Движок | `…/Mashup/Engine/{MashupEngine,TimelineCompiler,ClipRenderer}.swift` | актор на своей очереди, граф, транспорт, рендер вперёд |
| Рендер | `…/Mashup/Render/{OfflineRenderer,CoverCollage,LibraryExport}.swift` | manual rendering → Packer → commitVersion |
| UI | `App/Mashups/{MashupListView,MashupEditorView,TimelineCanvas,ClipInspectorSheet,MatchSheet,TransitionPickerSheet,StemsStorageView}.swift`, `App/Settings/ExperimentsSection.swift` | SwiftUI, стиль B; экраны — §9.2 |
| Спайки | `Spikes/Mashup/` (свой `project.yml`, вне основного таргета) | S-M1, S-M2, S-M3 |

**Швы в существующем коде** (EXISTS → что меняется):
- **Миграции.** `Schema.migrator()` (`Database.swift:7–17`) → `registerMigration("v5")` **после v4 плана 13** (тексты песен) (если до миксапов появится другая миграция — следующий свободный номер): таблицы `track_analysis`, `stem_set`, `mashup_source` (§4.1). Только новые таблицы, старые не меняются. Копия базы перед миграцией — тем же механизмом плана 16 (`pre-migration-v5.sqlite`).
- **Новый провайдер.** `Provider` (`SourceInfo.swift:3–6`) → `case mashup`. Все `switch` по нему:
  - `Packages/Sourcing/Sources/Sourcing/MultiSource/SourceAccessError.swift:66`;
  - `SourcePicker.swift:78`;
  - `SourceQuality.swift:63`;
  - `Packages/Presentation/Sources/Presentation/TrackInfo.swift:38` («Миксап»).
  
  Перекачка по паспорту для `mashup` невозможна: `SourcePicker` его пропускает, перепаковка (план 07) перерендеривает трек из проекта, если проект жив; иначе трек не перепаковывается.
- **Обложка-коллаж.** `CoverSource` (`Packages/Core/Sources/Core/LibraryModels.swift:9–15`) → `case collage`. В столбце `cover.source` нет `CHECK`, поэтому миграция не нужна.
- **Наблюдатель PCM в упаковке.** `Packer.pack(raw:source:step:outputBase:)` (`Packer.swift:42`) → новый параметр `observer: PCMObserver? = nil`. Вызывается рядом с `meter.feed` в `:97` и в `PCM48.forEachChunk` в `:122`. Сам `Packer` про анализ не знает. Вызывающие места создают `AudioAnalyzer` и после `commitVersion` пишут `track_analysis`:
  - `Packages/Downloader/Sources/Downloader/DownloadQueue.swift:324`;
  - `ImportQueue.swift:77`.
- **Библиотека.** `LibraryStore` (`LibraryStore.swift:22`): `commitVersion` не меняется. Добавляются:
  - `saveAnalysis`, `analysis(fileVersionID:)`;
  - CRUD `stem_set`;
  - плейлист «Мои миксапы» — через API плейлистов плана 16 (`LibraryStore+Lists.swift`: создать плейлист, `place(…, in:, at:)` — трек встаёт в конец); своего кода плейлистов у миксапов нет;
  - `mashupSources(trackID:)`.
  
  Удаление трека (`LibraryStore.swift:160`) каскадом удаляет `track_analysis` и `stem_set`, а файлы стемов уходят в очистку, как файлы версий.
- **Пути.** `StoragePaths` (`Packages/Core/Sources/Core/StoragePaths.swift:28–32`, `:53–56`) → новые папки, все они попадают в `createDirectories`:
  - `mashupsDir` (`Documents/Mashups`);
  - `stemsDir` (`Application Support/Stems`);
  - `modelsDir` (`Application Support/Models`);
  - `stemsTempDir` (`Caches/StemsTmp`);
  - `peaksDir` (`Caches/Peaks`).
- **Вход в «Моё»** (поверх плана 16; номера строк — по его итогу).
  - `MineRow` (план 16, `MineModel.swift`) → `case mashups` («Миксапы», иконка `waveform.path`) и `static func visible(experiments: Bool)`: без флага строки нет.
  - Корень-список «Моё» (план 16, `MineView.swift`) → строка «Миксапы» после «Треки», выше «Недавно добавленные»; тап — `Route.mine(.mashups)` → `MashupListView()` в стеке «Моё».
- **Секция настроек.** `SettingsView` (`SettingsView.swift:11–13`) → `ExperimentsSection()` выше «О приложении».
- **Новые виды фильтров.** `eq_kind` (`ceq.h:22`) → `EQ_HP = 5, EQ_LP = 6` (RBJ, 2-й порядок, Q задаётся). `eq_design` (`ceq.h:69`) учит их. Значения только добавляются, документ EQ их не использует.
- **Пауза библиотеки.** `PlayerEngine.pause()` (`PlayerEngine.swift:253`) — без изменений. Редактор ставит библиотечное воспроизведение на паузу перед «▶».
- **Контроллер.** `AppModel.init` (`App/AppModel.swift:96`) → `MashupController` создаётся лениво, только при включённом флаге.
- **Фоновые задачи.** `project.yml:85` → `UIBackgroundModes: [audio, processing]` и `BGTaskSchedulerPermittedIdentifiers: [plastinka.stems, plastinka.analysis]` (Background Modes доступны Personal Team; проверить при первой сборке).
- **Без изменений** переиспользуются:
  - `OpusEncoder.encode` (`OpusEncoder.swift:15`): читает любой файл и сам приводит к 48 кГц;
  - `LoudnessMeter.gainDB` (`Loudness.swift:94`);
  - `CoverStore.ingest` (`Packages/Recognizer/Sources/Recognizer/CoverStore.swift:29`);
  - `PackDecision.decide`: PCM без потерь → `.encode(nominalKbps:)`;
  - из 10b: `PLRenderUnit`/`pl_render`, `EQNode`.
- `Route` (`App/Navigation/Route.swift:11–16`): своего случая не нужно — хватает `.mine(MineRow)` из плана 16 с новым `MineRow.mashups`. Редактор открывается как `fullScreenCover` из списка проектов.

**Зависимости:**
- `Analysis` → `CAnalysis`;
- `Packer` → ничего нового: протокол `PCMObserver` объявлен в `Packer`;
- `Downloader` → `Analysis`;
- `Mashup` → `CMashup`, `Analysis`, `Library`, `Packer`, `Recognizer`, `Player` (`CPlayer`), `Equalizer` (`EQNode`), `Core`;
- `App` → `Mashup`.

`Player` о миксапах не знает.

### 3.2 Block-scheme — обзор

```mermaid
flowchart LR
    subgraph exists["EXISTS"]
      PK["Packer.pack · Packer.swift:42<br/>encode: meter.feed :97 · remux/passthrough: PCM48 :122"]
      LS["LibraryStore.commitVersion · LibraryStore.swift:22"]
      DB[("library.sqlite · Schema v1+v2 · Database.swift:7")]
      E10["10b: LocalEngine · PLRenderUnit · EQNode"]
      CS["CoverStore.ingest · CoverStore.swift:29"]
    end
    RAW[/"скачанный или импортированный трек<br/>«B», 240 с, Opus → PCM 48 кГц"/]:::io --> PK
    PK -->|"PCMObserver.feed · NEW шов"| AN["AudioAnalyzer · CAnalysis<br/>100 BPM · сильная доля 0,180 с · C major"]:::new
    AN --> TA["track_analysis (v5) · BLOB ≈ 57 КБ"]:::new
    TA --> DB
    TA -.->|"сетка + энергия"| P11[/"план 11: «живая обложка»"/]:::io
    TA -.->|"доли + тональность"| P12[/"план 12: переходы по битам"/]:::io

    UI[/"корень «Моё» → строка «Миксапы» (флаг)"/]:::io --> ED["EditorModel · @MainActor<br/>проект «A × B»: 3 дорожки, 96 BPM"]:::new
    ED <--> PJ["ProjectStore · Documents/Mashups/mx_….json · schemaVersion 1"]:::new
    ED --> SM["Smart: Mashability · Matcher · AutoAlign · AutoBalance · TransitionAdvisor<br/>«B»: 75 / 100"]:::new
    TA --> SM
    ED -->|"нужен стем"| SJ["SeparationJob · HTDemucs FP32 · 42 куска"]:::new
    SJ --> ST["StemStore · Stems/fv/ vocals, drums, bass, other .caf<br/>15 460 000 Б"]:::new
    ST --> CR
    ED --> TC["TimelineCompiler"]:::new --> CR["ClipRenderer · декод → Σ стемов → AVAudioUnitTimePitch → срезы → переход → фейды"]:::new
    CR --> ME["MashupEngine · player на дорожку → mixer → mx_master"]:::new
    E10 -.->|"PLRenderUnit + EQNode"| ME
    ME --> OUT[/"превью: выход"/]:::io
    ME -->|"manual rendering offline"| OR["OfflineRenderer · float32 48 кГц, 100,0 с"]:::new
    OR --> PK
    PK --> LS
    OR --> CL["CoverCollage 1200×1200"]:::new --> CS
    LS --> LIB[/"новый трек: «Миксап» · плейлист «Мои миксапы» (план 16)"/]:::io

    LG[/"LEGEND · ▱ ввод/вывод · оранжевый = NEW · серый блок = EXISTS · пунктир = будущий потребитель или переиспользование"/]:::legend
    classDef io fill:#e7c9a6,stroke:#b3560f,color:#241f1a;
    classDef new fill:#b3560f,stroke:#7a3a0a,color:#fff;
    classDef legend fill:#ece4d6,stroke:#8a7c60,color:#241f1a;
```

### 3.3 Block-scheme — анализ при упаковке (один проход, трек «B»)

```mermaid
flowchart TB
    IN[/"PCM 48 кГц float32, куски по 48 000 кадров<br/>те же, что получает LoudnessMeter"/]:::io
    IN --> MONO["моно (L+R)/2"]:::new
    MONO --> STFT["STFT 2048, hop 480 (10 мс), окно Ханна · vDSP"]:::new
    STFT --> FLUX["спектральный поток: Σ max(0, Δ log(1 + abs X))<br/>огибающая атак 100 Гц · 24 000 значений"]:::new
    MONO --> CQ["FFT 4096, hop 4800 (100 мс) → бины 55 Гц–5 кГц → 12 классов<br/>подстройка A4 по среднему отклонению пиков"]:::new
    IN --> EN["RMS по 3 полосам каждые 20 мс<br/>до 150 Гц · 150–4000 · выше 4000 → UInt8 дБ"]:::new
    FLUX --> TEMPO["темп: ACF огибающей, 40–220 BPM<br/>× лог-гаусс у 120 BPM, σ = 1 октава → 100,0 · conf 0,72"]:::new
    TEMPO --> DP["доли: DP Эллиса, tightness 100<br/>400 долей, первая 0,180 с"]:::new
    DP --> DBT["сильная доля: фаза 0–3 по атакам низов + смене хромы<br/>фаза 0 · conf 0,31"]:::new
    CQ --> KEY["тональность: средняя хрома × 24 профиля<br/>C major r1 0,86 · A minor r2 0,71 → conf 0,15"]:::new
    DP --> SYNC["по долям: хрома 12 × UInt8 · атаки 16 бинов на такт"]:::new
    CQ --> SYNC
    DBT --> BLOB["TrackAnalysis v1 → BLOB<br/>≈ 57 КБ"]:::new
    KEY --> BLOB
    SYNC --> BLOB
    EN --> BLOB
    BLOB --> ROW["track_analysis: analyzer dsp-1, tempo 100,0, key 0/major"]:::new
    ROW -->|"conf темпа < 0,35 или сильной доли < 0,15"| WARN[/"в редакторе: «Темп неуверенный — проверьте ×2/÷2»"/]:::io

    LG[/"LEGEND · ▱ ввод/вывод · оранжевый = NEW"/]:::legend
    classDef io fill:#e7c9a6,stroke:#b3560f,color:#241f1a;
    classDef new fill:#b3560f,stroke:#7a3a0a,color:#fff;
    classDef legend fill:#ece4d6,stroke:#8a7c60,color:#241f1a;
```

**Когда что считается:**
- **При упаковке (`dsp-1`):** темп, доли, сильные доли, тональность, энергия, признаки по долям. Стоимость: STFT 24 000 кадров, хрома 2 400 кадров, DP по 24 000 точкам. Оценка < 1 с на 4-минутный трек; S-M2 мерит, порог ≤ 1,5 с и ≤ 10 % ко времени упаковки.
- **Старые треки:** задача `plastinka.analysis` (`BGProcessingTask`, на зарядке). Плюс по требованию, когда трек впервые попадает в проект или в «Подобрать»: ≈ 1 с на трек с декодированием, прогресс виден.
- **Фразы (по 8 тактов) и секции:** в `Mashup` по требованию из признаков по долям. В БД не пишутся: дёшево пересчитать.
- **Активность вокала по долям:** после разделения, из стема вокала. Дописывается в BLOB (`flags.hasVocalActivity`).
- **Music Understanding (iOS 27+):** вне v1. Шов: `analyzer = 'mu-27'`, запускается один раз, ручные правки сохраняются (§10.2, вопрос 2).

### 3.4 Block-scheme — задача разделения (трек «B», 240 с)

```mermaid
flowchart TB
    REQ[/"клип просит стемы «B» (без вокала)<br/>или «Разделить» в инспекторе"/]:::io --> CHK{"модель на месте?<br/>место ≥ 0,34 ГБ temp + 15,5 МБ + 0,1 ГБ?<br/>os_proc_available_memory ≥ 1,5 ГБ?"}
    CHK -->|"нет модели"| NOM[/"«Нужна модель разделения (≈ 170 МБ, однажды)» · Скачать модель или импорт · SHA-256 → §10.1"/]:::io
    CHK -->|"мало места"| NOS[/"«Нужно 0,45 ГБ свободного места, сейчас 0,21 ГБ»"/]:::io
    CHK -->|"да"| Q["stem_set: queued → running<br/>chunks_total 42"]:::new
    Q --> DEC["декод CAF Opus → 44,1 кГц стерео (AVAudioConverter)<br/>10 584 000 кадров"]:::new
    DEC --> RUN["кусок k: смещение k·257 985, длина 343 980 (7,8 с)<br/>HTDemucs FP32 .cpuAndGPU → 8 каналов"]:::new
    RUN --> OLA["сложение с перекрытием, треугольные веса<br/>кадры до (k+1)·257 985 готовы → дописать в 4 временных CAF float32"]:::new
    OLA --> CK["чекпоинт: chunks_done = k+1, final_frames = (k+1)·257 985"]:::new
    CK -->|"k+1 < 42"| RUN
    CK -->|"все 42"| ENC["запас по пику: −max(0, пик+1) дБ → 4 × OpusEncoder.encode(128)<br/>Stems/fv_B/ vocals, drums, bass, other .caf + manifest.json"]:::new
    ENC --> DONE["done · size_bytes 15 460 000 · temp удалён"]:::new

    RUN -.->|"ушли в фон, наша музыка играет"| CPU["перезагрузка модели .cpuOnly, дальше на CPU<br/>скорость по S-M1"]:::new
    RUN -.->|"ушли в фон, тишина"| PAU["доделать кусок (beginBackgroundTask ≤ 30 с) → paused"]:::new
    RUN -.->|"thermalState .serious"| COOL["пауза между кусками до .fair"]:::new
    RUN -.->|"ошибка Core ML / GPU / память"| FAIL["failed + fail_reason · temp сохранён для повтора"]:::new
    PAU -->|"снова на экране"| RES["пересчитать кусок k (хвост перекрытия) → k+1"]:::new
    FAIL -->|"«Повторить»"| RES
    RES --> RUN

    LG[/"LEGEND · ▱ ввод/вывод · ромб = проверка · оранжевый = NEW · пунктир = событие"/]:::legend
    classDef io fill:#e7c9a6,stroke:#b3560f,color:#241f1a;
    classDef new fill:#b3560f,stroke:#7a3a0a,color:#fff;
    classDef legend fill:#ece4d6,stroke:#8a7c60,color:#241f1a;
```

**Модель и вычислители:**
- **Пакет — своя конвертация официального чекпоинта Meta** (§10.1, решение 1). Готовая сборка [HF-mlboy] и чужие скрипты [dexxdean]/[john-rocky] не скачиваются; скрипты прочитаны только как справка.
  1. Временное окружение на Mac: `python3 -m venv $TMPDIR/plastinka-htdemucs`, в нём `torch`, `demucs`, `coremltools` из PyPI (≈ 2–4 ГБ).
  2. Свой скрипт `Tools/convert-htdemucs/convert.py`: `demucs.pretrained.get_model("htdemucs")` скачивает `955717e8-8726e21a.th` с dl.fbaipublicfiles.com — единственную разрешённую модель; скрипт сверяет префикс SHA-256 `955717e8` из имени файла.
  3. Трассировка с фиксированным куском 343 980 сэмплов (`segment` 7,8 с у `htdemucs`), `compute_precision = FLOAT32` → `htdemucs-v4-fp32.mlpackage` (веса FP32 ≈ 170–180 МБ). STFT внутри модели или в vDSP снаружи [reddit-htd] — что пройдёт S-M1.3.
  4. До удаления окружения `Tools/convert-htdemucs/reference.py` записывает эталон для S-M1.3: официальная PyTorch-модель на тех же входах, что получит телефон (4 отдельных куска и 3 трека пользователя, WAV float32 44,1 кГц; `apply_model`, shifts 0, overlap 0,25) → float32-стемы в `Spikes/Mashup/Reference/` (в git не попадают, звук не покидает Mac).
  5. Итог: `.mlpackage`, его SHA-256 и `conversion.json` (версии torch, demucs, coremltools; SHA-256 чекпоинта; параметры трассировки).
  6. Окружение, кэш pip и кэш `torch.hub` с чекпоинтом удаляются. Повторная конвертация (если S-M1.3 попросит другие настройки) — то же окружение заново, в рамках того же разрешения.
- **Доставка в приложение** (§10.1, решение 4). Кнопка «Скачать модель» (размер из `conversion.json`, ≈ 170 МБ) при первом разделении и в «Экспериментах» → `URLSession` → SHA-256 против константы `htdemucsSHA256` → `Application Support/Models/`. Несовпадение — файл удаляется, «Скачать заново?». Где лежит файл — открытый вопрос (§10.2, вопрос 1). Запасной путь работает всегда: «Импорт модели…» через «Файлы» (`fileImporter`, как `App/Import/ImportButton.swift:26`) или Finder (общий доступ к `Documents` уже включён: `UIFileSharingEnabled`, `project.yml:90`), с той же проверкой SHA-256.
- **Компиляция.** Пакет компилируется на устройстве `MLModel.compileModel(at:)` один раз и кэшируется в `Application Support/Models/htdemucs-v4-fp32.mlmodelc`. Контракт входов и выходов (сырой микс `[1, 2, 343980]` → `[1, 8, 343980]`, или STFT снаружи) фиксирует S-M1. STFT при необходимости считается в vDSP вне модели [reddit-htd].
- **Вычислители:**
  - на переднем плане — `.cpuAndGPU`, FP32;
  - FP16 не используется: шум ниже 200 Гц, стемы не суммируются [reddit-htd];
  - ANE не используется: нестабилен [dexxdean], а в фоне ещё и требует entitlement iOS 27 [ent-inference].
- **Фон:**
  - Пока наше воспроизведение активно (режим `audio`), приложение живёт. Модель перезагружается на `.cpuOnly` и работает дальше. Эту скорость S-M1 мерит отдельно: [linernotes] показал, что CPU не замедляется, пока приложение пишет звук; для воспроизведения это гипотеза.
  - Без звука: `beginBackgroundTask` доделывает текущий кусок, потом `paused`.
  - `BGContinuedProcessingTask` (iOS 26, запускается по нажатию пользователя, прогресс у системы [bg-doc]) используется, только если S-M1 покажет, что фоновый CPU укладывается в порог; иначе он лишь оттягивает паузу.
- **Чекпоинт.** Кадры до смещения следующего куска больше не меняются. Поэтому после куска k готово всё до `(k+1)·257 985`. При продолжении кусок k пересчитывается ради хвоста перекрытия: 85 995 кадров, лишняя работа — 1 кусок. Временные стемы — `Caches/StemsTmp/<fv>/<stem>.caf`, float32, 44,1 кГц: 4 × 10 584 000 × 2 × 4 Б = **338 688 000 Б** для 240 с. Каждые 8 кусков — `fsync`.
- **Хранение итога.**
  - `Application Support/Stems/<file_version_id>/{vocals,drums,bass,other}.caf`, Opus той же ступени, что библиотека (128), 48 кГц.
  - Пик стема может превышать пик микса: стемы гасят друг друга в сумме. Поэтому каждый стем пишется с запасом `headroom_db = max(0, peak_dbfs + 1,0)`, а `manifest.json` хранит обратный гейн, и при воспроизведении уровень восстанавливается точно.
  - Резервное копирование для папки выключено (`isExcludedFromBackup`).
- **Кэш.** Лимит 2 ГБ (≈ 129 треков по 4 минуты) — открытый вопрос §10.2, вопрос 3. Вытеснение LRU по `last_used_at`. Стемы, на которые ссылается проект (`pinned = 1`), не вытесняются. Если закреплённые не помещаются в лимит, показывается «Стемы проектов занимают 2,3 ГБ при лимите 2 ГБ», и пользователь сам решает.
- **4 стема — даром по времени.** HTDemucs всегда выдаёт 4 за один проход, дороже только место: 4 стема = 4× трек вместо 2×. Отдельные ударные и бас нужны для «бит одного под мелодию другого» (ответ 1), поэтому храним все 4.

### 3.5 Block-scheme — превью и рендер (один цикл)

```mermaid
flowchart LR
    PJ["MashupProject · 96 BPM, 4/4"]:::new --> TC["TimelineCompiler<br/>клип → src, in/out, atBeat, warp, st, fx"]:::new
    TC --> W["ClipRenderer (очередь движка, не RT)<br/>декод стемов × гейн манифеста → Σ → AVAudioUnitTimePitch<br/>→ срезы → переход → фейды и гейн клипа → эхо"]:::new
    W -->|"scheduleBuffer 4096 кадров, 4 в очереди = 341 мс"| L1["AVAudioPlayerNode · дорожка 1 «B без вокала»"]:::new
    W --> L2["AVAudioPlayerNode · дорожка 2 «A вокал»"]:::new
    W --> L3["AVAudioPlayerNode · дорожка 3 «A весь»"]:::new
    L1 & L2 & L3 -->|"volume = громкость дорожки · mute/solo сразу"| MX["AVAudioMixerNode · сумма"]:::new
    MX --> MU["PLRenderUnit + mx_master_process (C, RT)<br/>лимитер −1 dBFS, колено 2 дБ · измерители"]:::new
    MU -->|"превью"| EQ["EQNode слушателя (10b, задача 4)"]
    EQ --> OUT[/"выход: AirPods / динамик"/]:::io
    MU -->|"рендер: тот же граф, manual rendering offline, без EQNode"| PCM[/"float32 48 кГц · Caches/Staging/mx_….caf<br/>100,0 с = 38 400 000 Б"/]:::io
    PCM --> PK["Packer.pack(pcm, lossless) → .encode(128)<br/>+ AudioAnalyzer (сетка из проекта)"]
    PK --> CV["commitVersion → плейлист «Мои миксапы» (API плана 16) + mashup_source"]

    LG[/"LEGEND · ▱ ввод/вывод · оранжевый = NEW · серый = EXISTS после 10b"/]:::legend
    classDef io fill:#e7c9a6,stroke:#b3560f,color:#241f1a;
    classDef new fill:#b3560f,stroke:#7a3a0a,color:#fff;
    classDef legend fill:#ece4d6,stroke:#8a7c60,color:#241f1a;
```

**Почему так.**
1. **По плееру на дорожку + клиповая обработка заранее.**
   - Это переиспользует проверенное в 10b: `scheduleBuffer` с пулом буферов, якорь, `PLRenderUnit` с C-обработчиком.
   - Растяжение (`AVAudioUnitTimePitch` в офлайн-цепочке клипа, §4.5) не попадает в RT-поток, поэтому RT-проверка символов касается только `mx_master.c`.
   - Громкость дорожки через `AVAudioPlayerNode.volume` (`AVAudioMixing`) слышна сразу, без задержки на запас.
   - Все плееры стартуют `play(at:)` с одним `AVAudioTime(hostTime:)` — это 1 цикл рендера одного движка. Тест на Mac: лаг взаимной корреляции двух кликов = 0 кадров (§7.1).
2. **Рендер = тот же граф в `enableManualRenderingMode(.offline)`.** Превью и файл совпадают, включая сумму микшера и лимитер. Проверка: нуль-тест превью (`installTap` на мастере) против офлайна ≥ 60 dB на статичном участке.
3. **Свой `AVAudioEngine`, не `LocalEngine` библиотеки.** Граф другой: N плееров и микшер. На «▶» в редакторе библиотека встаёт на паузу (`PlayerEngine.pause`, `PlayerEngine.swift:253`); два движка одновременно не играют. `EQNode` слушателя в превью тот же, что в библиотеке. Поскольку библиотека на паузе, общий фильтр P2 не конфликтует.
4. **`AVAudioUnitTimePitch` — один и тот же в превью и рендере, но в клиповом конвейере, а не узлом RT-графа** (§10.1, решение 2).
   - Соотношение меняется на каждом такте. В офлайн-цепочке клипа оно ставится между вызовами `renderOffline` — ровно на кадре границы такта. У узла в живом графе новое значение `rate` применяется с точностью до цикла рендера, и выравнивание «по тактам» (Example A, шаг 6) поплыло бы.
   - Превью и рендер вызывают один `ClipRenderer`, поэтому нуль-тест превью против файла остаётся в силе (при одинаковом overlap).

**Порядок обработки клипа** (не RT, `ClipRenderer`):
1. Декод выбранных стемов (48 кГц), умножение на обратный гейн манифеста, сумма. Клип «без вокала» = ударные + бас + остальное: в этой сумме нет остатка голоса, который дал бы «микс − вокал».
2. `TimeStretcher` (`AppleTimePitchStretcher`): `rate` по карте warp-маркеров клипа (меняется от такта к такту, ставится на границе такта), `pitch = 100·s` цент. Форманты не сохраняются; `preserveFormants` этой реализацией игнорируется (§4.3).
3. Срезы НЧ/ВЧ клипа (`EQ_HP`/`EQ_LP`, Q 0,707).
4. Обработка перехода, если клип в окне перехода: LR4-сплит с гейнами полос, свип или срез с эхом.
5. Гейн клипа и фейды. Анти-щелчок 20 мс на всех краях клипа всегда.

### 3.6 Block-scheme — «Подобрать» (вокал «A» ищет инструментал)

```mermaid
flowchart TB
    SEL[/"выделен клип «A · вокал», такты 9–24 источника A<br/>«Подобрать: ищу инструментал»"/]:::io --> QF["фраза-запрос: хрома и атаки по долям A, такты 9–16<br/>92,0 BPM · A minor"]:::new
    LIB["track_analysis всей библиотеки<br/>≈ 1 000 треков · без стемов — по миксу"]:::new --> CAND
    QF --> CAND["кандидат × его фразы по 8 тактов × сдвиг s ∈ −3…+3<br/>1 000 × 12 × 7 = 84 000 корреляций 12-векторов, < 50 мс"]:::new
    CAND --> TEMPO["темп: T* = √(92·100) = 95,92 → 96,0<br/>A +4,35 % · B −4,00 % · S_tempo 0,730"]:::new
    CAND --> KEY["тон: h(0) 0,78 · h(+2) 0,41 → s = 0<br/>S_key = (0,78 − 0,2)/0,7 = 0,829"]:::new
    CAND --> RHY["ритм: корр. 16-бинных шаблонов атак → 0,64"]:::new
    CAND --> BAL["баланс: доля энергии B в 300–3000 Гц m 0,47 → 0,70"]:::new
    TEMPO & KEY & RHY & BAL --> SC["оценка = 100·(0,40·0,829 + 0,30·0,730 + 0,15·0,64 + 0,15·0,70)<br/>= 75"]:::new
    SC --> LIST[/"«B» 75 · темп −4 % / +4,3 % · тон 0 пт · такты 1–8<br/>▶ превью · «Взять»"/]:::io
    LIST -->|"«Взять»"| PLACE["AutoAlign: клип B на такт 1, якорь — сильная доля B<br/>AutoBalance: вокал +4,4 дБ · стемы B → SeparationJob"]:::new

    LG[/"LEGEND · ▱ ввод/вывод · оранжевый = NEW"/]:::legend
    classDef io fill:#e7c9a6,stroke:#b3560f,color:#241f1a;
    classDef new fill:#b3560f,stroke:#7a3a0a,color:#fff;
    classDef legend fill:#ece4d6,stroke:#8a7c60,color:#241f1a;
```

### 3.7 Умная помощь — формулы и пределы

**Темп.** Для пары клипов X и Y с темпами Tx и Ty:
- `Ty` можно брать ×2 или ÷2 (половинный и двойной темп), если это уменьшает расхождение.
- Общий темп `T* = round(√(Tx·Ty) · 2) / 2`: среднее геометрическое минимизирует худшее растяжение; округление до 0,5 BPM.
- Исключение: если клип с ударными можно оставить родным, а второй укладывается в ±8 %, то `T* = T(ударные)`. Ударные хуже переносят растяжение (фазовый вокодер размывает атаки), вокал и пэды — лучше.
- Растяжение клипа: `Δ = T*/T − 1`. Оценка `S_tempo = clamp((8 − 100·max|Δ|) / (8 − 3), 0, 1)`.
- Авто-предел **±8 %**, обоснование:
  - это стандартный ход питч-фейдера DJ-проигрывателя;
  - без keylock это ≈ 1,33 полутона [kuartz], то есть грань, за которой у вокала меняется характер даже с keylock;
  - лежит глубоко внутри диапазона `AVAudioUnitTimePitch` (rate 1/32–32), но при ускорении (rate > 1) возможен «дребезг» [forum-769240]. Поэтому ускорение отдельно слушает S-M3.3. Если не пройдёт — авто-темп только замедляет (`autoTempoSlowOnly`): `T*` = темп самого медленного клипа, если остальные укладываются в −8 % (Example A: `T*` = 92,0, «B» −8,00 %, «A» родной).
- Вручную можно до ±16 % («пригодно» по [zeltor]) с жёлтым предупреждением «Сильное растяжение — возможны артефакты». Дальше слайдер не идёт.
- В «Подобрать» кандидаты за пределом ±8 % уходят в секцию «Вне авто-пределов» с причиной.

**Тон.** Камелот:
- номер `n`, буква A — минор, B — мажор;
- сдвиг на s полутонов: `n' = n + 7s (mod 12)`;
- совместимы: тот же номер (включая параллельную букву) и ±1.

Для любых двух тональностей до совместимой хватает |s| ≤ 2:
- разность номеров d = 0, 1, 11 → s = 0;
- d = 4…8 → |s| = 1;
- d = 2, 3, 9, 10 → |s| = 2.

Точное совпадение номера требует `s = 7d mod 12`; в пределах ±3 это 7 из 12 случаев.

Авто-предел **±3 полутона**, обоснование:
- 1–2 полутона звучат естественно [kuartz];
- 3 — край. `AVAudioUnitTimePitch` форманты не сохраняет, поэтому ±3 на голосе слушает S-M3.2; при «нет» предел ±2 — совместимость по-прежнему во всех 12 случаях, точное совпадение — в 5 из 12;
- ±3 покрывает точное совпадение в 7/12 случаев и совместимость во всех 12.

По умолчанию сдвигается мелодическая роль (вокал или «остальное»); сдвиг ударных бессмыслен, `S_key` для них = 1.

Гармоническое сходство (как у AutoMashUpper [amu-ismir]):
- `h(s)` — Пирсон между средней хромой фразы X, повёрнутой на s, и средней хромой фразы Y;
- `S_key = max_s clamp((h(s) − 0,04·|s| − 0,2) / 0,7, 0, 1)`;
- если уверенность тональности < 0,05 у обоих, берётся правило Камелота: тот же номер → 0,9, ±1 → 0,7, иначе 0,2.

**Ритм.** `S_rhythm` — Пирсон 16-бинных шаблонов атак на такт, усреднённых по фразе (из BLOB). Для пары «вокал / инструментал» шаблон вокала берётся по стему, у кандидата без стемов — по миксу.

**Спектральный баланс** (маскировка голоса):
- `m` — доля энергии инструментала в 300–3000 Гц за фразу;
- `S_bal = clamp(1 − (m − 0,35)/0,4, 0, 1)`;
- для пары «бит / мелодия» берётся полоса 60–250 Гц: два баса маскируют друг друга [riff].

**Оценка:** `round(100·(0,40·S_key + 0,30·S_tempo + 0,15·S_rhythm + 0,15·S_bal))`. Веса — константы v1 (§4.6). Оценка ролевая: «A-вокал над B» ≠ «B-вокал над A».

**«Подобрать».**
- Для выбранного клипа и нужной роли перебираются все треки с анализом, их фразы по 8 тактов от первой сильной доли (12 фраз у 4-минутного трека на 100 BPM) и сдвиги −3…+3.
- Показывается топ-10 с разбором: чипы «темп», «тон», «такты».
- Кандидат без стемов считается по миксу и помечается «оценка по миксу»; после разделения оценка пересчитывается.
- Превью пары, пока кандидат не разделён, честно подписано: «▶ с вокалом оригинала». Кнопка «Разделить (≈ 50 с)» рядом.

**AutoAlign.**
- Якорь клипа — первая сильная доля внутри [in, out), или выбранная пользователем (начало фразы).
- При перемещении в режиме «Такт» якорь прилипает к ближайшей линии такта в пределах 12 pt; в режиме «Доля» — к доле; «1/16» — к шестнадцатой; «Выкл» — свободно, точность до кадра.
- «Подобрать → Взять» ставит якорь фразы кандидата на ближайшую границу 8-тактовой фразы проекта.
- Затакт (вокал раньше сильной доли) сохраняется: in-point клипа = доля перед первым звуком стема (порог активности −30 дБ к пику стема).

**Выравнивание «по тактам».**
- Warp-маркеры — сильные доли источника: `(source_s, project_beat)`.
- Соотношение пересчитывается на каждом такте. Это убирает дрейф живого темпа: см. Example A, шаг 4 — ошибка 18 мс за 16 тактов.
- Режим «Постоянный темп» — одно соотношение на клип. Включается сам, если уверенность долей < 0,35.

**AutoBalance.**
- Вокал на инструментале: цель «вокал = инструментал + 1 LU» по краткосрочной громкости BS.1770 на перекрытии.
- Переход в цепочке: входящий = уходящему ± 0 LU в окне.
- Двигается добавляемый клип. Гейны ограничены −12…+6 dB, перегрузку суммы ловит мастер-лимитер.

**Советчик переходов** (детерминированные правила, в порядке приоритета):
1. **Конец окна.** Окно кончается на якоре входящего клипа, а он стоит на границе 8-тактовой фразы, если это возможно.
2. **Длина.** `L = max{32, 16, 8, 4}` долей, при которой оба клипа покрывают окно. Если в окне активен вокал у **обоих**, то L ≤ 8 и вид «эхо».
3. **Вид:**
   - у обоих доля низов > 0,25 → «обмен баса»;
   - у уходящего вокал, у входящего нет → «эхо»;
   - энергия входящего в окне растёт (интро или подъём) → «фильтр»;
   - иначе — кроссфейд с равной мощностью.
4. **Разные темпы.** Если для пары нужна ступень темпа больше 8 %, то вид «срез» или «эхо» со ступенью темпа на такте конца окна, без перекрытия.

К каждому совету прилагается причина одной строкой: «16 долей · обмен баса: у B нет вокала, окно кончается на границе фразы (такт 33)».

### 3.8 Бюджеты превью и рендера

| Что | Бюджет | Как достигается |
|---|---|---|
| Задержка правки клипа (тон, срез, фейд, сдвиг) | ≤ 0,4 с | старые буферы доигрывают (≤ 341 мс), новые уже с правкой; без `player.stop` и без щелчков |
| Громкость, mute и solo дорожки | ≤ 20 мс | `player.volume`, IO-буфер |
| Старт «▶» | ≤ 250 мс | предзаливка растягивателя (`seek` + задержка `AVAudioUnitTimePitch`, `AUAudioUnit.latency`) + 1 буфер на дорожку; якорь `hostTime + 50 мс` |
| Перемотка тапом по линейке | ≤ 300 мс | `player.stop` по всем дорожкам (≤ 36 мс каждый по 10b), новые буферы, общий якорь |
| Скраб (перетаскивание по линейке) | зёрна 60 мс, рампы 5 мс, ≤ 10 зёрен/с | растягиватель с overlap 8; на отпускании — «▶» с этой точки |
| CPU превью | ≤ 40 % одного P-ядра длительно | ≤ 6 активных клипов; стемы одного клипа суммируются **до** растяжения (1 растягиватель на клип); S-M3.4: `AVAudioUnitTimePitch` с overlap 32 ≥ 20× реального времени на стерео-экземпляр, иначе в превью overlap 8 (рендер всегда 32) |
| RT-поток | < 2 % | только микшер и `mx_master_process` |
| Рендер | ≤ 15 с на 100 с проекта; ≤ 45 с на 5 мин | офлайн-граф без ожидания реального времени |
| Память превью | ≤ 150 МБ | пулы 4 × 4096 кадров на дорожку, пики волны в `Caches/Peaks` (Float16 min/max 100 и 10 на секунду: 96 КБ на 240 с) |
| Память разделения | пик ≤ 1,5 ГБ | одна модель, один кусок, проверка `os_proc_available_memory` до старта |

### 3.9 Фаза 0 — спайки S-M1, S-M2, S-M3

Где: отдельный проект `Spikes/Mashup/project.yml` (XcodeGen, как `Spikes/EQTap`). Приложение iOS 26.0 с экраном кнопок, как Lab; результаты пишутся в `Documents/sm-results.json`. Корневой `project.yml` спайк не трогает. Итог — `docs/superpowers/results/sm-mashup-spikes.md`. Решения принимаются **по iPhone 17 Pro (iOS 26.0), сборка Release**. Без датасетов и сторонних моделей (§10.1): качество проверяется сверкой своей конвертации с PyTorch и слухом пользователя на его треках; звук этих треков не покидает Mac и телефон.

| ID | Что проверяем | Где | Как меряем | PASS | Если FAIL |
|---|---|---|---|---|---|
| S-M1.1 | время разделения | iPhone, передний план | HTDemucs FP32 `.cpuAndGPU`, 3 трека библиотеки по 3:30–4:30, стена часов от декода до 4 готовых CAF | ≤ 120 с на 4:00 (цель ≤ 60 с); среднее на кусок ≤ 2,8 с | Попробовать `.cpuOnly` и другие настройки своей конвертации (STFT снаружи, другой кусок). Если всё равно > 300 с — решение пользователя: принять медленно или отказаться от стемов в v1 (§10.2, вопрос 5) |
| S-M1.2 | память | iPhone | `phys_footprint` пик, 3 трека подряд | ≤ 1,5 ГБ, без jetsam | Кусок 5 с вместо 7,8 (пересобрать модель) или FP32 только на CPU |
| S-M1.3 | точность конвертации | Mac (эталон) + iPhone | одни и те же входы: 4 отдельных куска и 3 трека пользователя (WAV float32 44,1 кГц в ресурсах спайка). Эталон — официальная PyTorch-модель на Mac (`apply_model`, shifts 0, overlap 0,25), записан до удаления окружения (§3.4). iPhone — Core ML `.cpuAndGPU` и `.cpuOnly`; SNR = 10·log10(Σ эталон² / Σ разность²) | ≥ 60 dB по каждому стему и каждому входу — и на кусках, и после сложения с перекрытием | Другие настройки `coremltools.convert` (STFT снаружи) или `.cpuOnly`. Не выходит — решение пользователя (§10.2, вопрос 5) |
| S-M1.4 | качество на слух | iPhone, AirPods | экран спайка: 3 трека пользователя, переключатель «микс / вокал / без вокала / ударные / бас / остальное» и «микс − сумма стемов» (должно быть тихо) | пользователь: «годится» для вокала и «без вокала» на каждом из 3 треков | Запасной модели нет (§10.1, решение 3). Честное решение пользователю: v1 без стемов или медленнее (`shifts = 2`: ×2 времени, усреднение сдвигов в Demucs немного поднимает качество) — §10.2, вопрос 5 |
| S-M1.5 | фон под нашу музыку | iPhone | идёт библиотечный трек, приложение в фоне, разделение на `.cpuOnly` | время ≤ 3× от S-M1.1; без убийства процесса | Фон = только пауза; `BGContinuedProcessingTask` не используется |
| S-M1.6 | чекпоинт | iPhone | убить приложение на куске 17 из 42, продолжить | итог против непрерывного прогона: SNR ≥ 90 dB (или бит в бит) | Чекпоинт по стему целиком (дороже) |
| S-M1.7 | нагрев | iPhone | 3 трека подряд | `thermalState` не `.critical`; время 3-го ≤ 1,5× от 1-го | Пауза между треками 60 с по умолчанию |
| S-M2.1 | стоимость | iPhone | анализ при упаковке 20 треков | ≤ 1,5 с на 4:00 и ≤ 10 % к упаковке | Декимация до 24 кГц в анализаторе |
| S-M2.2 | проверка на слух | iPhone, AirPods | 5–8 треков пользователя разных жанров. Экран спайка играет трек с кликом по найденной сетке (сильная доля — акцент) и показывает темп и тональность; кнопка «Тоника» добавляет тихий бурдон на найденной тонике. Ответы («сетка садится / мимо / вдвое», «тональность совпала / нет») пишутся в `sm-results.json` | пользователь: «годится» — сетка садится и тональность звучит верно на большинстве треков. Числовых порогов нет (§10.1, решение 5) | Ошибки ×2, ÷2 и сдвиг сильной доли допустимы — их правят кнопки инспектора. Сетка мимо на большинстве — доработка DSP до фазы 4; ML-трекер — только новым решением пользователя |
| S-M3.1 | точность растяжения | Mac | `AppleTimePitchStretcher`, overlap 32: синус 1 кГц и клик-трек при темпе −8 %, −4 %, +4,35 %, +8 % (rate 0,92 / 0,96 / 1,043478 / 1,08); карта warp из Example A (16 тактов, ×0,951450 на такте 16→17); тон ±200 и ±300 цент на синусе | длина ±1 кадр на 10 с; тон ±1 цент; атаки ±5 мс от расчёта после компенсации задержки, без накопления по тактам; THD+N синуса ≤ −40 dB | Накопление по тактам → пересинхронизация на каждом маркере (`seek` с предзаливкой). THD+N хуже — записать, решает слух S-M3.2 и S-M3.3 |
| S-M3.2 | сдвиг тона на слух | iPhone, AirPods | вокальный стем и микс 2 треков пользователя, ±2 и ±3 полутона, темп родной; форманты не сохраняются — это и слушаем | пользователь: «приемлемо» на ±2 (обязательно) и отдельный ответ на ±3 | ±3 «нет» → предел авто-тона ±2 (совместимость во всех 12 случаях, точное совпадение 5 из 12). ±2 «нет» → авто-тон выключен, тон только вручную с жёлтой меткой |
| S-M3.3 | темп на слух | iPhone, AirPods | 4 фрагмента из стемов пользователя (вокал, ударные, бас, микс; Opus 128, как в работе) при −8 %, −4 %, +4,35 %, +8 %, overlap 32 | пользователь: «приемлемо» для всех 4 в пределах ±8 % | Ускорение «нет» (дребезг при rate > 1 [forum-769240]) → авто-темп только замедляет (§3.7). Замедление «нет» на −8 % → авто-предел сужается до прошедшего на слух (например ±4 %) |
| S-M3.4 | CPU | iPhone | 1 стерео-экземпляр `AppleTimePitchStretcher` (своя офлайн-цепочка), overlap 32 и 8 | ≥ 20× реального времени (≤ 5 % P-ядра) на overlap 32 | Превью на overlap 8, рендер на 32; нуль-тест превью против рендера (§7.1) — при одинаковом overlap |

Синтетические проверки анализатора (клик-треки, каденции) остаются юнит-тестами §7.1. Без размеченного набора ошибки анализа на реальной музыке всплывут позже, в работе (§6.2, риск 6).

---

## 4. Data model

### 4.1 Миграция `v5` (после v4 плана 13, только добавляет)

```sql
-- Анализ привязан к конкретной версии файла: перепаковка даёт новую строку.
CREATE TABLE track_analysis (
  file_version_id TEXT PRIMARY KEY REFERENCES file_version,
  track_id TEXT NOT NULL REFERENCES track,
  analyzer TEXT NOT NULL,            -- 'dsp-1' | 'project' (миксап) | позже 'mu-27', 'beatthis-small'
  analyzer_version INT NOT NULL,     -- 1
  tempo_bpm REAL, tempo_conf REAL,   -- NULL = не нашли (честно: сетки нет)
  first_downbeat_s REAL, meter INT,  -- 4 или 3
  downbeat_conf REAL,
  key_pc INT, key_mode TEXT,         -- 0 = C … 11 = B; 'major' | 'minor'
  key_conf REAL,                     -- r1 − r2
  user_tempo_fix TEXT,               -- NULL | 'x2' | 'half'
  user_downbeat_shift INT NOT NULL DEFAULT 0,   -- в долях, −3…+3
  features BLOB NOT NULL,            -- §4.2
  created_at TEXT NOT NULL);
CREATE INDEX track_analysis_track ON track_analysis(track_id);

CREATE TABLE stem_set (
  file_version_id TEXT PRIMARY KEY REFERENCES file_version,
  track_id TEXT NOT NULL REFERENCES track,
  model TEXT NOT NULL,               -- 'htdemucs-v4-fp32'
  state TEXT NOT NULL,               -- queued | running | paused | done | failed
  chunks_done INT NOT NULL DEFAULT 0, chunks_total INT NOT NULL,
  final_frames INT NOT NULL DEFAULT 0,
  fail_reason TEXT,                  -- no_model | no_space | no_memory | gpu_revoked | thermal | coreml_error | cancelled
  size_bytes INT, pinned INT NOT NULL DEFAULT 0,
  last_used_at TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL);

CREATE TABLE mashup_source (
  track_id TEXT NOT NULL REFERENCES track,          -- трек-миксап
  source_track_id TEXT NOT NULL,                     -- без REFERENCES: источник можно удалить, подпись останется
  source_title TEXT NOT NULL, source_artist TEXT,
  role TEXT NOT NULL,                                -- 'mix' | 'vocals' | 'instrumental' | 'drums' | 'bass' | 'other' | 'drums+bass' …
  from_s REAL NOT NULL, to_s REAL NOT NULL,
  PRIMARY KEY (track_id, source_track_id, role, from_s));
```

Отличия миксапа от обычного трека:
- `passport`: `provider = 'mashup'`, `provider_id = '<project id>#<номер рендера>'`, `source_codec = 'pcm'`, `source_container = 'caf'`, `source_kbps = 3072`, `source_lossless = 1`, `source_sample_rate = 48000`;
- `cover.source = 'collage'`.

`user_tempo_fix` и `user_downbeat_shift` переносятся на новую строку при повторном анализе той же версии и при перепаковке (`track_id` тот же).

### 4.2 BLOB признаков (`TrackAnalysis` v1, little-endian)

| Поле | Тип | Размер для 240 с, 100 BPM |
|---|---|---|
| magic `PLAN`, версия 1, флаги (`hasVocalActivity`), счётчики | 32 Б | 32 |
| доли: время, с | Float64 × N | 400 × 8 = 3 200 |
| сила доли | UInt8 × N | 400 |
| фаза сильной доли, размер | 2 × UInt8 | 2 |
| хрома по долям | UInt8 × 12N | 4 800 |
| шаблон атак на такт | UInt8 × 16 × тактов | 100 × 16 = 1 600 |
| энергия: всего + 3 полосы, 50 Гц | UInt8 × 4 × кадров (дБ: 0 = −60, 240 = 0) | 12 000 × 4 = 48 000 |
| активность вокала по долям (после стемов) | UInt8 × N | 400 |
| **итого** | | **≈ 58 434 Б (57 КБ)**; на 1 000 треков ≈ 58 МБ |

### 4.3 Проект (`Documents/Mashups/<id>.json`, `schemaVersion 1`)

```swift
public struct MashupProject: Codable, Sendable, Equatable {
    public var schemaVersion: Int            // 1
    public var id: String                    // "mx_01JF6Q…" (ULID)
    public var title: String                 // «A × B»
    public var createdAt: Date, updatedAt: Date
    public var tempoMap: TempoMap            // ступени на тактах
    public var meter: Int                    // 4
    public var lanes: [Lane]                 // ≤ 6
    public var transitions: [Transition]
    public var master: Master                // gainDB 0, limiter true
    public var renders: [RenderRecord]       // trackID, at, number
}
public struct TempoMap: Codable, Sendable, Equatable {
    public var steps: [Step]                 // [{atBar: 1, bpm: 96.0}]; первая на такте 1; рампы — вторая волна
    public struct Step: Codable, Sendable, Equatable { public var atBar: Int; public var bpm: Double }
}
public struct Lane: Codable, Sendable, Equatable, Identifiable {
    public var id: String; public var name: String
    public var gainDB: Double; public var mute: Bool; public var solo: Bool
    public var clips: [Clip]                 // не перекрываются внутри дорожки
}
public struct Clip: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var source: ClipSource
    public var inS: Double, outS: Double     // время источника, с
    public var atBeat: Double                // позиция начала в долях проекта (0 = такт 1, доля 1)
    public var anchorS: Double               // сильная доля источника, которая прилипает к сетке
    public var gainDB: Double                // −24…+6
    public var fadeInBeats: Double, fadeOutBeats: Double
    public var fadeCurve: FadeCurve          // .equalPower | .linear | .sCurve
    public var warp: Warp                    // .bars(markers) | .constant(sourceBPM) | .none (нет сетки)
    public var pitchSemitones: Int           // −3…+3 авто, −12…+12 вручную
    public var preserveFormants: Bool        // шов: AppleTimePitchStretcher не умеет → игнорируется, в UI скрыто
    public var lowCutHz: Double?             // 20…1000, HP 2-го порядка
    public var highCutHz: Double?            // 1000…20000, LP 2-го порядка
}
public struct ClipSource: Codable, Sendable, Equatable {
    public var trackID: String
    public var fileVersionID: String
    public var stems: Set<Stem>?             // nil = весь трек; [.drums, .bass, .other] = «без вокала»
}
public enum Stem: String, Codable, Sendable, CaseIterable { case vocals, drums, bass, other }
public struct Transition: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var fromClip: String, toClip: String
    public var startBeat: Double, lengthBeats: Double   // 1, 2, 4, 8, 16, 32
    public var kind: Kind
    public enum Kind: Codable, Sendable, Equatable {
        case cut(rampMs: Double)                                            // 10
        case crossfade(curve: FadeCurve)                                   // .equalPower
        case bassSwap(atBeat: Double, swapBeats: Double, crossoverHz: Double) // середина окна, 1, 150
        case filterSweep(outLowPassHz: [Double], inHighPassHz: [Double], q: Double) // [20000, 300], [300, 20], 0,9
        case echoOut(cutAtBeat: Double, delayBeats: Double, feedback: Double, loopHighPassHz: Double, tailBeats: Double) // 1, 0,55, 200, 8
    }
}
```

**Хранение:**
- Запись атомарная: `tmp` + `replaceItemAt`, через 1 с после последней правки и при уходе в фон.
- `schemaVersion` выше известной → проект открывается только для чтения: «Проект сохранён более новой версией приложения».
- Повреждённый JSON → «Файл проекта повреждён» с подробностью; файл не перезаписывается.
- Позиции клипов хранятся **в долях**: при смене темпа проекта клипы остаются на своих тактах, пересчитываются только соотношения растяжения.

**Undo/redo:**
- Стек снимков `MashupProject`: значение — единицы килобайт, 200 шагов.
- Одно перетаскивание = один шаг.
- Между запусками стек не сохраняется.
- Через `UndoManager` SwiftUI: жест встряхивания и кнопки в панели.

### 4.4 Стемы на диске

```
Application Support/Stems/<file_version_id>/
  manifest.json   {"model":"htdemucs-v4-fp32","sampleRate":48000,"frames":11520000,
                   "stems":{"vocals":{"gainDB":0.0},"drums":{"gainDB":0.0},"bass":{"gainDB":1.8},"other":{"gainDB":0.0}}}
  vocals.caf  drums.caf  bass.caf  other.caf     — Opus 128, 48 кГц, стерео
```

Размер стема: `kbps·1000/8·сек + 2·(сек/0,02) + 1000`. 240 с → 3 840 000 + 24 000 + 1 000 = **3 865 000 Б**; 4 стема — **15 460 000 Б** (4× трек). 210 с → 3 382 000 Б; ×4 = **13 528 000 Б**.

### 4.5 C-ABI

```c
// Packages/Analysis/Sources/CAnalysis/include/can.h — не RT, без аллокаций в feed после create
typedef struct can_state can_state;
can_state *can_create(double fs /* 48000 */);
void can_feed(can_state *s, const float *const *ch, int channels, int frames);
typedef struct { double tempo_bpm, tempo_conf, first_downbeat_s, downbeat_conf, key_conf;
                 int meter, key_pc, key_mode /* 0 major, 1 minor */, n_beats; } can_summary;
int can_finish(can_state *s, can_summary *out, uint8_t *blob, size_t blob_cap); // → длина BLOB или −1
void can_destroy(can_state *s);

// Packages/Mashup/Sources/CMashup/include/mx.h — только C; растяжения здесь нет (Swift-шов ниже)
typedef struct mx_master mx_master;                          // RT: process без аллокаций и блокировок
mx_master *mx_master_create(double fs);
void mx_master_process(mx_master *m, float *const *ch, int channels, int frames); // лимитер −1 dBFS
uint64_t mx_master_limiter_hits(const mx_master *m);
```

Растягиватель — Swift-шов, не RT (§10.1, решение 2):

```swift
// Packages/Mashup/Sources/Mashup/Stretch/TimeStretcher.swift
public protocol TimeStretcher: AnyObject {
    var latencyFrames: Int { get }            // задержка выхода, кадры 48 кГц
    var supportsFormants: Bool { get }        // AppleTimePitchStretcher: false
    // источник клипа уже декодирован, стемы просуммированы: 48 кГц стерео float32
    func seek(toSourceFrame: Int64, rate: Double, cents: Double) throws   // предзаливка latencyFrames
    // ровно `frames` кадров выхода; rate = кадры источника / кадры выхода, cents = 100·s
    func render(frames: AVAudioFrameCount, rate: Double, cents: Double, into: AVAudioPCMBuffer) throws
}
public enum StretchQuality: Sendable { case render, preview, scrub }   // overlap 32 / 32 или 8 (S-M3.4) / 8

// …/Stretch/AppleTimePitchStretcher.swift — единственная реализация v1
// свой AVAudioEngine в enableManualRenderingMode(.offline), по одному на активный клип:
//   AVAudioPlayerNode (scheduleBuffer источника) → AVAudioUnitTimePitch(overlap) → mainMixerNode
// render: timePitch.rate = rate; timePitch.pitch = cents; engine.renderOffline(frames, to: buffer)
// rate меняется только между вызовами → смена соотношения ровно на кадре границы такта
public final class AppleTimePitchStretcher: TimeStretcher { /* init(quality: StretchQuality) */ }
```

`ceq.h:22` → `typedef enum { …, EQ_LS1 = 4, EQ_HP = 5, EQ_LP = 6 } eq_kind;`, RBJ HPF/LPF в `eq_design`.

### 4.6 Константы (`Mashup/Constants.swift`)

| Константа | Значение | Откуда |
|---|---|---|
| `autoTempoLimit` | 0,08 | §3.7, [kuartz] |
| `autoTempoSlowOnly` | false (true, если S-M3.3 не пропустит ускорение) | §3.7 |
| `manualTempoLimit` | 0,16 | [zeltor] |
| `autoPitchLimit` | 3 полутона (2, если S-M3.2 не пропустит 3) | §3.7, [kuartz] |
| `pitchPenaltyPerSemitone` | 0,04 | §3.7 |
| веса оценки | 0,40 / 0,30 / 0,15 / 0,15 | §3.7 |
| `vocalOverInstrumentalLU` | +1,0 | AutoBalance |
| `segmentSamples`, `overlap` | 343 980, 0,25 → шаг 257 985 | HTDemucs `apply_model`: `segment` 7,8 с у `htdemucs` × 44 100 |
| `htdemucsSHA256`, `htdemucsBytes` | из `conversion.json` своей конвертации | §3.4 |
| `timePitchOverlap` | рендер 32; превью 32 (или 8 по S-M3.4); скраб 8 | [apple-overlap], §3.8 |
| `stemCapBytes` | 2 000 000 000 | §10.2, вопрос 3 |
| `lookaheadBuffers × frames` | 4 × 4096 (341 мс) | §3.8 |
| `maxLanes`, `maxActiveClips` | 6, 6 | §3.8 |
| `bassSwapCrossoverHz`, `swapBeats` | 150, 1 | [riff] |
| `echo` | 1 доля, 0,55, ФВЧ 200 Гц, хвост 8 долей | G6 |
| `sweep` | 20 000 → 300 Гц, Q 0,9 | G6 |
| `edgeRampMs` | 20 | анти-щелчок |
| `lowConfidence` | темп < 0,35, сильная доля < 0,15, тональность < 0,05 | §3.3 |

---

## 5. Behavior — worked examples

### Example A — вокал «A» (92 BPM, A minor) поверх инструментала «B» (100 BPM, C major), затем переход в припев «A»

**Вход.**
- **«A»:** 210,0 с.
  - Анализ `dsp-1`: 92,0 BPM (conf 0,61), первая сильная доля 0,412 с, 4/4, A minor (r1 0,83; второе место — C major, r2 0,69; conf 0,14).
  - Доля = 60/92 = 0,652174 с, такт = 2,608696 с. Такт n начинается в `0,412 + (n−1)·2,608696`.
- **«B»:** 240,0 с.
  - 100,0 BPM (conf 0,72), первая сильная доля 0,180 с, C major (r1 0,86; второе — A minor, 0,71; conf 0,15).
  - Доля 0,6 с, такт 2,4 с.
- Стемы «A» уже есть: вокал выбран раньше, 36 кусков, 13 528 000 Б.

| Шаг | Что | Вход | Расчёт → результат |
|---|---|---|---|
| 1 | «Подобрать» для «A · вокал», такты 9–16 | 1 000 треков с анализом | «B» на 1-м месте, **75** (расчёт в §3.6); чипы «темп −4 % / +4,3 %», «тон 0 пт», «такты 1–8», «оценка по миксу» |
| 2 | Общий темп | 92 и 100 | √9200 = 95,917 → **96,0 BPM**. Оставить «B» родным нельзя: «A» тогда нужно +8,70 % > 8 %. **A: 96/92 = 1,043478 (+4,35 %)**, растяжение по времени ×0,958333. **B: 96/100 = 0,96 (−4,00 %)**, ×1,041667. Сетка проекта: доля 0,625 с = **30 000 кадров** 48 кГц; такт 2,5 с = 120 000; фраза из 8 тактов — 20,0 с |
| 3 | Тон | A minor = 8A, C major = 8B | d = 0 → **s = 0**, без сдвига. Проверка хромой: h(0) 0,78 — лучшее; h(+2) − 0,08 = 0,33. Без keylock темп сдвинул бы тон: «A» +12·log₂1,043478 = **+0,737 пт**, «B» 12·log₂0,96 = **−0,707 пт**, итого расхождение 1,44 пт. Поэтому растяжение только с сохранением тона |
| 4 | Клип 1 «B · без вокала» (дорожка 1) | in 0,180 (такт 1 B), out 76,980 (такт 33 B) | 76,8 с источника × 1,041667 = **80,0 с = 128 долей**, `atBeat 0`; такт k «B» ложится ровно на такт k проекта. Стемы «B»: `SeparationJob`, 42 куска (§3.4, Example B) |
| 5 | Клип 2 «A · вокал» (дорожка 2) | вокал стема начинается в 21,050 с; такт 9 «A» = 0,412 + 8·2,608696 = 21,281565 с | Затакт 0,2316 с = 0,355 доли A. in = доля перед ним = такт 8, доля 4 = 18,672870 + 3·0,652174 = **20,629392 с**; out = такт 25 «A» = **63,020696 с**. Длина 42,391304 с = 65 долей A → **65 долей проекта = 40,625 с**. Якорь (такт 9 «A») → такт 9 проекта = доля 32 = 20,0 с ⇒ `atBeat 31` (19,375 с), конец — доля 96 (60,0 с). Голос вступает в 19,375 + 0,420608·0,958333 = **19,778 с**: затакт сохранён |
| 6 | Выравнивание «по тактам» | сильная доля 17 «A» найдена в 42,170 с при сетке 42,151130 с | Отрезок такта 16→17: 42,170 − 39,542435 = 2,627565 с → **×0,951450** на этом такте (вместо 0,958333). С постоянным соотношением бочка «A» на такте 17 опоздала бы на 18,9·0,958 = **18,1 мс** против «B»; с маркерами — 0 на каждом такте |
| 7 | AutoBalance | вокал «A» на перекрытии −19,6 LUFS, «B без вокала» на тактах 9–24 −16,2 LUFS | цель +1 LU: g = (−16,2 + 1) − (−19,6) = **+4,4 dB** на клип вокала (в пределах −12…+6); «B» 0 dB |
| 8 | Фейды клипа 2 | конец фразы | fade-out 2 доли (доли 94–96, 58,75–60,0 с), равная мощность; на старте 20 мс анти-щелчка, стем до голоса тих |
| 9 | Клип 3 «A · весь» (дорожка 3), цепочка | припев «A» с такта 41 = 104,759826 с | in = такт 37 = **94,325043 с**, out = такт 49 = **125,629391 с** (12 тактов A = 31,304348 с → 48 долей = **30,0 с**). Такт 41 «A» → такт 33 проекта (80,0 с, граница фразы) ⇒ `atBeat 112` (такт 29, 70,0 с), конец — доля 160 (100,0 с). fade-out 8 долей (95,0–100,0 с) |
| 10 | Советчик перехода 1 → 3 | перекрытие тактов 29–32 | Правило 1: окно кончается на якоре клипа 3 (такт 33). Правило 2: оба покрывают 16 долей, вокал только у «A» → **L = 16 долей = 10,0 с** (70,0–80,0 с). Правило 3: у обоих низы > 0,25 → **обмен баса**. Причина: «16 долей · обмен баса: у B нет вокала, окно кончается на границе фразы (такт 33)» |
| 11 | Обмен баса | LR4 150 Гц | низ «B»: 1 до доли 120 (75,0 с) → 0 к 75,625 с; низ «A»: 0 → 1 на том же отрезке (линейно по амплитуде). Середина и верх: x = (t − 70)/10, g_B = cos(πx/2), g_A = sin(πx/2); при 72,5 с — 0,9239 (−0,69 dB) / 0,3827 (−8,34 dB); при 75,0 с — 0,7071 / 0,7071 (−3,01 dB) |
| 12 | Превью на 75,0 с | 2 активных клипа (вокал кончился в 60,0) | 2 экземпляра `AppleTimePitchStretcher`: «B» rate 0,96, «A» ≈ 1,0435 (по тактам); у «B» 3 стема суммированы до растяжения; запас 341 мс; громкость дорожки 3 слышна сразу |
| 13 | Рендер | проект 100,0 с | офлайн-граф: 4 800 000 кадров float32 стерео → `Caches/Staging/mx_….caf` (38 400 000 Б + заголовок). Лимитер мастера сработал на 0,4 % кадров, макс. 1,8 dB (пики вокала +4,4) |
| 14 | Упаковка | `SourceInfo{pcm, caf, 3072, lossless, 48000}`, ступень «Прозрачно» | `PackDecision` → `.encode(128)`: 1 600 000 + 5 000 пакетов × 2 Б + 1 000 ≈ **1 611 000 Б**. Громкость −15,3 LUFS → `gainDB = min(0, −14 − (−15,3)) = 0` (только ослабление). Анализ `analyzer = 'project'`: 96,0 BPM, сильная доля 0,000 с, conf 1,0; тональность — от инструментала (C major) |
| 15 | В библиотеку | всё выше | одна транзакция `commitVersion`: track «A × B», artist «Миксап», альбома нет (§10.1, решение 6), passport `mashup / mx_01JF…#1`, `file_version{encode, 128, transparent, 1 611 000}`, cover `collage`. Затем трек встаёт в конец плейлиста «Мои миксапы» через API плана 16 (плейлиста нет — создаётся) и пишутся 3 строки `mashup_source`: (A, vocals, 20,629–63,021), (B, drums+bass+other, 0,180–76,980), (A, mix, 94,325–125,629) |
| 16 | Обложка | обложки A и B | коллаж 1200×1200: диагональный раздел, A — верх-лево, B — низ-право; `CoverStore.ingest(…, source: .collage)` → HEIC + миниатюра 200 px, оттенок считает `CoverStore` |

Вариант шага 3 — «B» в D major (10B): d = 2 → точное совпадение номера при s = 7·2 mod 12 = **+2** (A minor → B minor = 10A, параллельная к D major). +2 ≤ 3, поэтому авто-тон сдвигает вокал на +2 пт (`pitch` = +200 цент). Форманты `AVAudioUnitTimePitch` не сохраняет — голос чуть «светлеет»; ±2 обязано пройти S-M3.2. S_key считается по h(+2) − 0,08.

Вариант шага 2 — если S-M3.3 не пропустит ускорение (`autoTempoSlowOnly`): `T*` = 92,0; «B» 92/100 = 0,92 (−8,00 %, ровно на пределе), «A» родной (rate 1). Сетка проекта: доля 0,652174 с, такт 2,608696 с.

### Example B — разделение «B»: куски, чекпоинт, фон, место

| Шаг | Что | Расчёт → результат |
|---|---|---|
| 1 | Проверка места | temp 4 × 10 584 000 × 2 × 4 = 338 688 000 Б + итог 15 460 000 + запас 100 МБ → нужно **≈ 0,45 ГБ**; свободно 31 ГБ → ок |
| 2 | Нарезка | 240 с × 44 100 = 10 584 000 кадров; шаг 257 985 → ⌈10 584 000 / 257 985⌉ = ⌈41,03⌉ = **42 куска**; последний начинается с 10 577 385 и дополнен нулями |
| 3 | Передний план | Оценка до S-M1: ≈ 1,2 с на кусок на GPU («меньше минуты» на 4 минуты [reddit-htd]) → ≈ 50 с. Прогресс «Разделяю «B»: 18 из 42», время до конца по среднему за последние 5 кусков |
| 4 | Уход в фон после куска 17, музыка не играет | `beginBackgroundTask`: кусок 18 доделывается, `final_frames = 19 × 257 985 = 4 901 715`, `paused` |
| 5 | Возврат | пересчитать кусок 18 (хвост 85 995 кадров), продолжить с 19; лишняя работа — 1 кусок ≈ 1,2 с |
| 6 | Нагрев | `thermalState = .serious` на куске 30 → пауза между кусками, подпись «Телефон нагрелся — продолжу, когда остынет»; `.fair` → продолжение |
| 7 | Итог | пики: вокал −2,1, ударные −0,4, **бас +0,8**, остальное −1,6 dBFS → бас пишется с −1,8 dB, в манифесте `bass.gainDB = 1.8`; 4 × OpusEncoder(128) → 4 × 3 865 000 = **15 460 000 Б**; temp удалён; `pinned = 1` (проект «A × B») |

### Example C — отказы

| Ситуация | Что видит пользователь | Состояние |
|---|---|---|
| Модели нет | «Для разделения нужна модель (≈ 170 МБ, однажды).» Кнопки «Скачать модель» (когда есть адрес, §10.2) и «Импорт модели…». Без модели клипы «Вокал»/«Без вокала» недоступны, «Весь трек» работает | `stem_set` не создаётся |
| SHA-256 модели не совпал (загрузка или импорт) | «Файл модели не совпал с ожидаемым (контрольная сумма). Скачать заново?» | файл удалён, модель не ставится |
| `MLModel` не загрузилась или ошибка Core ML | «Не получилось разделить «B»: ошибка модели (код …). Повторить?» | `failed`, `coreml_error`, temp сохранён |
| Нет памяти | «Не хватает памяти для разделения. Закройте другие приложения и повторите.» | `failed`, `no_memory` |
| GPU отозван посреди куска | кусок перезапускается после возврата; повторилось на переднем плане → `failed` | `gpu_revoked` |
| Анализ не нашёл темп (conf < 0,35) у «A» | клип без сетки: «Доли не найдены — клип без привязки к сетке», warp `.none`, «Подобрать» по темпу недоступно, по тону — да | `tempo_bpm` = NULL |
| Источник удалён из библиотеки | клип красный и молчит: «Трек удалён». Рендер заблокирован: «Уберите или замените 1 клип». Стемы удаляются вместе с треком | проект не трогается |
| Перепаковка источника (новая `file_version`) | клип переводится на новую версию, если длительность совпадает ±50 мс; стемы старой версии недействительны → «Разделить заново (≈ 50 с)» | старые стемы — в очистку |
| Рендер упал (место, кодер) | «Не сохранилось: мало места (нужно 45 МБ)» | `Staging` очищен, трек не создан |
| Сильное растяжение +12 % вручную | жёлтая метка «Сильное растяжение — возможны артефакты»; дальше ±16 % слайдер не идёт | — |

### Example D — цепочка с разным темпом: «A» (96 в проекте) → «C» (128) эхом

Вариант конца Example A: вместо fade-out клипа 3 цепочка продолжается треком «C» (128 BPM, родной). Проект идёт на 96,0 BPM. «C» нужно 128/96 = +33 % > 16 %, поэтому советчик ставит **ступень темпа** на такте 41 (`TempoMap.steps += {atBar: 41, bpm: 128.0}`) и вид **«эхо»**:
- клип 3 «A · весь» срезается на сильной доле такта 41 (100,0 с);
- задержка = 1 доля **старого** темпа = 0,625 с, обратная связь 0,55 (−5,19 dB на повтор), ФВЧ 200 Гц в петле;
- 8 повторов → −41,5 dB за **5,0 с** (8 долей);
- «C» вступает на такте 41 родным темпом (доля 0,46875 с, растяжение 0 %);
- хвост эха вне сетки «C» тих и отфильтрован снизу.

Плавная рампа темпа — вторая волна.

---

## 6. Edge cases & failure modes

### 6.1 Случаи и исходы

| Случай | Исход |
|---|---|
| Флаг выключен при открытом редакторе | редактор закрывается после автосохранения; проекты и стемы остаются; в «Экспериментах» есть «Удалить стемы (0,46 ГБ)» |
| Проект ссылается на стемы, вытесненные из кэша | (не должно случиться: закреплены) клип помечен «Стемы удалены — разделить заново» |
| Два проекта используют одни стемы | `pinned` считается по ссылкам; снятие одного не открепляет |
| Источник 44,1 кГц AAC passthrough | декод через `AVAudioFile` + `AVAudioConverter` → 48 кГц в `ClipRenderer` (как PCM48); форматы плееров движка — всегда 48 кГц стерео, переподключений на стыках нет |
| Моно-источник | стемы стерео (HTDemucs стерео): моно дублируется на входе |
| Источник короче куска (< 7,8 с) | 1 кусок, дополнение нулями |
| Клипы перекрываются в одной дорожке | запрещено: перетаскивание останавливается на соседе, предлагается «На новую дорожку» |
| > 6 активных клипов в момент времени | превью играет первые 6 по порядку дорожек, подпись «Превью: 6 из 7 клипов; в файле — все»; рендер — все |
| Ступень темпа внутри клипа | соотношение клипа пересчитывается по карте; warp-маркеры остаются на тактах |
| Перерыв (звонок) во время превью | движок на паузе, как в 10b («Решения» 8) |
| Смена выхода (AirPods → динамик) | `AVAudioEngineConfigurationChange` → переподключение, продолжение с той же доли |
| Аудиосессия занята другим приложением | «▶» показывает «Звук занят другим приложением» |
| Нет `track_analysis` у старого трека | анализ по требованию ≈ 1 с с прогрессом; «Подобрать» помечает «12 треков ещё не проанализированы» |
| Повторный анализ | только явной командой «Переанализировать» в инспекторе; предупреждение «Сбросит ручные правки доли» |
| Рендер очень длинного проекта (> 20 мин) | разрешён; оценка места до старта: float32 temp 20 · 60 · 48 000 · 8 Б = 460,8 МБ |
| Приложение убито во время рендера | `Staging` чистит `StartupSweep`, трек не появляется; проект цел |

### 6.2 Риски

| № | Риск | Вероятность / цена | Что делаем |
|---|---|---|---|
| 1 | HTDemucs на iPhone 17 Pro медленнее порога или нестабилен на GPU (FP16-переполнения, разные числа на GPU) | средняя / высокая | S-M1.1 и S-M1.3 до кода; запасные варианты — `.cpuOnly` и другие настройки своей конвертации; иначе решение пользователя: v1 без стемов или медленнее (§10.2, вопрос 5) |
| 2 | Фон: без нашей музыки работа встаёт; CPU в фоне в 12–21 раз медленнее | высокая / средняя | Честная пауза с чекпоинтом. Работа в фоне только под нашу музыку, если S-M1.5 подтвердит |
| 3 | Память ≈ 1 ГБ в фоне — jetsam | средняя / средняя | Проверка памяти до старта; в фоне только CPU; чекпоинт делает убийство дешёвым |
| 4 | Нагрев при пакетном разделении | средняя / низкая | Пауза между кусками; одна задача за раз |
| 5 | Место: стемы 4× трек + temp 0,34 ГБ | высокая / средняя | Лимит 2 ГБ, LRU, закрепление, проверка места до старта, экран хранилища |
| 6 | Доли и тональность своим DSP хуже ML (тональность ~61 MIREX на трудном наборе). Размеченного набора нет, поэтому S-M2 проверяет только стоимость и слух на 5–8 треках: **ошибки анализа всплывут позже, в работе** | высокая / средняя | Кнопки ×2, ÷2 и сдвиг сильной доли; ручные правки переживают повторный анализ; тон в «Подобрать» проверяется хромой фразы, а не меткой; при низкой уверенности — честная подпись (§3.3). ML-трекер — только новым решением пользователя |
| 7 | Растяжение только системное: `AVAudioUnitTimePitch` хуже при ускорении (дребезг при rate > 1 [forum-769240]) и не сохраняет форманты при сдвиге тона | средняя / средняя | S-M3 на слух до фазы 2; готовые запасные правила — авто-темп только вниз, авто-тон ±2; шов `TimeStretcher` — другой растягиватель только с согласия пользователя (§10.1, решение 2) |
| 8 | Повторное кодирование: исходник Opus → стем Opus 128 → рендер Opus 128 (3 поколения) | средняя / низкая | S-M1.4 и S-M3.3 слушают фрагменты из стемов Opus 128, то есть уже с поколениями кодирования; запасной вариант — стемы 160 kbps (+25 % места) |
| 9 | Предпросмотр ≠ файл | низкая / средняя | Один граф в двух режимах + нуль-тест ≥ 60 dB (§7.1) |
| 10 | Синхронизация нескольких `AVAudioPlayerNode` | низкая / высокая | Общий `hostTime`-якорь; тест взаимной корреляции = 0 кадров |
| 11 | Загрузки и лицензии | — | Разрешено только: чекпоинт Meta (MIT) и временное окружение Python на Mac, которое удаляется после конвертации (§10.1, решение 1). Готовая сборка HF, Signalsmith, MUSDB18, Mel-Band RoFormer не скачиваются; скрипт конвертации свой |
| 12 | Миксапы зависят от плана 16 (плейлисты, корень «Моё» списком, миграция v3) | — | План «Миксапы» идёт после 10b и 16; номер своей миграции берёт следующий свободный (v5: v4 занял план 13 — тексты песен); строка «Миксапы» и плейлист «Мои миксапы» — поверх API плана 16 |
| 13 | iOS 27 у пользователя появится позже — Music Understanding недоступен | — | v1 не зависит от iOS 27; шов `analyzer` |
| 14 | Не решено, где лежит модель для «Скачать модель» | средняя / низкая | Импорт из «Файлов»/Finder с той же проверкой SHA-256 работает без адреса; кнопка включается, когда пользователь выберет хостинг (§10.2, вопрос 1) |
| 15 | Своя конвертация не совпадёт с PyTorch (численность GPU, преобразование операций) | средняя / высокая | S-M1.3 сверяет ≥ 60 dB на кусках и целых треках до кода; эталон записан до удаления окружения |

---

## 7. Testing strategy

### 7.1 Юнит-тесты (`swift test` на Mac, без сети)

- **Analysis** (синтетика генерируется в тестах, как `DiagnosticSignals`):
  - клик-треки 92 / 100 / 128 / 174 BPM → темп ±0,1 BPM, F долей = 1,0, сильная доля по акценту;
  - каденции I–IV–V–I в C major и A minor → тональность точно; параллельные — в «совместимо»;
  - тишина и белый шум → `tempo_bpm = NULL` (честно, в отличие от [kou]);
  - кодек BLOB: туда-обратно бит в бит; размер для 240 с, 100 BPM = 58 434 Б.
- **Packer** (наблюдатель): каждая ветка (remux, passthrough, encode) отдаёт наблюдателю ровно столько кадров, сколько видит `LoudnessMeter`.
- **Модель:**
  - JSON v1 туда-обратно;
  - неизвестная версия → только чтение;
  - повреждённый JSON → ошибка без перезаписи;
  - позиции в долях переживают смену темпа.
- **Прилипание и выравнивание:**
  - Example A шаги 4–6 числами: `atBeat 31`, конец доли 96, ×0,951450 на такте 16→17;
  - затакт 19,778 с.
- **Умная помощь:**
  - оценка «B» = 75 при входах §3.6;
  - таблица Камелота: для всех 144 пар минимальный |s| ≤ 2 до совместимой, точная в пределах ±3 — 7/12;
  - T* = 96,0 для (92, 100); исключение для ударных: вокал 98 + инструментал 100 → T* = 100 (вокал +2,04 %, ударные родные);
  - советчик: Example A шаг 10 → (16, bassSwap); оба с вокалом → echo ≤ 8; +33 % → ступень + echo.
- **CMashup:**
  - сумма LR4 ровная ±0,1 dB на 20 Гц–20 кГц;
  - равная мощность g_A² + g_B² = 1 ± 1e-6;
  - хвост эха −41,5 dB через 8 долей;
  - `mx_master`: статическая кривая совпадает с `eq_limiter_static_gr_db` ±0,01 dB.
- **Растягиватель** (`AppleTimePitchStretcher` на Mac):
  - длина выхода ровно заказанная; атаки клик-трека ±5 мс от расчёта при rate 1,043478 и 0,96, без накопления за 16 тактов;
  - тон синуса ±1 цент при +200 цент;
  - тестовая реализация `TimeStretcher` (тождество) проходит те же тесты `ClipRenderer` — шов не завязан на Apple.
- **ChunkPlan:**
  - 240 с → 42 куска, 210 с → 36;
  - сумма треугольных весов в перекрытии = 1;
  - продолжение с куска k на «модели-заглушке» (тождество × 0,5 — проверяет обвязку, не модель) совпадает с непрерывным прогоном бит в бит.
- **Движок** (на выводе Mac с громкостью 0, как в 10b):
  - два плеера с клик-треками: лаг взаимной корреляции = 0 кадров;
  - нуль-тест превью (`installTap`) против офлайн-рендера ≥ 60 dB (одинаковый overlap растягивателя);
  - правка гейна клипа слышна ≤ 0,4 с;
  - mute ≤ 20 мс.
- **RT:** `Tools/check-rt-symbols.sh` + `mx_master.c` — только разрешённые символы.

### 7.2 Спайки фазы 0

S-M1, S-M2, S-M3 — таблица §3.9, итог в `docs/superpowers/results/sm-mashup-spikes.md`.

### 7.3 На iPhone 17 Pro (iOS 26.0), сборка Release поверх установленной (библиотеку не удалять)

1. Флаг выкл. → строки «Миксапы» в корне «Моё» нет; вкл. → есть, открывает список проектов; выкл. → проекты целы.
2. Example A вживую на двух треках библиотеки: «Подобрать», разделение, расстановка, переход, рендер. Трек появляется в «Плейлисты → Мои миксапы» и в «Недавно добавленные» с коллажем; в «Информация о треке» — источники.
3. Разделение с уходом в фон: (а) без музыки — пауза и продолжение; (б) под музыку — работает дальше (если S-M1.5 PASS).
4. Прерывание звонком, смена выхода, блокировка экрана во время превью.
5. VoiceOver: пройти Example A без зрения (§9.2, «Доступность»).
6. Хранилище стемов: лимит, вытеснение незакреплённых, «Удалить стемы».
7. Рендер → воспроизведение через библиотечный движок 10b: громкость −14 LUFS не превышена; склейка с соседним треком без паузы.
8. Модель: импорт из «Файлов» и (когда будет адрес) «Скачать модель»; испорченный файл отвергается по SHA-256; после установки — разделение «B».

---

## 8. Constraints honored

| Правило | Как выполнено |
|---|---|
| «"склеить" новый трек из тех что есть в библиотеке» | клипы ссылаются на треки и стемы библиотеки; рендер — новый трек через `commitVersion` |
| «двигать их куски» | шкала: перетаскивание, обрезка, разрезание, дорожки, прилипание (G4, G9) |
| «помощь в матчинге кусков умную» | сочетаемость, «Подобрать», AutoAlign по сильным долям, авто-темп ±8 %, авто-тон ±3, AutoBalance (§3.7) |
| «и переходам» | 5 видов, советчик с длиной в долях и причиной (G6, §3.7) |
| Ответ 1: и цепочка, и слои | одна модель: дорожки + переходы между клипами разных дорожек (Example A: слой шаги 4–8, цепочка шаги 9–11) |
| Ответ 2: стемы в v1 | HTDemucs на устройстве, 4 стема, честные отказы (G2, §3.4) |
| Ответ 3: после 10b | превью и рендер на примитивах 10b: `PLRenderUnit`, `scheduleBuffer`, якорь, `EQNode` |
| Экспериментальная функция | флаг в «Настройках», по умолчанию выкл.; без флага кода миксапов в работе нет (`MashupController` ленивый) |
| Без заглушек и подделок (core spec §8) | нет «вокала» вычитанием центра; нет сетки при неуверенности; нет «тихого» перехода на худшую модель |
| Громкость трека только ослабляет | рендер проходит `Packer`: `gainDB = min(0, −14 − I)` |
| Бесплатный Apple ID | Core ML, фоновые режимы `audio` и `processing` — без платных entitlement; GPU в фоне и Background Inference не требуются |
| Swift 6, iOS 26.0, RT на C | RT-мастер на C, проверка символов; растяжение вне RT; модели `Sendable` |
| Пакеты тестируются на Mac | `Analysis`, `Mashup` — `swift test` (§7.1) |
| Анализ общий с планами 11 и 12 | `track_analysis` + BLOB (энергия 50 Гц, доли, тональность) |
| Звук пользователя никуда не уходит | всё на устройстве; модель скачивается один раз, звук не загружается |
| Загрузки — только разрешённые пользователем (2026-12-06) | чекпоинт Meta и временное окружение Python на Mac (удаляется после конвертации); готовая сборка HF, Signalsmith, MUSDB18, Mel-Band RoFormer, Beat This! не скачиваются; растяжение — системный `AVAudioUnitTimePitch` (§10.1) |
| Коммиты без строки Co-Authored-By | так и коммитим |

---

## 9. Scope & roadmap

**Место в дорожной карте:** новый план «Миксапы» после 10b и 16 (плейлисты и корень «Моё» списком); номер даст дорожная карта. `Packages/Analysis` строится в его фазе 1, если план 11 или 12 не сделает этого раньше. Тогда фаза 1 сводится к проверке, что пакет даёт поля §4.2.

### 9.1 Фазы

1. **Фаза 0 — спайки** S-M1, S-M2, S-M3 (§3.9), ~2–3 дня, параллельно. Перед S-M1 — конвертация модели на Mac и запись эталона (§3.4); загрузки — только разрешённые (§10.1, решение 1). Слуховые проверки S-M1.4, S-M2.2, S-M3.2 и S-M3.3 — с пользователем.
   - S-M1 блокирует фазу 3.
   - S-M2 блокирует фазу 4 и прилипание.
   - S-M3 блокирует растяжение в фазе 2 и задаёт пределы авто-темпа и авто-тона для фазы 4.
2. **Фаза 1 — анализ:** `Packages/Analysis`, наблюдатель в `Packer`, миграция v5 (после v4 плана 13), фоновый догон старых треков, кнопки правки. Польза для планов 11 и 12 и без миксапов.
3. **Фаза 2 — редактор и звук без стемов:**
   - модель, хранилище, undo;
   - флаг, список проектов;
   - шкала с клипами «весь трек»;
   - движок превью, рендер в библиотеку, коллаж, источники.
   
   Цепочка (мегамикс) работает уже здесь.
4. **Фаза 3 — стемы:** `StemStore`, `SeparationJob`, `HTDemucsRunner`, `ModelStore` (импорт из «Файлов»; «Скачать модель», когда будет адрес; SHA-256), фон и нагрев, экран хранилища; выбор стемов в инспекторе.
5. **Фаза 4 — умная помощь:** сочетаемость, «Подобрать», AutoAlign, AutoBalance, советчик и выбор переходов.
6. **Фаза 5 — устройство:** чек-лист §7.3, итоги.

### 9.2 Экран (G9)

- **Вход.**
  - «Настройки» → новая секция «Эксперименты» (`ExperimentsSection.swift`, ключ `SettingsKey<Bool>("experiments.enabled")`, по умолчанию `false`). Переключатель «Экспериментальные функции», подпись «Миксапы: склейка новых треков из библиотеки. Может работать медленно и с ошибками.»
  - При включённом флаге: строка «Стемы: 0,46 ГБ из 2 ГБ» → экран хранилища; строка «Модель разделения: не установлена / ≈ 170 МБ» с «Скачать модель», «Импорт модели…» и «Удалить модель».
  - В корневом списке «Моё» (план 16: «Мне нравится», «Плейлисты», «Альбомы», «Треки», ниже «Недавно добавленные») появляется строка **«Миксапы»** — после «Треки», с числом проектов. Тап открывает список проектов в стеке «Моё». Флаг выключен — строки нет.
  - Почему так:
    - «Моё» — место для своего контента, а миксап сделан из библиотеки и возвращается в неё;
    - строка, открывающая свой экран, — та навигация, которую вводит план 16 для всего «Моё»;
    - пятая вкладка размыла бы `TabView` (`RootView.swift:12–15`);
    - флаг живёт в «Настройках», как все переключатели (секция в своём файле, `SettingsView.swift:3–13`).
- **Список проектов.**
  - Строка проекта: название, длина, «96 BPM · 3 дорожки», правка «вчера», метка «В библиотеке», если есть рендер.
  - «+» → выбор треков из библиотеки (несколько) → проект с авто-темпом и дорожкой на трек.
  - Свайп — удалить проект (треки-рендеры остаются).
  - Внизу — фоновые задачи разделения с прогрессом.
- **Редактор** (`fullScreenCover`, портрет; ландшафт — если разрешит Info.plist, ключа ориентаций сейчас нет, проверить на устройстве).
  - Верх: «Готово», название, undo/redo, «▶/■», «Сохранить в библиотеку».
  - Линейка «такт.доля» с номерами тактов и плейхедом. Тап — перемотка, перетаскивание — скраб.
  - Дорожки: шапка 64 pt слева закреплена (имя, M, S, громкость по долгому нажатию).
  - Клипы — скруглённые прямоугольники с волной (пики из `Caches/Peaks`), цветом оттенка обложки, бейджем стема («Вокал», «Без вокала», «Ударные»…) и чипами «+4,3 %», «0 пт».
  - Ромб на стыке — переход.
  - Масштаб щипком: 4–160 pt на долю, по умолчанию 24 (такт = 96 pt).
  - Режим прилипания: «Такт / Доля / 1/16 / Выкл».
- **Жесты.**
  - Тап — выделить.
  - Перетаскивание выделенного — сдвиг; невыделенного или пустого места — прокрутка.
  - Края выделенного (зона 44 pt) — обрезка: in/out прилипают к долям источника.
  - Двойной тап — инспектор.
  - Долгое нажатие — меню: «Разрезать по плейхеду», «Дублировать», «На новую дорожку», «Подобрать пару», «Стемы ▸», «Удалить».
- **Инспектор клипа** (шторка, средний detent):
  - Источник и стемы: «Весь трек / Вокал / Без вокала / Ударные / Бас / Остальное», можно несколько.
  - Громкость −24…+6.
  - Фейды в долях с кривой.
  - Темп: «92 → 96 BPM (+4,35 %)», «Авто / вручную».
  - Тон −3…+3 (−2…+2, если так решит S-M3.2; вручную до ±12). Переключателя «Сохранять форманты» нет: `AVAudioUnitTimePitch` их не сохраняет; он появится, только если пользователь разрешит другой растягиватель (§10.1, решение 2).
  - Срез НЧ, срез ВЧ.
  - Выравнивание «По тактам / Постоянный темп».
  - Правка анализа: «Темп ×2», «Темп ÷2», «Сильная доля ← / →» (сдвиг на долю).
  - «Разделить» с оценкой времени.
- **«Подобрать»:**
  - выбор роли («Ищу инструментал под этот вокал» / «Ищу вокал под этот бит» / «Следующий трек для цепочки»);
  - топ-10 с оценкой и чипами;
  - ▶ превью 8 тактов (с честной подписью до разделения);
  - «Взять»;
  - секция «Вне авто-пределов».
- **Выбор перехода:** сегменты «Срез / Кроссфейд / Обмен баса / Фильтр / Эхо», длина 1–32 доли, совет с причиной выделен, ▶ ±8 долей вокруг.
- **Доступность.**
  - Клип — элемент VoiceOver, например: «B, без вокала, такты 1–32, темп минус 4 процента».
  - Регулировка вверх и вниз — сдвиг на такт.
  - Действия: «Сдвинуть на долю вперёд/назад», «Обрезать начало/конец на долю», «Разрезать», «Удалить», «Инспектор».
  - Цвет не единственный признак: бейдж стема — текстом.
  - Dynamic Type в шапках, инспекторе и списках.
  - Цели касания ≥ 44 pt.
  - Reduce Motion: плейхед без сглаженной прокрутки.

---

## 10. Решения пользователя и открытые вопросы

### 10.1 Решения пользователя

Решения 1–5 — ответы 2026-12-06 на вопросы о загрузках и шлюзах; 6–7 — из первой правки спеки.

1. **Загрузки — только разрешённое.** Чего нет в строках «разрешено», то не скачивается; новая загрузка — новое решение пользователя.

   | Что | Решение | Откуда, размер | Зачем |
   |---|---|---|---|
   | Официальный чекпоинт HTDemucs v4 от Meta `955717e8-8726e21a.th` | **разрешено** | https://dl.fbaipublicfiles.com/demucs/hybrid_transformer/955717e8-8726e21a.th; размер сверить HEAD-запросом | своя конвертация в Core ML (§3.4) |
   | Временное окружение Python на Mac: `torch`, `demucs`, `coremltools` | **разрешено**, удаляется после конвертации | PyPI, ≈ 2–4 ГБ | конвертация и эталон для S-M1.3 |
   | Готовая Core ML-сборка HTDemucs с HuggingFace [HF-mlboy] | **нельзя** | — | модель — только своя конвертация |
   | Signalsmith Stretch | **нельзя** | — | растяжение — `AVAudioUnitTimePitch` (решение 2) |
   | MUSDB18 (7-секундные фрагменты и HQ) | **нельзя** | — | качество S-M1 — без датасета (решение 3) |
   | Mel-Band RoFormer Kim | **нельзя** | — | запасной модели нет (решение 3) |

   Отсюда же: чужие скрипты конвертации [dexxdean]/[john-rocky] и Beat This! не скачиваются — скрипт конвертации свой, анализ — свой DSP.

2. **Растягиватель — системный `AVAudioUnitTimePitch`**, в превью и в офлайн-рендере (§3.5, §4.5).
   - Сравнения с Signalsmith нет. S-M3 проверяет только его: ±2/±3 полутона и ±8 % темпа — объективные замеры плюс слух пользователя (§3.9).
   - Шов `TimeStretcher` оставлен: другой растягиватель можно подставить позже, только с согласия пользователя.
3. **Качество разделения — без MUSDB18.**
   - Порог «медиана SDR вокала ≥ 7,0 dB» снят.
   - Вместо него S-M1.3 — точность своей конвертации: Core ML на iPhone против официальной PyTorch-модели на Mac на одном входе, ≥ 60 dB SNR по каждому стему. И S-M1.4 — слух пользователя.
   - Пороги времени, памяти, нагрева и продолжения после чекпоинта остаются (S-M1.1, S-M1.2, S-M1.5–S-M1.7).
   - Запасной модели (Mel-Band RoFormer) нет. Если качество не пройдёт — честное решение «v1 без стемов или медленнее» возвращается пользователю (§10.2, вопрос 5).
4. **Доставка модели — кнопка «Скачать модель» в приложении с проверкой SHA-256** (§3.4). Где лежит файл — открытый вопрос (§10.2, вопрос 1).
5. **Размеченного набора нет.**
   - Числовые пороги S-M2 (Acc1/Acc2 темпа, F-мера долей, MIREX тональности) сняты.
   - S-M2 = стоимость (≤ 1,5 с на 4-минутный трек и ≤ 10 % к упаковке) + проверка на слух на 5–8 треках пользователя: клик по найденной сетке поверх трека; показанная тональность против услышанной.
   - Риск принят: ошибки анализа всплывут позже, в работе (§6.2, риск 6).
6. **«Мои миксапы» — обычный плейлист плана 16, альбома нет.**
   - Плейлисты, «Мне нравится» и корень «Моё» строит план 16; план 09 только импортирует в них.
   - Первый рендер создаёт плейлист «Мои миксапы», если его нет; его id хранится в `SettingsKey<String>("mashups.playlistID")`. Переименовали — рендеры идут в него же. Удалили — следующий рендер создаёт новый.
   - Альбом «Мои миксапы» у исполнителя «Миксап» не заводится. Когда плейлисты есть, он только дублирует плейлист, засоряет «Альбомы» ненастоящим альбомом и превращает миксапы в «Недавно добавленных» в одну плитку-альбом. Найти миксапы и так можно трижды: плейлист, строка «Миксапы» (метка «В библиотеке» у проекта) и исполнитель «Миксап».
7. **Вход — строка «Миксапы» в корне «Моё» (план 16)**, видна только при включённом «Эксперименты» → «Экспериментальные функции»; сегмента нет (§9.2).

### 10.2 Открыто

1. **Где лежит модель для кнопки «Скачать модель».**
   - (а) Свой сервер пользователя. Файл туда кладётся только с его согласия; адрес и SHA-256 — константы сборки.
   - (б) Запасной путь, работает и без адреса: файл копируется через «Файлы» или Finder в `Documents` приложения (общий доступ уже включён, `project.yml:90`); приложение сверяет SHA-256 и переносит модель в `Application Support/Models`.

   До решения фаза 3 делает (б); кнопка «Скачать модель» включается, как только появится адрес.
2. **Обновлять ли iPhone до iOS 27.** Откроет Music Understanding как второй анализатор: секции и фразы, сверка долей. Для v1 не нужно; рекомендую оставить вне v1.
3. **Хранилище стемов:** лимит 2 ГБ (≈ 129 треков) и Opus 128. Альтернатива — 160 kbps (+25 % места) против трёх поколений кодирования (§6.2, риск 8).
4. **Повторный рендер проекта:** заменять прошлый трек (новая версия того же трека — нужен API версий из плана 07) или создавать новый с «(2)» и предлагать удалить старый. Рекомендую второе для v1.
5. **Если S-M1 не пройдёт** — время > 300 с на 4 минуты, точность конвертации < 60 dB, которую не исправят настройки, или «не годится» на слух: выпустить v1 без стемов (только «весь трек») или принять медленнее (`.cpuOnly`, паузы в фоне, `shifts = 2` ради качества). Запасной модели нет. Рекомендую решать по цифрам S-M1; решение за пользователем.
6. **Пределы по итогам S-M3** задают ответы пользователя на слух: авто-тон ±3 или ±2; ускорение разрешено или авто-темп только замедляет (§3.7). Код готов к обоим вариантам (`autoPitchLimit`, `autoTempoSlowOnly`, §4.6).
