# Эквалайзер «Пластинки»: исследование методик, движка и гайд-теста

Дата: 2026-12-06. Статус: исследование, кода нет. Это вход для дизайн-спеки.

Контекст. Приложение для одного пользователя: Swift 6, iOS 26+, бесплатная подпись Personal Team. Воспроизведение идёт через `AVQueuePlayer`:

- локальные файлы — Opus в CAF, gapless через `pakt`;
- громкость трека — через `AVAudioMix` (только volume);
- стримы — прогрессивный HTTP AAC/MP4 (YouTube itag 140), не HLS;
- lossless не слушается.

Обозначения:

- **[не проверено]** — факт не подтверждён первоисточником или требует проверки на устройстве;
- *[вывод]* — моё инженерное заключение, а не цитата источника.

---

## 1. Кратко: что рекомендую

1. **Движок.** Оставить `AVQueuePlayer`. На каждый `AVPlayerItem` повесить `MTAudioProcessingTap` с флагом `PreEffects` через `AVMutableAudioMixInputParameters.audioTapProcessor`.
   - Внутри tap — своё DSP-ядро на C (или на Swift с unsafe-указателями) поверх `vDSP_biquadm`: стерео, до 16 biquad-секций на канал.
   - Коэффициенты считаются по RBJ Cookbook для частоты дискретизации из `processingFormat`. Для Opus это 48 kHz, для itag 140 — 44.1 kHz.
   - Громкость трека (loudness gain) перенести из `AVAudioMix.volume` внутрь tap. Так усиление выстраивается детерминированно и лимитер видит итоговый уровень.
   - Перед реализацией обязателен спайк из 4 проверок: gapless с tap, tap на прогрессивном AAC, задержка смены параметров, утечки и время жизни tap.
2. **Порядок цепочки:** громкость трека → вкусовой слой (bass shelf 105 Hz, treble shelf ~3 kHz, опционально широкий пик середины) → тонкомпенсация от громкости → [crossfeed, только наушники, по умолчанию выключен] → коррекция наушников AutoEQ (до 10 фильтров, раздельно по ушам) → баланс → авто-преамп → защитный лимитер с нулевой задержкой, потолок −1 dBFS.
   - Изменения параметров без щелчков: `vDSP_biquadm_SetTargetsSingle` (поэлементная интерполяция коэффициентов) плюс рампа усиления 20–50 мс.
3. **Пресеты по маршруту.** Профиль привязывается к `portType + uid` выхода, `portName` служит подписью.
   - `.carAudio` (CarPlay) определяется без entitlement и сразу получает профиль «Машина».
   - Bluetooth-магнитолу система показывает как обычный `.bluetoothA2DP`, поэтому пользователь один раз помечает такое устройство: «это машина».
   - Запасной вариант: профиль по умолчанию для `portType`, затем Flat.
   - Переключение срабатывает по `AVAudioSession.routeChangeNotification`, с кроссфейдом около 30 мс.
4. **Гайд-тест для наушников** — двухслойный, по модели Sonarworks и Olive: объективная коррекция плюс выученный вкус.
   - Шаг 1: выбор модели и загрузка коррекции AutoEQ. Для AirPods Pro 2, AirPods Max и AirPods 4 готовые профили есть.
   - Шаг 2: попарный A/B с байесовской оптимизацией предпочтений (GP-preference и Expected Improvement, как в Widex SoundSense Learn и IHAPS).
   - Базовый режим — 2 оси (bass shelf −6…+10 dB, treble shelf −6…+6 dB), 12 сравнений, около 5 минут. Расширенный — 3 оси (+ середина ±4 dB), около 20 сравнений, около 8 минут.
   - Ответ — шкала степени предпочтения (degree of preference). По IHAPS она требует меньше проб, чем вынужденный выбор.
   - Стимулы: 3 музыкальных отрывка по 8–12 с из библиотеки самого пользователя. Варианты рендерятся офлайн и выравниваются по громкости ITU-R BS.1770 с точностью до 0.1 dB.
   - Переключение A↔B мгновенное, с кроссфейдом около 15 мс. Для этого тест идёт в отдельном `AVAudioEngine`-стенде с тем же DSP-ядром.
5. **Машина** — тот же A/B на стоянке, на типичной громкости, с эквалайзером магнитолы в нейтрали.
   - Диапазон баса шире: −6…+12 dB. В исследовании Nissan (AES 139, Dennis) слушатели в среднем предпочли около +13 dB баса и −2 dB верха относительно «плоского».
   - Около 12 сравнений.
   - Опциональный RTA через микрофон iPhone годится только для грубых широкополосных трендов: не больше 3–5 фильтров, только срезы пиков. Причины: спад микрофона −3 dB около 50 Hz, а на CarPlay открытие микрофона может перевести машину в «голосовой» контекст [не проверено].
6. **Тонкомпенсация.** Полочный фильтр в духе Fierro, Rämö и Välimäki (SMC 2019): низкий shelf первого порядка около 122 Hz, точность ±1 dB относительно ISO 226.
   - Управляется `AVAudioSession.outputVolume` относительно эталонной громкости, которую пользователь калибрует для каждого маршрута.
   - ISO 226:2023 отличается от версии 2003 не более чем на 0.6 dB, так что брать можно любую.
   - В наушниках выключена по умолчанию, включается тумблером. В машине выключена совсем: регулятор громкости магнитолы приложению не виден.
7. **Слух.** Собственный тест порогов не делать: без калибровки SD около 8 dB, только 67% измерений укладываются в ±10 dB.
   - Опционально читать `HKAudiogramSample` из HealthKit. Capability доступна для Personal Team, а аудиограмма может быть сделана Apple Hearing Test на AirPods Pro 2.
   - Предупреждать о двойной компенсации, если включены Headphone Accommodations / Media Assist.
8. **Запас и клиппинг.** Авто-преамп = −(максимальный подъём суммарной кривой). Точнее — по пику трека: `max(0, peak + trackGain + maxBoost − ceiling)`, если `pakt` хранит пик.
   - Bypass выровнен по уровню (bypass с тем же преампом). Иначе громкий bypass нечестно «выигрывает» A/B: разница около 1 dB уже смещает выбор в пользу громкого.
9. **Чего не делать:** 31-полосный графический эквалайзер как основной интерфейс, «3D/виртуализатор/реверб», жанровые пресеты, «bass boost».
   - Crossfeed — только опцией: доказательства того, что его предпочитают, слабые.
   - Динамический EQ и многополосная компрессия — на потом.

---

## 2. Методики: сравнение

### 2.0 Сводная таблица

| Методика | Что даёт | Время пользователя | Доказательность | Применимость к «Пластинке» | Вердикт |
|---|---|---|---|---|---|
| 1a. Свой тест порогов (Mimi, Samsung, Békésy) | Кривая порогов по ушам → усиление «слабых» частот | 1–6 мин | Хорошая только для калиброванных систем. Без калибровки SD ≈ 8 dB, у uHear ошибки > 14 dB в шумной комнате | Калибровки нет; AirPods меняют посадку и ANC | Не делать. Читать готовую аудиограмму из HealthKit |
| 1a'. Аудиограмма Apple (HealthKit) | Пороги 250–8000 Hz, dB HL, по ушам | 0 (если уже есть) | Apple: MAD 4PTA 1.81 dB, 98.4% в пределах ±10 dB; независимо: 86.5% в пределах 10 dB | Доступна (HealthKit в Personal Team) | Should, опционально, осторожно |
| 1b. Попарный A/B + байесовская оптимизация (Widex SSL, IHAPS, SoundID) | Кривая вкуса в низкоразмерном пространстве | 5–8 мин | 10–20 сравнений достаточно для ≤ 4 параметров (IHAPS) | Полностью реализуемо на устройстве | **Ядро гайд-теста** |
| 1b'. Дискретный A/B, как Apple Custom Audio Setup | 3 профиля × 3 силы | ~5 мин | Продукт Apple, исследований не публиковалось | Просто, но грубо | Сделать «быстрым режимом» не обязательно |
| 1b''. 2D-карта и слова (2DEQ, SocialEQ, Audealize, Sennheiser X–Y) | Быстрая подстройка «теплее/ярче» | Секунды | Пользователи предпочли карту слов (n = 432); самонастройка через 2 колеса даёт ±1.8 dB от аудиолога (Sabin 2020) | Хороший интерфейс для ручной подстройки после теста | Later: 2D-пэд |
| 1c. Объективная коррекция (Harman, AutoEQ) | Перевод АЧХ наушника в целевую | 0 (выбор модели) | Модель предпочтений Harman: r = 0.86 (OE) и 0.91 (IE); 64–72% слушателей предпочитают Harman | Профили AirPods есть в AutoEQ | **Must** |
| 1d. Машина: RTA с микрофона iPhone | Грубый спектральный баланс в салоне | 2–3 мин | RTA выравнивает только широкие тренды; микрофон iPhone падает ниже 50 Hz | Риск с маршрутизацией микрофона на CarPlay | Later, опционально |
| 1d'. Машина: A/B предпочтений | Вкус в конкретном салоне | ~5 мин | Dennis: большой разброс между людьми, в среднем +13 dB баса | Реализуемо | Should |
| 1e. Тонкомпенсация (ISO 226) | Сохранение баланса на тихой громкости | 0 (+ калибровка 30 с) | Fierro 2019: ±1 dB, подтверждено тестом прослушивания | `outputVolume` есть, абсолютного SPL нет | Should, выключена по умолчанию |
| 1f. Crossfeed (bs2b) | Меньше «стерео в голове» | 0 | Симуляция перекрёстных помех колонок обычно НЕ предпочитается; ближнее поле предпочиталось | Только наушники | Later, опционально |
| 1g. Запас, преамп, лимитер, динамический EQ | Отсутствие клиппинга | 0 | Стандартная практика (Roon, FabFilter, AutoEQ) | Lookahead в tap проблематичен | Must (преамп + лимитер); динамический EQ — later |

### 2.1 (1a) Методы на основе аудиограммы

**Apple Headphone Accommodations / Custom Audio Setup.** Это не пороговый тест, а тест предпочтений ([support.apple.com/102663](https://support.apple.com/en-us/102663)).

- Сначала проигрывается тихая речь (вопрос «слышно / не слышно»), затем пары музыкальных фрагментов. Инструкция гласит: «если звучат одинаково — выберите первый».
- Результат — один из трёх профилей (Balanced Tone, Vocal Range, Brightness) и сила усиления тихих звуков (Slight, Moderate, Strong).
- Вместо теста можно подставить аудиограмму из «Здоровья».
- Вывод: Apple для настройки звука в наушниках сама выбрала дискретный низкоразмерный A/B на музыке, а не пороговый тест. *[вывод]* Это поддерживает выбор метода 1b.

**Apple Hearing Test** (AirPods Pro 2, iOS 18.1+; [Apple white paper, Oct 2024](https://www.apple.com/health/pdf/Hearing_Health_Features_on_AirPods_Pro_2_October_2024.pdf)):

- частоты 250–8000 Hz по каждому уху;
- поиск порогов — классификация на гауссовском процессе с байесовским активным обучением, старт с 1 kHz;
- перед тестом — проверка шума и посадки амбушюр, при шуме тест встаёт на паузу;
- валидация Apple: средняя абсолютная разница 4PTA 1.81 dB HL, 98.4% в пределах ±10 dB;
- независимое исследование ([PubMed 41793292](https://pubmed.ncbi.nlm.nih.gov/41793292)): 86.5% порогов в пределах 10 dB, медиана теста 5.5 мин.

Hearing Aid / Media Assist (по тому же white paper):

- нелинейное усиление на основе категориального шкалирования громкости, 24 субполосы от < 100 Hz до 10 kHz;
- пользовательские регулировки: Amplification ±6 dB, Tone ±4.5 dB, Balance (ILD) 6 dB;
- настройки применяются и к медиа.

Результат теста сохраняется в Health как `HKAudiogramSample` (`HKAudiogramSensitivityPoint`: частота, чувствительность левого и правого уха в dB HL) — [docs](https://developer.apple.com/documentation/healthkit/hkaudiogramsample). HealthKit входит в список capability, доступных Personal Team ([Apple](https://developer.apple.com/help/account/reference/supported-capabilities-ios)). Значит, приложение может прочитать аудиограмму пользователя.

> Риск двойной компенсации. Если Media Assist или Headphone Accommodations включены, iOS уже применяет свою обработку. Прочитать состояние этих настроек из приложения, по всей видимости, нельзя **[не проверено]**. Как именно они взаимодействуют со звуком сторонних `AVPlayer`-приложений, тоже **[не проверено]**: вероятно, применяются системно.

**Mimi** ([PMC9764761](https://pmc.ncbi.nlm.nih.gov/articles/PMC9764761), [mimi.io FAQ](https://mimi.io/faq/hearing-test-app), white papers):

- Пороговый тест методом Békésy: тон слышен — кнопка удерживается, перестал быть слышен — отпускается. Частоты 250, 500, 1k, 2k, 4k, 8k Hz, по ушам.
- Обработка — не EQ, а нелинейная многополосная компрессия (WDRC-подобная, «физиологически вдохновлённая»): быстрый feed-forward компрессор, отложенная обратная связь, затем линейное усиление.
- Позиция Mimi: линейного EQ недостаточно для компенсации потери слуха (white paper «Why Linear Processing is Insufficient», 2024; «Beyond EQ», 2026).
- Есть подстройка Softer / Richer / Recommended и подбор по возрасту по ISO 7029.
- По собственным данным Mimi, более 6 млн тестов, 92% пользователей оставляют обработку включённой (маркетинговая цифра).

**Samsung Adapt Sound** ([howtogeek](https://howtogeek.com/galaxy-phone-has-built-in-hearing-test-that-customizes-headphone-audio)): писки на разных частотах, по каждому уху, «нажмите, если слышите», меньше минуты. Результат — EQ по ушам, поднимающий слабые частоты. Есть и возрастные пресеты.

**Sennheiser Sound Personalization** ([newsroom](https://newsroom.sennheiser.com/your-headphones-your-sound-g011v1), [MTW4 FAQ](https://global.sennheiser-hearing.com/pages/mtw4-faq)):

- тест на предпочтение по эталонным фрагментам, затем подстройка на X–Y-поле;
- учитывает зависимость предпочтений от уровня: на тихом уровне — больше верха, на громком — больше баса;
- отдельный «Sound Check» помогает выбрать пресет EQ.

**Точность некалиброванного теста:**

- Ошибка «биологической калибровки» около 4.9 dB; SD между экземплярами одной модели наушников 4.03 dB; общая SD разницы около 8.4 dB ([PMC4906240](https://pmc.ncbi.nlm.nih.gov/articles/PMC4906240)).
- Некалиброванные приложения (uHear) расходились с эталоном более чем на 8 dB HL в кабине и более чем на 14 dB в зале ожидания; только 67% измерений в пределах 10 dB. Калиброванные приложения дают 91–97% в пределах 10 dB ([PMC7201107](https://pmc.ncbi.nlm.nih.gov/articles/PMC7201107)).
- Вкладыши хуже на 125–250 Hz ([PMC8606721](https://pmc.ncbi.nlm.nih.gov/articles/PMC8606721)).
- *[вывод]* Без калибровки осмысленны только относительные величины: форма кривой между частотами и асимметрия между ушами. Абсолютные dB HL неосмысленны. У AirPods на результат дополнительно влияют посадка и ANC.

**Как перевести аудиограмму в усиление:**

- Правило половинного усиления (Lybarger): усиление ≈ ½ потери.
- NAL (Byrne & Dillon 1986, [PubMed 3743918](https://pubmed.ncbi.nlm.nih.gov/3743918)): средняя по 3 частотам = 0.46 × HTL плюс поправки C(f): −17 dB на 250 Hz, −8 на 500, +1 на 1–1.5k, −1 на 2k, −2 на 3–6k.
- Правило половинного усиления переоценивало предпочитаемое усиление на 1–2 kHz на 5–10 dB у пожилых ([PubMed 2210105](https://pubmed.ncbi.nlm.nih.gov/2210105)).
- Современные OTC и самонастраиваемые слуховые аппараты используют NAL-NL2 (нелинейный).

Вывод для «Пластинки»: у пользователя, скорее всего, нормальный слух. Аудиограмму стоит использовать только как подсказку: показать её и при межушной асимметрии больше 10 dB предложить баланс или shelf по уху. Усиление по NAL не строить. *[вывод]*

### 2.2 (1b) Попарный A/B и байесовское активное обучение

**IHAPS** (Nielsen, Nielsen & Larsen, IEEE TASLP 2015, [ieeexplore 6975061](https://ieeexplore.ieee.org/document/6975061)):

- модель предпочтений на GP с ответами о степени предпочтения;
- 10–20 попарных оценок (5–10 мин) достаточно для пространства до 4 параметров;
- найденная настройка значимо предпочиталась исходной и воспроизводилась;
- степень предпочтения требует меньше проб, чем вынужденный выбор.

**Widex SoundSense Learn** (Balling et al. 2021, [PubMed 34594090](https://pubmed.ncbi.nlm.nih.gov/34594090); [Widex evidence PDF](https://widexpro.com/-/media/widex/global/files/evidence/Widex-evidence_2021-09_The-Collaboration-between-Hearing-Aid-Users-and-Artificial-Intelligence.pdf)):

- 3 полосы: bass 0.1–0.7 kHz (±12 dB), middle 0.6–3.6 kHz (−12/+6), treble 2.2–10 kHz (−12/+6);
- GP-модель попарных предпочтений, acquisition — Expected Improvement, первая пара случайная;
- ключевая мысль: пользователи выбирают между A и B стабильнее, чем могут словами описать, чего хотят.

Jensen et al. 2019 ([PubMed 31104581](https://pubmed.ncbi.nlm.nih.gov/31104581); 20 участников, 12 сценариев): улучшилось базовое качество звука, но не разборчивость речи; найденные усиления сильно различались между людьми.

**Brochu, de Freitas & Ghosh** (NIPS 2007, [paper](https://proceedings.neurips.cc/paper/2007/file/b6a1085a27ab7bff7550f8a3bd017df8-Paper.pdf)):

- GP с пробит-правдоподобием Thurstone–Mosteller и EI;
- цель — найти оптимум, а не восстановить всю поверхность;
- гиперпараметры задаются субъективными априорными, а не подбираются по максимуму правдоподобия: на малом числе данных такой подбор ненадёжен.

**Размерность и шум:**

- Непоследовательность ответов растёт с числом измерений, что даёт плохую повторяемость тест-ретест ([PMC11938855](https://pmc.ncbi.nlm.nih.gov/articles/PMC11938855)).
- Подбор степени компрессии байесовской оптимизацией: 2 прогона по 20 проб ([PubMed 30522300](https://pubmed.ncbi.nlm.nih.gov/30522300)).
- Независимая оптимизация по полосам: [arXiv 2406.09634](https://arxiv.org/pdf/2406.09634).
- Ориентир по времени: в тесте HRTF 20 сравнений заняли около 6 мин, то есть около 18 с на сравнение (Hear-to-Hear, 2026; точная ссылка в источниках не сохранена — **[не проверено]**).

**Sonarworks SoundID** ([sonarworks.com/soundid](https://sonarworks.com/soundid), [A/B test FAQ](https://support.sonarworks.com/hc/en-us/articles/20425227710738-What-is-A-B-sound-comparison-test), [MusicTech](https://musictech.com/reviews/studio-recording-gear/sonarworks-sound-id-and-sound-id-listen)):

- три слоя: калибровка наушников, предпочтение, слух;
- A/B-тест из 8–12 вопросов даёт профиль Core, в среднем 16 сравнений, около 5 мин;
- есть Equal Loudness и параметрический EQ;
- по их данным (более 40 тыс. человек), не более 17% слушателей предпочли звучание какого-либо одного наушника.

**Лаборатория Pardo:**

- SocialEQ (Cartwright & Pardo, ISMIR 2013, [pdf](https://interactiveaudiolab.github.io/assets/papers/cartwright-pardo-ismir13.pdf)): пользователь оценивает 40 модифицированных версий; собрано 324 слова в 731 сессии, позже 792 слова в 2327 сессиях (Audealize, [JAES pdf](https://pseeth.github.io/public/papers/seetharaman_pardo_audealize_jaes.pdf)).
- 2DEQ (Sabin & Pardo 2009, [ACM](https://dl.acm.org/doi/10.1145/1640233.1640339)): оценка 25 кривых; 40-полосные кривые сжаты в 2D (PCA) с дескрипторами warm, bright, tinny, dark.
- Карту слов Audealize предпочли 432 непрофессионала.

**Sabin et al. 2020** (самонастройка Bose, [PubMed 32003285](https://pubmed.ncbi.nlm.nih.gov/32003285)): два колеса управляют усилением и компрессией по полосам. Самостоятельно выбранное усиление в пределах 1.8 dB в целом и 5.6 dB по полосам от настройки аудиолога; пользователи слегка предпочли свои настройки. Это аргумент за низкоразмерное управление.

**Сегментация предпочтений Harman** (это обоснование осей поиска):

- 2019, накладные: 64% предпочитают Harman, 15% хотят на 4–6 dB больше баса, 21% — примерно на 2 dB меньше; люди старше 50 смещены к меньшему басу.
- 2024, внутриканальные на B&K 5128 ([AES 22696](https://aes.org/publications/elibrary-page/22696.pdf)): класс 1 (72%) — Harman IE 2019 / SoundGuys; класс 2 (28%, старше, средний возраст 39) хотят на 2 dB меньше баса и на 1–2 dB больше верха.
- Вывод: главные оси индивидуальных различий — уровень баса (shelf около 105 Hz) и уровень верха (shelf от 2.5 kHz). Именно их и надо искать. Третья ось (середина) опциональна. *[вывод на основе источников]*

**Выравнивание уровня** ([ProSoundWeb / Ethan Winer](https://prosoundweb.com/discerning-differences-how-to-conduct-proper-useful-listening-tests)):

- выравнивать до 0.1 dB; разница около 1 dB уже смещает выбор в пользу более громкого варианта;
- +1 dB громкости ещё и делает звук «басовитее» (около +0.7 фона на 50 Hz);
- ITU-R BS.1534 (MUSHRA) требует балансировки по громкости;
- выравнивать надо по интегральной громкости BS.1770 (K-weighting, гейтинг 400 мс, пороги −70 LKFS и −10 dB; [BS.1770-5](https://itu.int/dms_pubrec/itu-r/rec/bs/R-REC-BS.1770-5-202311-I!!PDF-E.pdf)), а не по пику;
- исследования Olive проводились вслепую, с выравниванием уровня и рандомизацией.

**Музыка или шум.** Widex, SoundID, Apple Custom Audio Setup и Olive (3 музыкальные программы) используют музыку. Розовый шум — для измерений, не для оценки предпочтений. Прямого сравнительного исследования «музыка против шума для тестов предпочтений» я не нашёл, это *[вывод]*.

### 2.3 (1c) Целевые кривые и объективная коррекция

**Harman** ([Olive, Acoustics Today 2022](https://acousticstoday.org/wp-content/uploads/2022/03/The-Perception-and-Measurement-of-Headphone-Sound-Quality-What-Do-Listeners-Prefer-Sean-E.-Olive.pdf); [AES 20289](https://aes.org/publications/elibrary-page?id=20289)):

- Цель для внутриканальных (IE 2019) примерно на 10 dB басовитее цели для накладных на ≤ 125 Hz.
- Линейная модель предсказания предпочтений: r = 0.86 для накладных, 0.91 для внутриканальных.

**Новые стенды (B&K 5128)** требуют переведённых целей ([SoundGuys](https://soundguys.com/harman-research-targets-the-bruel-kjaer-5128-112247)):

- «чистый» 5128 DF оказался наименее предпочтительным (21/100);
- кандидат Harman Beta 2024 = 5128 DF + shelf +6.4 dB ниже 105 Hz и −1.4 dB выше 2.5 kHz.

**Новые цели:**

- кривая SoundGuys (валидирована в AES);
- Olive & Dan Clark 2025, «A Preferred Headphone Target Curve Defined for the B&K 5128 and GRAS45CA-10» ([обсуждение](https://forum.headphones.com/t/new-study-by-dr-olive-and-dan-clark-on-the-harman-target-and-its-compatibility-or-lack-thereof-with-current-measurement-rigs/26699));
- «preference bounds» от headphones.com;
- PEQdB Diamond β (заявлено предпочтение над Harman IE 2019) — относиться осторожно.
- Исследование верхних частот ([форум](https://forum.headphones.com/t/research-new-standard-for-in-ear-target-curve-for-upper-treble/24709)): слушатели хотели до +12 dB на 16 kHz выше Harman и около +3 dB на декаду возраста после 30 — **[не проверено]**, первоисточник не прочитан.

**AutoEQ** ([github.com/jaakkopasanen/AutoEq](https://github.com/jaakkopasanen/AutoEq), [autoeq.app](https://autoeq.app/)):

- Источники измерений: oratory1990, crinacle, Innerfidelity, Rtings, HypetheSonics, Regan Cipher. Более 5000 профилей (Wavelet пишет «5000+», Neutron — «5000+ пресетов для 2500+ наушников»).
- Форматы: `ParametricEQ.txt` (Equalizer APO), FixedBandEQ (10 полос 31–16k Hz, Q 1.41), GraphicEQ, конволюция.
- Шелфы обычно 105 Hz и 10 kHz с Q 0.7. Можно взять «фильтры 1–5» или «1–10» с соответствующим преампом.

Формат `ParametricEQ.txt`:

```
Preamp: -3.3 dB
Filter 1: ON LSC Fc 105 Hz Gain 0.5 dB Q 0.70
Filter 2: ON PK Fc 427 Hz Gain -2.6 dB Q 0.80
...
Filter 6: ON HSC Fc 10000 Hz Gain -1.8 dB Q 0.70
```

Как AutoEQ считает Preamp и какие цели использует по умолчанию для каждого источника, первоисточником не подтверждено **[не проверено]**. По виду файлов преамп ≈ −(максимальный подъём кривой).

**AirPods в AutoEQ** (проверено по файлам результатов):

- AirPods Pro 2:
  - crinacle, стенд 711, режим ANC, преамп −3.3 dB;
  - у crinacle есть варианты по уровню: 56, 60, 73 и 91 dB + ANC;
  - Rtings, B&K 5128, преамп −3.1 dB;
  - HypetheSonics, GRAS RA0045, преамп −3.1 dB.
- AirPods Max (oratory1990, накладные): преамп −4.9 / −4.8; LS 105 Hz −3, PK 218 Hz −2.9, PK 1031 Hz −3.2, PK 3185 Hz +3.1, PK 7273 Hz +3.6, …, HS 10k −5.5. Есть вариант для сторонних амбушюр.
- AirPods 4 (Rtings, B&K 5128): стандарт, ANC on, Transparency; также Regan Cipher. В режиме ANC on: преамп −6.2, LS 105 Hz +12.7 и PK 49 Hz −13.2 Q 0.44. Это два огромных противонаправленных фильтра — расход запаса и чувствительность к ошибке. Вывод: ограничивать коррекцию (±6–8 dB, ≤ 5 фильтров для такого случая). *[вывод]*
- У AirPods Pro 2 в вариантах crinacle бас зависит от уровня: LSC −5.0 dB на 56 dB против +2.6 dB на 91 dB. Это согласуется с адаптивной, зависящей от уровня обработкой Apple. *[вывод]*
- AirPods Max 2 (2026) в AutoEQ, вероятно, ещё нет **[не проверено]**.

**Adaptive EQ на AirPods.** По Apple: внутренний микрофон в реальном времени подстраивает низкие и средние частоты под посадку ([Newsroom 2019](https://apple.com/newsroom/2019/10/apple-reveals-new-airpods-pro-available-october-30), [2021](https://apple.com/newsroom/2021/10/introducing-the-next-generation-of-airpods)). В AirPods Max 2 он расширен на более высокие частоты ([MacRumors 2026](https://macrumors.com/2026/03/16/airpods-max-2-audio-improvements)). Отключить его нельзя.

- Измерения AutoEQ уже включают его работу при посадке на стенде.
- «Борется» ли Adaptive EQ с нашим подъёмом баса — **[не проверено]**, проверять на слух.

**Нюанс реализации шелфов** (заметка oratory1990): разные эквалайзеры по-разному трактуют Q и S у полочных фильтров. При импорте `ParametricEQ.txt` нужно реализовать шелфы в той же Q-конвенции, что Equalizer APO (RBJ-форма с Q), и сверить АЧХ численно. *[вывод]*

**Как совместить коррекцию и вкус.** У Olive сказано, что для записей и индивидуального вкуса может понадобиться небольшая подстройка баса и верха. Отсюда архитектура «коррекция (фиксированная, по модели) + вкусовые шелфы (выученные) поверх» — это и есть слоистая модель SoundID. Априорное среднее вкусового слоя = 0, то есть Harman: его предпочитают 64–72%.

### 2.4 (1d) Машина

**Данные о предпочтениях:**

- Dennis (Nissan, AES 139, [elib 17950](https://aes.org/e-lib/browse.cfm?elib=17950)): в машине слушатели предпочли около +13 dB баса и −2 dB верха относительно «плоского»; fade смещён назад на +2.6…3.5 dB; большой разброс между людьми.
- Вибрация всего тела снижает предпочитаемый бас до 3 dB ([AES 15150](https://aes.org/e-lib/browse.cfm?elib=15150)). Значит, на ходу баса нужно немного меньше, чем на стоянке. *[вывод]*
- Для колонок в комнате предпочитают примерно на 2 dB больше баса и верха, чем в наушниках ([AES 17042](https://aes.org/publications/elibrary-page?id=17042)). Комнатная кривая Harman — около +6.6 dB ниже 105 Hz и −2.4 dB выше 2.5 kHz (по пересказу, точные числа **[не проверено]**).

**Практика измерений:**

- RTA по розовому шуму с разрешением 1/3 октавы, пространственное усреднение вокруг головы;
- метод «горящего факела» (flaming torch): микрофон двигают 10–30 с вокруг позиции головы;
- массив из 6 микрофонов по эллипсоиду ушей (Geddes);
- источники: [miniDSP](https://minidsp.com/applications/car-audio/1-microphone-techniques-car-cabins), [NorCal](https://norcalrep.com/advanced_pink).
- Профи предупреждают: выравнивание RTA «в ноль» исправляет только широкие тренды.

**Микрофон iPhone** ([форум Faber Acoustical 2025](https://faberacoustical.com/forum/d/403-frequency-correction-for-13-octave/12), [Acoustics Today 2017](https://acousticstoday.org/wp-content/uploads/2017/06/2-faber.pdf)):

- в последних 3 поколениях около −3 dB на ~50 Hz, на 20 Hz −12…−15 dB;
- режим `.measurement` (с iOS 6) отключает HPF и AGC;
- на показания влияют направленность и то, как держать телефон.

Apple о `.measurement` ([docs](https://developer.apple.com/documentation/avfaudio/avaudiosession/mode-swift.struct/measurement)): «минимизирует системную обработку», использует основной микрофон. Что именно отключается, Apple не документирует ([форум 850838](https://developer.apple.com/forums/thread/850838)).

**Ловушка CarPlay** ([форум 839130](https://developer.apple.com/forums/thread/839130)):

- `playAndRecord` + `.default` направляет вход на микрофон машины и переводит машину в голосовой/телефонный контекст («Voice Volume»);
- в режиме `.videoRecording` вход переключился на микрофон iPhone, а выход остался медийным CarPlay («Audio Volume»);
- Apple: использование микрофона машины принудительно включает речевой контекст;
- работает ли `.measurement` + `setPreferredInput(builtInMic)` на CarPlay без смены контекста — **[не проверено]**, нужен тест в машине;
- для Bluetooth-машины `playAndRecord` переводит BT в HFP, если не задать `.allowBluetoothA2DP` и не выбрать встроенный микрофон.

Альтернатива и основной путь — A/B предпочтений в салоне тем же байесовским методом, на стоянке (см. §5.6).

### 2.5 (1e) Тонкомпенсация (ISO 226)

- ISO 226:2023 отличается от версии 2003 не более чем на 0.6 dB; порог на 20 Hz снижен на 0.4 dB; на практике «практически то же» (Suzuki et al., Acoust. Sci. Tech. 45(1), 2024 — [страница](https://waseda.elsevierpure.com/en/publications/revision-of-iso-226-normal-equal-loudness-level-contours-from-200); [ISO 226:2023](https://standards.iteh.ai/catalog/standards/iso/29732326-85b6-4a3d-817b-88584f147762/iso-226-2023)). Кривые определены для чистых тонов, для 1/3-октавного шума — приближённо.
- Компенсация = разность кривых между уровнем прослушивания и эталонным (≈ 80–83 фона), нормированная на 1 kHz.
- **Fierro, Rämö & Välimäki, SMC 2019** ([pdf](https://www.smc2019.uma.es/articles/S2/S2_01_SMC2019_paper.pdf)): низкий shelf первого порядка около 122 Hz аппроксимирует компенсацию по кривым равной громкости с точностью ±1 dB; подтверждено тестом прослушивания; нулевая задержка. Лучший кандидат: дёшево и доказано.
- **Equalizer APO LoudnessCorrection** ([код](https://github.com/mirror/equalizerapo/blob/53d885f7/filters/loudnessCorrection/LoudnessCorrectionFilter.cpp)): LS 75 Hz Q 0.52 и HS 10 kHz Q 0.9; усиления — функции разницы громкости и коэффициента силы, с компенсирующим преампом.
- [dsnyder0pc/iso-226](https://github.com/dsnyder0pc/iso-226): 5-полосные PEQ-пресеты для каждого уровня, эталон 83 dB. В обсуждении высказано мнение, что компенсация верхов сомнительна.
- В продуктах: Neutron (Adaptive Loudness Compensation от громкости устройства), Wavelet (Equal Loudness по ISO 226), SoundID (Equal Loudness).
- **iOS:** `AVAudioSession.outputVolume` — значение 0…1, наблюдается через KVO ([docs](https://developer.apple.com/documentation/avfaudio/avaudiosession/outputvolume)); по форумам квантуется на 16 шагов **[не проверено]**. Абсолютного SPL оно не даёт, поэтому нужна калибровка: «на какой громкости звучит естественно» — эта точка становится эталоном, компенсация считается от разницы. В машине громкость магнитолы не видна; как ведёт себя `outputVolume` на CarPlay — **[не проверено]**.

### 2.6 (1f) Crossfeed

- bs2b ([bs2b.sourceforge.io](https://bs2b.sourceforge.io)): по умолчанию 700 Hz / 4.5 dB (виртуальные колонки около ±30° на 3 м); пресеты cmoy 700 Hz / 6 dB и jmeier 650 Hz / 9.5 dB; диапазоны 300–2000 Hz и 1–15 dB.
- Доказательства ([JAES 2015, doi 10.17743/jaes.2015.0022](https://doi.org/10.17743/jaes.2015.0022); [AES 16521](https://aes.org/publications/elibrary-page?id=16521)): в прежних тестах симуляцию перекрёстных помех колонок обычно НЕ предпочитали необработанному звуку. Симуляцию ближнего поля (виртуальные колонки на 0.25 м, с межушной разницей уровней на НЧ) предпочитали.
- Вердикт: опция для наушников, выключена по умолчанию, мягкий пресет (700 Hz / 4.5 dB). В гайд-тест не включать: это отдельная ось вкуса со слабой доказательной базой.

### 2.7 (1g) Запас, авто-преамп, лимитер, динамический EQ

- Roon Headroom Management ([docs](https://help.roonlabs.com/portal/en/kb/articles/dsp-engine-headroom-management)): даже EQ без чистого подъёма (минимально-фазовый) может давать клиппинг из-за смены фаз, поэтому нужен индикатор клиппинга.
- Преамп = −(максимальный подъём суммарной кривой) — практика AutoEQ и iso-226.
- True-peak лимитер: 4-кратная передискретизация и lookahead ≥ 0.1 мс держат межсэмпловые пики в пределах ~0.1 dB ([FabFilter Pro-L 2](https://fabfilter.com/help/pro-l/using/truepeaklimiting)).
- Ограничение tap: в заголовке MediaToolbox сказано, что вызывающая сторона сама отвечает за поглощение задержки обработки ([cidre mirror](https://docs.rs/cidre/latest/cidre/mt/audio_processing_tap/type.ProcessCb.html)). То есть lookahead в tap — это рассинхрон с видео и `currentTime`. Для аудиоплеера это допустимо, но сложно. *[вывод]* Рекомендация: лимитер без lookahead с мягким коленом или soft-clip как страховка, потолок −1 dBFS. Он почти никогда не должен срабатывать, если преамп честный.
- Продукты: Wavelet — лимитер + автоматический преамп; Poweramp — подсветка перегрузки + «DSP score».
- Динамический EQ / многополосная компрессия (Mimi, Sennheiser с уровнем-зависимыми предпочтениями) — на потом. Для нормального слуха эффект небольшой, а тонкомпенсация закрывает главный случай «тихо — нет баса». *[вывод]*
- Bluetooth: iOS перекодирует поток в AAC для AirPods. Межсэмпловые пики после EQ могут перегрузить кодер, поэтому потолок −1 dBFS разумен. *[вывод]*

---

## 3. Движок на iOS

### 3.1 Варианты

| Вариант | Суть | Плюсы | Минусы / цена | Вердикт |
|---|---|---|---|---|
| **A. `MTAudioProcessingTap` в `AVQueuePlayer`** | На каждый item — `AVMutableAudioMix` с `inputParameters.audioTapProcessor` | Сохраняет весь текущий конвейер (pakt-gapless, прогрессивный AAC, remote commands, AirPlay); DSP полностью наш | Gapless с tap не подтверждён; задержка смены параметров неизвестна; хрупкое время жизни (утечки, finalize) | **Рекомендован** после спайка |
| B. `AVAudioEngine` + `AVAudioUnitEQ` (полная замена плеера) | `AVAudioPlayerNode` → EQ → output | Мгновенная смена параметров, стандартный EQ (до 16 полос, типы parametric, shelf, LP/HP, BP/BS) | Gapless (priming/remainder из `pakt`, AAC priming 2112 сэмплов по TN2258), HTTP-стриминг (AudioFileStream + AudioConverter или библиотека AudioStreaming), буферизация, перемотка, интеграция с AirPlay — всё своё | Только как запасной вариант, если A провалится |
| C. Tap, хостящий `AUNBandEQ` | Apple sample AudioTapProcessor хостит AudioUnit внутри tap | Готовые фильтры Apple | Те же риски, что у A, плюс лишний слой AU; максимум 16 полос; меньше контроля над сглаживанием | Нет: свой vDSP проще и прозрачнее |
| D. iOS 27: tap для HLS через `AVAudioMixInputParametersTrackID` / TrackMixID | Новое в WWDC26 «What's new in HLS» | Позволит tap на HLS | Только iOS 27+, а нам HLS не нужен | Учесть на будущее |
| E. Тестовый стенд на `AVAudioEngine` (только для гайд-теста) | `AVAudioSourceNode` или `AVAudioPlayerNode` + наше C-ядро | Мгновенный A/B, офлайн-рендер, точное выравнивание уровня | Второй аудиопуть, нужна пауза основного плеера | **Рекомендован для теста** |

**Ключевые факты по tap:**

- **HLS.** До iOS 27 tap с HLS не работает (Apple DTS, [форум 45966](https://forums.developer.apple.com/thread/45966)). В iOS 27 добавлен путь через TrackMixID ([What's new in HLS](https://developer.apple.com/streaming/Whats-new-HLS.pdf); [`AVAudioMixInputParametersTrackID`, iOS 27.0+](https://onestack.dev/ios-reference/AVFoundation/AVAudioMixInputParametersTrackID)). Без заданного формата tap работает в формате, оптимизированном под устройство вывода; есть `MTAudioProcessingTapCreateWithPreferredFormat`. Нам не нужно: стримы прогрессивные.
- **Прогрессивный HTTP и файлы.** Tap работает, если у ассета есть треки (mp3 с S3 работает; у HLS и shoutcast треков ноль): [gchilds/MTAudioProcessingTap-in-Swift](https://github.com/gchilds/MTAudioProcessingTap-in-Swift). Аудио-трек надо дождаться: загрузить `tracks`, затем строить inputParameters ([SO 16833796](https://stackoverflow.com/questions/16833796/avfoundation-audio-processing-using-avplayers-mtaudioprocessingtap-with-remote)). Старая QA1716 писала, что `AVAudioMix` поддерживает только файловые ассеты. *[вывод]* Itag 140 (прогрессивный MP4 с одним AAC-треком) должен работать — проверить спайком.
- **Формат обработки:** LPCM float32, packed, non-interleaved, на частоте источника (в демо — 44.1k). Коэффициенты надо считать в `prepare` по `processingFormat.mSampleRate`. *[вывод]* Opus в CAF декодируется в 48 kHz, itag 140 — 44.1 kHz.
- **PreEffects и PostEffects.**
  - QA1783 ([цитата в форуме 90879](https://developer.apple.com/forums/thread/90879)): PreEffects вызывается до эффектов `AVAudioMixInputParameters`; единственный такой эффект — volume ramp.
  - На форуме отмечено, что PostEffects-tap на volume не реагировал.
  - [SO 53857963](https://stackoverflow.com/questions/53857963/avplayerlooper-avcomposition-with-avmutableaudiomixinputparameters-volume-is): громкость с PostEffects нестабильна; помогли PreEffects или громкость внутри tap.
  - Итог: PreEffects, а громкость трека — внутри tap, `AVAudioMix.volume` не задавать.
- **Время жизни:**
  - finalize может не вызываться, с item'ами `AVQueuePlayer` бывают утечки;
  - освобождать через `item.audioMix = nil`, не делать лишний `CFRelease` ([SO 19202306](https://stackoverflow.com/questions/19202306/how-do-you-release-an-mtaudioprocessingtap), [SO 46890403](https://stackoverflow.com/questions/46890403/correctly-deallocating-mtaudioprocessingtapref-in-swift3-2-4));
  - баг iOS 11: process вызывался после освобождения — освобождать с задержкой около 1 с;
  - iOS 17.1: finalize tap одного плеера влиял на tap другого ([форум 746592](https://developer.apple.com/forums/thread/746592));
  - `clientInfo` удерживать через `passRetained`, отпускать в finalize.
- **Поток и буферы.** В крэш-логах виден поток «AUDeferredRenderer»: tap работает на отложенном потоке рендеринга, опережающем вывод. Буферы около 8–10 мс (gchilds).
- **Задержка смены параметров.** Насколько далеко рендер опережает вывод, не задокументировано **[не проверено]**. Для ползунков это некритично, а для A/B-теста важно, поэтому тест вынесен в стенд E.
- **Gapless.** Источника ни «за», ни «против» того, что tap ломает gapless в `AVQueuePlayer`, не нашёл **[не проверено]**. Отдельный риск: у каждого item свой tap и своё состояние фильтров, поэтому на стыке треков состояние сбрасывается в ноль и возможен переходный процесс (затухание НЧ-секций около 10 мс). Слышно ли это, решит спайк. *[вывод]*

### 3.2 DSP-ядро

- **`vDSP_biquadm`** — многоканальный каскад biquad (Direct Form II).
  - Коэффициенты — 5 на секцию на канал `[b0 b1 b2 a1 a2]` с a0, нормированным в 1. Точный порядок в массиве сверить с документацией.
  - `vDSP_biquadm_SetCoefficientsSingle` не аллоцирует.
  - **`vDSP_biquadm_SetTargetsSingle`** плавно ведёт коэффициенты к целевым по сэмплам (параметры rate и threshold) — встроенное сглаживание без щелчков ([docs](https://developer.apple.com/documentation/accelerate/1450077-vdsp_biquadm_settargetssingle)).
  - Swift-обёртка `vDSP.Biquad` в `apply(input:)` возвращает массив, то есть аллоцирует; в колбэке её не использовать ([Equalizing audio with vDSP](https://developer.apple.com/documentation/accelerate/vdsp/biquadratic_iir_filters/equalizing_audio_with_vdsp)).
  - Есть и Double-вариант (`vDSP_biquadmD`). Для низкочастотных шелфов на 48 kHz точность float32 в DF II может давать шум и квантование коэффициентов; если услышим, перейти на Double. *[вывод, общая практика DSP]*
- **Фильтры по RBJ Audio EQ Cookbook** ([w3.org](https://w3.org/2011/audio/audio-eq-cookbook.html)). Обозначения: A = 10^(G/40), ω0 = 2π·f0/Fs, α = sin ω0 / (2Q).
  - Peaking: b0 = 1 + αA, b1 = −2cos ω0, b2 = 1 − αA, a0 = 1 + α/A, a1 = −2cos ω0, a2 = 1 − α/A.
  - Low shelf: b0 = A[(A+1) − (A−1)cos ω0 + 2√A·α], b1 = 2A[(A−1) − (A+1)cos ω0], b2 = A[(A+1) − (A−1)cos ω0 − 2√A·α], a0 = (A+1) + (A−1)cos ω0 + 2√A·α, a1 = −2[(A−1) + (A+1)cos ω0], a2 = (A+1) + (A−1)cos ω0 − 2√A·α.
  - High shelf — зеркально (знаки при cos ω0 и b1/a1 меняются по Cookbook).
  - Нормировать на a0. Знаковую конвенцию a1/a2 в разностном уравнении vDSP проверить юнит-тестом по АЧХ.
- **Типы, которые нужны:** PK, LSC, HSC (импорт AutoEQ), HP 2-го порядка (сабсоник около 20–25 Hz, опционально), LP (не нужен). Полочный фильтр первого порядка для тонкомпенсации по Fierro делается как biquad с b2 = a2 = 0.
- **Бюджет:** до 16 секций × 2 канала × 48 000 сэмплов/с ≈ 1.5 млн biquad/с, порядка 8 млн умножений-сложений в секунду. Для A-серии пренебрежимо. *[вывод]*
- **RT-безопасность:**
  - Заголовок tap: в process нельзя аллоцировать и блокироваться.
  - Swift формально не RT-безопасен: неявный ARC, generics, existentials, ошибки ([Swift forums 65372](https://forums.swift.org/t/is-swift-really-not-performant-enough-for-realtime-audio/65372)).
  - Есть экспериментальные `@_noAllocation` / `@_noLocks` под `-experimental-performance-annotations` ([UnderscoredAttributes.md](https://github.com/swiftlang/swift/blob/main/docs/ReferenceGuides/UnderscoredAttributes.md)); `Atomic` из Synchronization может спотыкаться об эти аннотации.
  - Clang RealtimeSanitizer (`[[clang::nonblocking]]`, `-fsanitize=realtime`, LLVM 20; [docs](https://clang.llvm.org/docs/RealtimeSanitizer.html)) — поддержка в Apple clang из Xcode **[не проверено]**.
  - **Рекомендация:** ядро (process, состояние фильтров, лимитер) — отдельная C-цель с `<stdatomic.h>`. Swift-колбэки tap — тонкие `@convention(c)` прокладки. Коэффициенты считаются вне аудиопотока.
- **Передача параметров:**
  - UI-поток собирает неизменяемый блок «коэффициенты + уровни» и публикует указатель атомарно (тройной буфер или atomic pointer с отложенным освобождением старого блока).
  - Аудиопоток в начале каждого process читает указатель и, если блок новый, вызывает `SetTargets`. Никаких блокировок.

### 3.3 Порядок цепочки

```mermaid
flowchart LR
  S[Источник item<br/>48k Opus / 44.1k AAC] --> G[Громкость трека<br/>бывший AVAudioMix.volume]
  G --> P[Вкусовой слой<br/>LS 105 Hz, HS ~3 kHz,<br/>PK середины, L=R]
  P --> L[Тонкомпенсация<br/>shelf от outputVolume]
  L --> X[Crossfeed bs2b<br/>опция, только наушники]
  X --> C[Коррекция наушника<br/>AutoEQ, по ушам]
  C --> B[Баланс L/R]
  B --> A[Авто-преамп<br/>минус макс. подъём]
  A --> Lim[Soft-knee лимитер<br/>без lookahead, -1 dBFS]
  Lim --> O[Выход tap<br/>PreEffects]
```

Почему так:

- Все линейные этапы при одинаковых L/R коммутируют, так что порядок важен только там, где L≠R или каналы смешиваются.
- Crossfeed моделирует «колонки → уши», поэтому должен стоять **до** коррекции наушника. Коррекция описывает преобразователь у каждого уха и должна быть последней линейной ступенью перед выходом.
- Внутри float32 промежуточного клиппинга нет, поэтому преамп можно ставить в конце, перед лимитером. Значение имеет только финальный уровень.
- Bypass для A/B = та же цепочка без вкусового слоя и коррекции, но с тем же преампом, то есть с выровненным уровнем.

### 3.4 Сглаживание параметров

- Коэффициенты: `vDSP_biquadm_SetTargetsSingle` (поэлементная интерполяция). Альтернатива — два экземпляра фильтра и кроссфейд 20–50 мс между ними: дороже вдвое, но гарантированно без артефактов при резких сменах вроде AutoEQ → Flat.
- Скалярные усиления (громкость трека, преамп, баланс): линейная рампа в dB или экспоненциальное сглаживание с τ ≈ 10–20 мс.
- Смена маршрута (AirPods → машина): целиком новый профиль. Кроссфейд двух цепочек около 30 мс, либо fade-out и fade-in по 15 мс. *[вывод]* Звук при смене маршрута и так прерывается системой, поэтому достаточно применить профиль «мгновенно на тишине».

### 3.5 Спайк до начала реализации (обязательный)

1. **Gapless.** Два CAF-Opus через `pakt` с непрерывным синусом или свип-сигналом, разрезанным на стыке; tap в режиме passthrough. Проверить на слух (щелчок или пауза) и по счётчику кадров в tap: временные диапазоны из `MTAudioProcessingTapGetSourceAudio` должны идти без разрывов. Затем то же с EQ +10 dB LS — проверить переходный процесс при сбросе состояния.
2. **Itag 140.** Вызываются ли `prepare` и `process`, какой `mSampleRate`, нет ли проблем с перемоткой.
3. **Задержка параметров.** Время от смены параметра до момента, когда изменённый буфер звучит; оценить по `timeRange` в tap против `currentTime` плеера.
4. **Время жизни.** Пролистать 200 треков подряд, проверить Instruments Leaks и что finalize вызывается.
5. **Громкость.** Убрать `AVAudioMix.volume`, громкость внутри tap; совпадает ли уровень с прежним.
6. **Маршрут.** Вызывается ли `prepare` заново при смене выхода (ожидание: нет, формат — формат источника) **[не проверено]**.

Если не проходят пункты 1 или 4, переходить на вариант B (`AVAudioEngine`) или искать обходной путь. Это большая работа: см. таблицу 3.1.

---

## 4. Пресеты и автопереключение по маршруту

### 4.1 Определение маршрута

- `AVAudioSession.sharedInstance().currentRoute.outputs` — массив `AVAudioSessionPortDescription` с `portType`, `portName`, `uid`.
- **`uid`** назначает система, и стабильность не обещана. На практике для Bluetooth это MAC: `aa:bb:cc:dd:ee:ff-tacl` для A2DP и `-tsco` для HFP ([SO 59501241](https://stackoverflow.com/questions/59501241/how-to-detect-what-bluetooth-device-audio-is-coming-out-of)). Стабильность между версиями iOS **[не проверено]**.
- **`portName`** приходит от устройства и переименовывается пользователем. Это подпись, а не ключ.
- **Типы:**
  - `.carAudio` — только CarPlay;
  - нативный Bluetooth машины — `.bluetoothA2DP`;
  - USB — `.usbAudio`;
  - аукс — `.headphones` ([Big Nerd Ranch](https://bignerdranch.com/blog/detecting-caraudio));
  - `.bluetoothLE` — слуховые аппараты и LE Audio;
  - `.builtInSpeaker`, `.airPlay`.
- **Entitlement для CarPlay не нужен**, чтобы читать `currentRoute.outputs` и видеть `.carAudio` ([SO 79061759](https://stackoverflow.com/questions/79061759/is-it-possible-to-detect-when-the-device-is-connected-to-carplay), [форум 715244](https://developer.apple.com/forums/thread/715244)). Entitlement нужен только для CarPlay-интерфейса приложения. На iOS 16 сообщали о проблемах определения в фоне.
- **Уведомление:** `AVAudioSession.routeChangeNotification`, причина в `AVAudioSessionRouteChangeReasonKey` (newDeviceAvailable, oldDeviceUnavailable, override, categoryChange, routeConfigurationChange). По уведомлению перечитывать `currentRoute`; срабатывать на любую причину, а не только на подключение и отключение.
- **Модель AirPods** публичным API не отдаётся. Пользователь один раз выбирает модель для каждого `uid`; приложение подсказывает по `portName` («AirPods Pro» → AirPods Pro 2?).
- **Режим AirPods** (ANC, Transparency, Adaptive) публичным API, по всей видимости, не читается **[не проверено]**. Поэтому в профиле устройства можно хранить «режим коррекции» (AutoEQ ANC / Transparency), выбираемый вручную.
- **Громкость:** `outputVolume` через KVO, нужна для тонкомпенсации. iOS хранит громкость отдельно для каждого маршрута **[не проверено]**, поэтому эталонная громкость тоже хранится для каждого маршрута.

### 4.2 Модель данных (концептуально)

- **Profile:**
  - имя;
  - коррекция: источник AutoEQ, фильтры, раздельно L/R;
  - вкус: bass, treble, mid в dB плюс фиксированные частоты и Q;
  - тонкомпенсация: включена ли, эталонная громкость;
  - crossfeed: выключен или пресет;
  - баланс;
  - ручные фильтры (до 10);
  - состояние GP-теста для дообучения;
  - дата.
- **RouteBinding:** ключ `portType + uid` → profileId, плюс `portName`, вид (наушники / машина / колонка), подсказка модели.
- **Defaults:** профиль по умолчанию для каждого `portType`: наушники, встроенный динамик (мягкий HPF, без подъёма НЧ), машина, AirPlay. Последний запасной вариант — Flat.

### 4.3 Алгоритм выбора

1. Совпадение `uid` → привязанный профиль.
2. Если `uid` не найден, но совпали `portType` и `portName`, предложить: «это те же AirPods Pro?» (на случай смены `uid`).
3. `.carAudio` → профиль «Машина» (CarPlay).
4. Неизвестный `.bluetoothA2DP` → профиль по умолчанию для наушников и тост «Новое устройство: настроить? / это машина?».
5. Иначе — профиль по умолчанию для `portType`, затем Flat.

Ручное переопределение — «закрепить профиль до отключения». Тост с именем активного профиля при каждой автосмене.

---

## 5. Дизайн гайд-теста

### 5.1 Общая схема (наушники)

| Шаг | Что происходит | Время |
|---|---|---|
| 0. Условия | Тихое место; наушники в обычном режиме (ANC как обычно); Headphone Accommodations выключить (приложение спрашивает, прочитать не может) | 20 с |
| 1. Устройство | Маршрут определён; выбор модели (подсказка по `portName`); загрузка коррекции AutoEQ (приоритет источников: oratory1990 → crinacle → Rtings → прочие) либо «без коррекции» | 20 с |
| 2. Громкость | Эталонный фрагмент; «поставьте комфортную громкость» → запомнить `outputVolume` как эталон для тонкомпенсации; во время теста громкость не трогать (KVO-предупреждение) | 30 с |
| 3. Слух (опционально) | Если в HealthKit есть аудиограмма: показать; при межушной разнице > 10 dB предложить баланс. Усиление по NAL не строить | 0–30 с |
| 4. A/B | 12 сравнений (2 оси) или 20 (3 оси), включая 2 контрольные пары на согласованность | 4–8 мин |
| 5. Подтверждение | Вслепую: «лучшее найденное» против «только AutoEQ» на 2 фрагментах | 40 с |
| 6. Сохранение | Профиль привязывается к маршруту; показывается кривая; можно доправить вручную | 10 с |

Итого 6–10 мин. Для сравнения: Apple Custom Audio Setup — около 5 мин, SoundID — около 5 мин и в среднем 16 сравнений, IHAPS — 5–10 мин и 10–20 сравнений.

### 5.2 Пространство поиска

Поверх коррекции AutoEQ, одинаково для L и R:

| Ось | Фильтр | Диапазон | Шаг сетки кандидатов | Обоснование |
|---|---|---|---|---|
| Bass | LSC 105 Hz, Q 0.7 | −6…+10 dB | 1 dB | Шелф Harman 105 Hz; сегменты −2 / +4…6 dB; запас под любителей баса |
| Treble | HSC ~3 kHz, Q 0.7 | −6…+6 dB | 1 dB | Шелф Harman 2.5 kHz; полоса treble Widex 2.2–10 kHz; класс 2 Olive хочет +1…2 dB |
| Mid (расширенный режим) | PK 1.5 kHz, Q 0.7 | −4…+4 dB | 1 dB | Полоса middle Widex 0.6–3.6 kHz |

Априорное среднее = 0 (Harman через AutoEQ): цель предпочитают 64–72%, поэтому поиск начинается с нейтрали и сжимается к ней при неуверенных ответах.

### 5.3 Модель и выбор пар

- **Модель:** GP-preference (латентная полезность f(x), пробит-правдоподобие Thurstone–Mosteller, аппроксимация Лапласа). Матрицы размером не больше 2N ≈ 40, на устройстве это микросекунды. В аудиопотоке не работает.
- **Ответ:** 5 градаций — «A заметно лучше / A чуть лучше / одинаково / B чуть лучше / B заметно лучше». Степень предпочтения входит в правдоподобие как сила сигнала, как в IHAPS. Точную форму правдоподобия IHAPS я не проверял **[не проверено]**: можно начать с упорядоченного пробита.
- **Гиперпараметры** не подбирать, а зафиксировать (совет Brochu): длина корреляции около 4 dB по каждой оси, амплитуда около 3 dB по эквиваленту полезности; шум уточняется по контрольным парам.
- **Выбор пары:** текущий лучший против argmax EI по сетке кандидатов (2D: 17×13 = 221 точка, 3D: около 2000). Первая пара — нейтраль против случайной точки (как у Widex).
- **Остановка:** лимит N (12 или 20), либо 4 пробы подряд лучший не меняется и максимум EI ниже порога.
- **Согласованность:** 2 пары повторяются с переставленным порядком. Если ответы противоречат друг другу, сообщить «различия слабые, оставляем ближе к нейтрали» и усилить сжатие к нулю.

### 5.4 Стимулы и подача

- **Отрывки:** 3 фрагмента по 8–12 с, выбранных пользователем один раз из своей библиотеки — знакомые записи. Желательно разные:
  1. вокал + акустика;
  2. плотный бас (электроника или хип-хоп);
  3. плотный «полный» микс (рок или оркестр).

  Приложение предлагает участок с наибольшей громкостью и спектральным разнообразием. Отрывки чередуются по пробам. Зацикливание с кроссфейдом 50 мс на шве.
- **Рендер:** для каждой пробы A и B рендерятся офлайн нашим же C-ядром. 10 с стерео 48 kHz через 16 biquad — миллисекунды.
- **Выравнивание уровня:** интегральная громкость BS.1770 для каждого варианта, нормировка обоих к одному целевому значению (например, громкость нейтрали) с точностью 0.1 dB. Известное ограничение: K-weighting недовзвешивает самый низкий бас (RLB-HPF), поэтому вариант с подъёмом баса может звучать чуть громче, чем считается. Улучшение на потом — модель громкости Zwicker (ISO 532-1). *[вывод]*
- **Воспроизведение:** стенд `AVAudioEngine` (`AVAudioSourceNode` читает из двух PCM-буферов). Переключение A↔B кнопкой или тапом в любой момент, кроссфейд около 15 мс, позиция в отрывке сохраняется. Порядок A/B рандомизирован, подписи нейтральные (A/B). Основной `AVQueuePlayer` на время теста на паузе.
- **Время пробы:** около 20–30 с (ориентир — около 18 с на сравнение в HRTF-тесте).

### 5.5 Как результат становится пресетом

Профиль = коррекция AutoEQ (по модели и режиму) + вкусовые шелфы (bass, treble, mid из argmax апостериорного среднего) + эталонная громкость + авто-преамп. Он привязывается к `uid` текущего маршрута.

Состояние GP (точки и ответы) сохраняется: повторный тест — это дообучение с тёплым стартом, а не новый тест с нуля. Тест можно запустить для каждого маршрута отдельно, а результат одного маршрута использовать как стартовую точку для другого той же модели.

### 5.6 Вариант для машины

- **Условия:** стоянка, безопасное место; двигатель по желанию (с ним шум реалистичнее); громкость магнитолы — обычная «дорожная»; EQ, «surround» и громкость от скорости в машине — в нейтраль; слушатель на месте водителя.
- **Маршрут:** `.carAudio` (CarPlay) либо `.bluetoothA2DP`, помеченный как «машина».
- **Этап A (опционально, later): грубый RTA.**
  - Розовый шум через систему машины; запись микрофоном iPhone в `.measurement`, 20–30 с, телефон двигается «факелом» вокруг головы; сглаживание 1/3 октавы.
  - Поправка на спад микрофона ниже 50 Hz по данным Faber.
  - Из результата — только 3–5 срезающих фильтров на пиках, превышающих сглаженный тренд больше чем на 6 dB. Провалы не поднимать.
  - Предусловие — спайк в машине: не уводит ли открытие микрофона CarPlay или BT в голосовой контекст или HFP. Если уводит, этап A не делать.
- **Этап B: A/B, как в §5.3–5.4,** с другими осями:
  - bass LSC 105 Hz −6…+12 dB: у машины уже есть заводская настройка, поэтому ось симметричнее, чем «+13 dB к плоскому» у Dennis;
  - treble HSC 3 kHz −6…+4 dB;
  - опционально баланс L/R ±3 dB — водитель сидит не по центру; fade вперёд/назад недоступен, на выходе только стерео;
  - около 12 сравнений; отрывки на дорожной громкости;
  - выравнивание уровня то же (оно цифровое и не зависит от громкости машины).
- **Поправка на ходу.** С учётом AES 15150 (вибрация снижает предпочитаемый бас до 3 dB) после теста предложить пассажиру — не водителю — однократную подстройку одним ползунком баса в движении. Автоматики «на ходу» нет.
- **Тонкомпенсация в машине выключена:** громкость магнитолы неизвестна.

---

## 6. Список фич

### 6.1 Что есть у других (ландшафт)

| Продукт | Ценное | Сомнительное или лишнее для нас |
|---|---|---|
| Poweramp Equalizer (Android; [powerampapp.com](https://powerampapp.com), [Play](https://play.google.com/store/apps/details?id=com.maxmpz.equalizer)) | Параметрический режим (до 64 полос) с типами LP/HP/shelf/BP/PK; раздельно по каналам; преамп; лимитер и компрессор; баланс; **пресеты на устройство с подсказкой AutoEQ при подключении**; импорт AutoEQ `.txt`; подсветка перегрузки | Графические 5–32 полосы как основной интерфейс; «DSP score» и «fidelity score»; режимы перекрытия полос |
| Wavelet (Android; [Features](https://raw.githubusercontent.com/Pittvandewitt/Wavelet/master/docs/Features.md), [docs](https://pittvandewitt.github.io/Wavelet/)) | AutoEQ (5000+), импорт из autoeq.app и squig.link; **лимитер с авто-преампом**; баланс; Equal Loudness по ISO 226; память по устройству | Виртуалайзер, реверб, bass tuner с типами компрессора |
| Neutron (Android и **iOS**; [neutroncode.com](https://neutroncode.com/apps/player), [App Store](https://apps.apple.com/ml/app/neutron-music-player/id766858884)) | PEQ 4–130 полос по каналам; FRC с AutoEQ; **Adaptive Loudness Compensation от громкости**; crossfeed; компрессор и лимитер; сабсоник; нормализация с преампом после DSP | Ambiophonic RACE, псевдостерео, дизеринг (для нас бессмысленны) |
| Equalizer APO + Peace (Windows; [Peace](https://sourceforge.net/projects/peace-equalizer-apo-extension)) | Неограниченные фильтры, график, AutoEQ, crossfeed, тонкомпенсация, **автоматика по устройству**, тест слуха | Конволюция и VST — не наш масштаб |
| Roon MUSE ([docs](https://help.roonlabs.com/portal/en/kb/articles/muse)) | PEQ, «procedural EQ», crossfeed, **управление запасом с индикатором клиппинга**, 64-bit float | Конволюция, SRC — избыточно |
| Sonarworks SoundID ([soundid](https://sonarworks.com/soundid)) | **Три слоя: коррекция + A/B-предпочтение + слух**; Equal Loudness; PEQ | — |
| Mimi / Apple / Samsung / Sennheiser (см. §2.1) | Аудиограмма и тест; дискретный A/B у Apple; X–Y у Sennheiser | Свой пороговый тест без калибровки |
| Boom (macOS/Windows) | По сниппету гайда — системный и попрограммный EQ; детали не изучены **[не проверено]** | — |

### 6.2 Must

- Движок на tap (PreEffects) с C-ядром на `vDSP_biquadm`: до 16 секций на канал, типы PK, LSC, HSC, HP; параметры без блокировок; сглаживание через SetTargets; громкость трека внутри tap.
- Импорт AutoEQ `ParametricEQ.txt` (вставка текста или файл) и встроенные профили для своих устройств (AirPods Pro 2, Max, 4 в нужных режимах).
- Профили с автопереключением по маршруту (`uid`, `.carAudio`), ручное закрепление, тост.
- Авто-преамп, soft-knee лимитер (−1 dBFS), индикатор срабатывания лимитера.
- Гайд-тест для наушников (2 оси, 12 сравнений, выравнивание уровня, контрольные пары, подтверждение).
- График суммарной АЧХ: коррекция, вкус и итог отдельными слоями.
- Bypass с выровненным уровнем.

### 6.3 Should

- Вариант теста для машины (этап B) и профиль «Машина».
- Тонкомпенсация (Fierro-shelf от `outputVolume`, калибровка эталона для каждого маршрута).
- Расширенный режим теста (3 оси, 20 сравнений) и дообучение с тёплым стартом.
- Баланс L/R; раздельный по каналам EQ (используется коррекцией, если профиль AutoEQ L≠R).
- Ручной PEQ-редактор (до 10 пользовательских фильтров поверх слоёв).
- Чтение аудиограммы из HealthKit (только показ и подсказка баланса) и предупреждение о Headphone Accommodations / Media Assist.
- Экспорт и импорт профиля текстом (формат, совместимый с `ParametricEQ.txt`, плюс собственные поля).
- Выбор варианта AutoEQ по режиму AirPods (ANC / Transparency) и по уровню (варианты crinacle по dB).

### 6.4 Later

- Crossfeed (bs2b, мягкий пресет).
- Грубый RTA машины с микрофона iPhone (после спайка по CarPlay-микрофону).
- 2D-пэд «теплее/ярче × темнее/тоньше» для быстрой подстройки (2DEQ / Sennheiser X–Y).
- Динамический EQ / многополосная компрессия (Mimi-подобная).
- Модель громкости Zwicker для выравнивания уровня.
- Tap для HLS (iOS 27 TrackMixID), если HLS появится.
- Идея без источника: компенсация шума дороги по скорости из GPS (требует разрешения на геолокацию; польза не доказана **[не проверено]**).

### 6.5 Не делать (гиммики)

- Виртуалайзер, «3D», реверб, «surround».
- Жанровые пресеты и «Bass Boost».
- 31/32-полосный графический EQ как основной интерфейс (ручной PEQ закрывает потребность).
- Апсемплинг, «hi-res», дизеринг.
- Собственный пороговый тест слуха.
- «DSP score».

---

## 7. Риски и открытые вопросы

1. **Gapless с tap** — неизвестно **[не проверено]**. Блокирующий спайк. Если tap ломает gapless, остаются вариант B (полный `AVAudioEngine`) или попытка с одной композицией (`AVMutableComposition` с несколькими треками и одним tap) — тоже **[не проверено]**.
2. **Сброс состояния фильтров на стыке треков** даёт переходный процесс. Передавать состояние между tap'ами рискованно (гонки: следующий item может предварительно рендериться параллельно). Сначала измерить, слышно ли.
3. **Задержка смены параметров в tap** (опережение AUDeferredRenderer) неизвестна. Для ползунков, вероятно, некритично; A/B вынесен в стенд.
4. **Время жизни и утечки tap** (finalize, баг iOS 17.1 с несколькими плеерами). Нужны стресс-тест и Instruments.
5. **RT-безопасность в Swift 6:** strict concurrency и C-колбэки. Решение — C-цель. Проверить, поддерживает ли Xcode RTSan **[не проверено]**.
6. **Adaptive EQ AirPods** (нельзя отключить, правит НЧ и СЧ в реальном времени) может частично гасить наш подъём баса **[не проверено]**. Режимы ANC и Transparency меняют АЧХ, а API режима, похоже, нет **[не проверено]**.
7. **Headphone Accommodations / Media Assist** — возможна двойная компенсация. Состояние, похоже, не читается **[не проверено]**.
8. **Spatial Audio / «Spatialize Stereo»** — системная обработка после нашего EQ. Влияние на результаты теста — **[не проверено]**. Тест проводить в том режиме, в котором пользователь слушает.
9. **Стабильность `uid`** между версиями iOS и прошивками **[не проверено]**. Есть запасной вариант через `portName` с подтверждением.
10. **CarPlay:** микрофон для RTA (голосовой контекст), поведение `outputVolume` на CarPlay **[не проверено]**; громкость магнитолы не видна.
11. **`outputVolume`** не равен SPL, квантуется (по форуму на 16 шагов **[не проверено]**). Тонкомпенсация привязана к субъективному эталону.
12. **Выравнивание уровня по BS.1770** неидеально для больших изменений НЧ, есть небольшой сдвиг в пользу подъёма баса.
13. **Огромные фильтры AutoEQ** (AirPods 4 ANC: +12.7 / −13.2 dB) съедают запас и чувствительны к посадке. Ограничивать и обрезать.
14. **Измерения на стенде отличаются от уха пользователя**, особенно выше 5–6 kHz у вкладышей. Не доверять коррекции на высоких частотах слишком сильно; вкусовая ось treble отчасти это компенсирует. *[вывод]*
15. **Не проверены:** алгоритм преампа и цели AutoEQ по умолчанию; лицензия данных AutoEQ (для личного приложения некритично); наличие AirPods Max 2 в AutoEQ.
16. **iOS 26 против 27:** TrackMixID только в iOS 27. Новые API — под `#available`.
17. **Шум ответов пользователя:** при 2–3 осях нормально, на 4+ осях повторяемость падает (PMC11938855). Не расширять пространство без нужды.

---

## 8. Источники

### Аудиограмма и слух (1a)

- [support.apple.com/en-us/102663](https://support.apple.com/en-us/102663) — Headphone Accommodations: Custom Audio Setup — это A/B предпочтений на речи и музыке, 3 профиля × 3 силы.
- [support.apple.com/en-us/120634](https://support.apple.com/en-us/120634) — Hearing Test / Hearing Aid на AirPods Pro 2.
- [Apple: Hearing Health Features on AirPods Pro 2 (Oct 2024)](https://www.apple.com/health/pdf/Hearing_Health_Features_on_AirPods_Pro_2_October_2024.pdf) — GP-классификация и активное обучение; MAD 4PTA 1.81 dB, 98.4% ±10 dB; 24 субполосы, регулировки ±6 / ±4.5 dB.
- [PubMed 41793292](https://pubmed.ncbi.nlm.nih.gov/41793292) — независимая проверка Apple Hearing Test: 86.5% в пределах 10 dB, медиана 5.5 мин.
- [HKAudiogramSample](https://developer.apple.com/documentation/healthkit/hkaudiogramsample) и [HKAudiogramSensitivityPoint](https://developer.apple.com/documentation/healthkit/hkaudiogramsensitivitypoint) — формат аудиограммы в HealthKit.
- [Supported capabilities (iOS)](https://developer.apple.com/help/account/reference/supported-capabilities-ios) — HealthKit доступен Personal Team.
- [PMC9764761](https://pmc.ncbi.nlm.nih.gov/articles/PMC9764761) — тест Mimi (Békésy), частоты, валидация.
- [mimi.io/faq/hearing-test-app](https://mimi.io/faq/hearing-test-app) — описание теста Mimi.
- [Mimi white paper «Beyond EQ» (Apr 2026)](https://marketing.mimi.io/white-paper/Mimi+Hearing+Technologies+-+Beyond+EQ+-+Why+hearing-aware+Sound+Personalization+requires+non-linear+processing+-+April+2026.pdf) — почему для слуха нужна нелинейная обработка.
- [Mimi white paper «Why Linear Processing is Insufficient» (2024)](https://marketing.mimi.io/white-paper/Mimi+Hearing+Technologies_Why+Linear+Processing+is+Insufficient+to+Compensate+for+Hearing+Loss_June+2024.pdf) — то же, ранняя версия.
- [Mimi for Headphones (Jan 2026)](https://marketing.mimi.io/downloads/Mimi+for+Headphones+-+January+2026.pdf) — продуктовые цифры: подстройка, ISO 7029, 6 млн тестов.
- [howtogeek: Samsung Adapt Sound](https://howtogeek.com/galaxy-phone-has-built-in-hearing-test-that-customizes-headphone-audio) — тон-тест меньше минуты, EQ по ушам.
- [newsroom.sennheiser.com](https://newsroom.sennheiser.com/your-headphones-your-sound-g011v1) — Sound Personalization: предпочтения и X–Y, учёт уровня.
- [Sennheiser MTW4 FAQ](https://global.sennheiser-hearing.com/pages/mtw4-faq) — Sound Check и персонализация.
- [PMC4906240](https://pmc.ncbi.nlm.nih.gov/articles/PMC4906240) — ошибки некалиброванной аудиометрии (≈ 4.9 / 4.03 / 8.4 dB).
- [PMC7201107](https://pmc.ncbi.nlm.nih.gov/articles/PMC7201107) — сравнение калиброванных и некалиброванных приложений (uHear: 67% в пределах 10 dB).
- [PMC8606721](https://pmc.ncbi.nlm.nih.gov/articles/PMC8606721) — вкладыши хуже на 125–250 Hz.
- [PubMed 3743918](https://pubmed.ncbi.nlm.nih.gov/3743918) — NAL (Byrne & Dillon 1986), 0.46 × HTL и поправки C(f).
- [PubMed 2210105](https://pubmed.ncbi.nlm.nih.gov/2210105) — правило половинного усиления переоценивает усиление на 1–2 kHz.
- [PubMed 7437585](https://pubmed.ncbi.nlm.nih.gov/7437585) — контекст правила половинного усиления (содержание по сниппету, полный текст не читан).

### Предпочтения и байесовские методы (1b)

- [ieeexplore 6975061](https://ieeexplore.ieee.org/document/6975061) — IHAPS: GP, степень предпочтения, 10–20 сравнений для ≤ 4 параметров.
- [PubMed 34594090](https://pubmed.ncbi.nlm.nih.gov/34594090) — Widex SoundSense Learn (Balling 2021).
- [Widex evidence PDF 2021](https://widexpro.com/-/media/widex/global/files/evidence/Widex-evidence_2021-09_The-Collaboration-between-Hearing-Aid-Users-and-Artificial-Intelligence.pdf) — 3 полосы, диапазоны, EI.
- [PubMed 31104581](https://pubmed.ncbi.nlm.nih.gov/31104581) — Jensen 2019: качество звука улучшилось, разборчивость — нет.
- [Brochu, de Freitas, Ghosh, NIPS 2007](https://proceedings.neurips.cc/paper/2007/file/b6a1085a27ab7bff7550f8a3bd017df8-Paper.pdf) — активное обучение предпочтений, Thurstone–Mosteller, EI, априорные гиперпараметры.
- [PMC11938855](https://pmc.ncbi.nlm.nih.gov/articles/PMC11938855) — непоследовательность растёт с размерностью.
- [PubMed 30522300](https://pubmed.ncbi.nlm.nih.gov/30522300) — байесовская оптимизация компрессии, 2 × 20 проб.
- [arXiv 2406.09634](https://arxiv.org/pdf/2406.09634) — байесовская оптимизация по полосам независимо.
- [Cartwright & Pardo, ISMIR 2013](https://interactiveaudiolab.github.io/assets/papers/cartwright-pardo-ismir13.pdf) — SocialEQ.
- [Sabin & Pardo 2009, ACM](https://dl.acm.org/doi/10.1145/1640233.1640339) — 2DEQ.
- [Seetharaman & Pardo, Audealize, JAES](https://pseeth.github.io/public/papers/seetharaman_pardo_audealize_jaes.pdf) — карта слов, 432 пользователя.
- [PubMed 32003285](https://pubmed.ncbi.nlm.nih.gov/32003285) — Sabin 2020: самонастройка двумя колёсами, ±1.8 dB от аудиолога.
- [sonarworks.com/soundid](https://sonarworks.com/soundid) — три слоя; в среднем 16 сравнений.
- [Sonarworks A/B test FAQ](https://support.sonarworks.com/hc/en-us/articles/20425227710738-What-is-A-B-sound-comparison-test) — устройство A/B-теста.
- [MusicTech review](https://musictech.com/reviews/studio-recording-gear/sonarworks-sound-id-and-sound-id-listen) — обзор SoundID, длительность и функции.
- [AES 22696 (Olive 2024)](https://aes.org/publications/elibrary-page/22696.pdf) — сегменты предпочтений для внутриканальных на 5128 (72 / 28%).
- [ProSoundWeb: proper listening tests](https://prosoundweb.com/discerning-differences-how-to-conduct-proper-useful-listening-tests) — выравнивание уровня до 0.1 dB.
- [ITU-R BS.1770-5](https://itu.int/dms_pubrec/itu-r/rec/bs/R-REC-BS.1770-5-202311-I!!PDF-E.pdf) — K-weighting, гейтинг, LKFS.

### Цели и AutoEQ (1c)

- [Olive, Acoustics Today 2022](https://acousticstoday.org/wp-content/uploads/2022/03/The-Perception-and-Measurement-of-Headphone-Sound-Quality-What-Do-Listeners-Prefer-Sean-E.-Olive.pdf) — обзор исследований Harman, r = 0.86 / 0.91, сегменты.
- [AES 20289](https://aes.org/publications/elibrary-page?id=20289) — исследование цели для внутриканальных Harman.
- [SoundGuys: Harman targets for B&K 5128](https://soundguys.com/harman-research-targets-the-bruel-kjaer-5128-112247) — 5128 DF наименее предпочтителен, Harman Beta.
- [SoundGuys: preference curve validated](https://soundguys.com/harman-target-soundguys-preference-curve-validated-125420) — валидация кривой SoundGuys.
- [forum.headphones.com: Olive & Dan Clark 2025](https://forum.headphones.com/t/new-study-by-dr-olive-and-dan-clark-on-the-harman-target-and-its-compatibility-or-lack-thereof-with-current-measurement-rigs/26699) — новая предпочитаемая цель для 5128 и GRAS 45CA-10.
- [forum.headphones.com: upper treble study](https://forum.headphones.com/t/research-new-standard-for-in-ear-target-curve-for-upper-treble/24709) — предпочтения на верхних частотах (пересказ, не проверено).
- [github.com/jaakkopasanen/AutoEq](https://github.com/jaakkopasanen/AutoEq) — база и форматы AutoEQ.
- [AutoEQ results/INDEX.md](https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/INDEX.md) — индекс профилей.
- [AutoEQ: AirPods Max (oratory1990)](https://github.com/jaakkopasanen/AutoEq/blob/master/results/oratory1990/over-ear/Apple%20AirPods%20Max) — фильтры и преамп.
- [AutoEQ: AirPods Pro 2 (Rtings 5128)](https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/Rtings/Bruel%20%26%20Kjaer%205128%20in-ear/Apple%20AirPods%20Pro2/Apple%20AirPods%20Pro2%20ParametricEQ.txt) — ParametricEQ, преамп −3.1.
- [AutoEQ: AirPods Pro 2 (HypetheSonics)](https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/HypetheSonics/GRAS%20RA0045%20in-ear/Apple%20Airpods%20Pro%202/Apple%20Airpods%20Pro%202%20ParametricEQ.txt) — ParametricEQ, преамп −3.1.
- [AutoEQ: AirPods 4 ANC on (Rtings)](https://github.com/jaakkopasanen/AutoEq/tree/master/results/Rtings/Bruel%20&%20Kjaer%205128%20earbud/Apple%20AirPods%204%20(ANC%20on)) — большие противонаправленные фильтры, преамп −6.2.
- crinacle 711, AirPods Pro 2 (ANC mode и варианты 56/60/73/91 dB) — в `results/crinacle/711 in-ear/` репозитория AutoEQ; бас зависит от уровня.
- [eqbase.app: AirPods 4](https://eqbase.app/headphones/apple-airpods-4-eq-mac) — сводка пресетов AutoEQ для AirPods 4.
- [Apple Newsroom 2019 (AirPods Pro)](https://apple.com/newsroom/2019/10/apple-reveals-new-airpods-pro-available-october-30) — Adaptive EQ подстраивает НЧ и СЧ под ухо.
- [Apple Newsroom 2021 (AirPods 3)](https://apple.com/newsroom/2021/10/introducing-the-next-generation-of-airpods) — Adaptive EQ работает в реальном времени по внутреннему микрофону.
- [MacRumors 2026: AirPods Max 2](https://macrumors.com/2026/03/16/airpods-max-2-audio-improvements) — Adaptive EQ расширен на более высокие частоты.

### Машина (1d)

- [AES elib 17950 (Dennis, Nissan)](https://aes.org/e-lib/browse.cfm?elib=17950) — предпочтение +13 dB баса, −2 dB верха в машине.
- [AES elib 15150](https://aes.org/e-lib/browse.cfm?elib=15150) — вибрация снижает предпочитаемый бас до 3 dB.
- [AES 17042](https://aes.org/publications/elibrary-page?id=17042) — предпочтения для колонок против наушников.
- [miniDSP: microphone techniques in car cabins](https://minidsp.com/applications/car-audio/1-microphone-techniques-car-cabins) — пространственное усреднение, движение микрофона.
- [NorCal: advanced pink noise](https://norcalrep.com/advanced_pink) — RTA-практика в авто.
- [Faber forum: iPhone mic correction](https://faberacoustical.com/forum/d/403-frequency-correction-for-13-octave/12) — спад −3 dB около 50 Hz, −12…−15 dB на 20 Hz.
- [Faber, Acoustics Today 2017](https://acousticstoday.org/wp-content/uploads/2017/06/2-faber.pdf) — режим measurement с iOS 6, HPF и AGC.
- [AVAudioSession.Mode.measurement](https://developer.apple.com/documentation/avfaudio/avaudiosession/mode-swift.struct/measurement) — минимизация системной обработки.
- [Apple forums 850838](https://developer.apple.com/forums/thread/850838) — что отключает measurement, не документировано.
- [Apple forums 839130](https://developer.apple.com/forums/thread/839130) — микрофон и контекст громкости на CarPlay.

### Тонкомпенсация (1e)

- [ISO 226:2023 (iTeh)](https://standards.iteh.ai/catalog/standards/iso/29732326-85b6-4a3d-817b-88584f147762/iso-226-2023) — текущая редакция стандарта.
- [Suzuki et al., ревизия ISO 226](https://waseda.elsevierpure.com/en/publications/revision-of-iso-226-normal-equal-loudness-level-contours-from-200) — разница с 2003 не больше 0.6 dB.
- [Fierro, Rämö, Välimäki, SMC 2019](https://www.smc2019.uma.es/articles/S2/S2_01_SMC2019_paper.pdf) — shelf первого порядка, ±1 dB.
- [Equalizer APO LoudnessCorrectionFilter.cpp](https://github.com/mirror/equalizerapo/blob/53d885f7/filters/loudnessCorrection/LoudnessCorrectionFilter.cpp) — реализация тонкомпенсации (LS 75 Hz, HS 10 kHz).
- [dsnyder0pc/iso-226](https://github.com/dsnyder0pc/iso-226) — PEQ-пресеты для каждого уровня, эталон 83 dB.
- [AVAudioSession.outputVolume](https://developer.apple.com/documentation/avfaudio/avaudiosession/outputvolume) — громкость 0…1, KVO.

### Crossfeed (1f)

- [bs2b.sourceforge.io](https://bs2b.sourceforge.io) — параметры и пресеты bs2b.
- [JAES 2015, doi 10.17743/jaes.2015.0022](https://doi.org/10.17743/jaes.2015.0022) — предпочтение crossfeed: ближнее поле лучше симуляции колонок.
- [AES 16521](https://aes.org/publications/elibrary-page?id=16521) — сопутствующая работа по перекрёстным помехам в наушниках.

### Запас и лимитер (1g)

- [Roon: Headroom Management](https://help.roonlabs.com/portal/en/kb/articles/dsp-engine-headroom-management) — клиппинг и минимально-фазовый EQ.
- [FabFilter Pro-L 2: true peak](https://fabfilter.com/help/pro-l/using/truepeaklimiting) — передискретизация и lookahead для true-peak.
- [FabFilter Pro-L: recommended workflow](https://fabfilter.com/help/pro-l/using/recommendedworkflow) — практика потолка.

### Движок iOS

- [Apple forums 45966](https://forums.developer.apple.com/thread/45966) — tap не работает с HLS (DTS).
- [What's new in HLS (WWDC26)](https://developer.apple.com/streaming/Whats-new-HLS.pdf) — tap для любого `AVPlayerItem` через TrackMixID.
- [AVAudioMixInputParametersTrackID (iOS 27+)](https://onestack.dev/ios-reference/AVFoundation/AVAudioMixInputParametersTrackID) — доступность API.
- [gchilds/MTAudioProcessingTap-in-Swift](https://github.com/gchilds/MTAudioProcessingTap-in-Swift) — tap на удалённом mp3, формат float32 non-interleaved, буферы около 10 мс.
- [SO 16833796](https://stackoverflow.com/questions/16833796/avfoundation-audio-processing-using-avplayers-mtaudioprocessingtap-with-remote) — tap с удалёнными ассетами, ожидание треков.
- [QA1783](https://developer.apple.com/library/content/qa/qa1783/_index.html) / [форум 90879](https://developer.apple.com/forums/thread/90879) — PreEffects и PostEffects против volume.
- [SO 53857963](https://stackoverflow.com/questions/53857963/avplayerlooper-avcomposition-with-avmutableaudiomixinputparameters-volume-is) — нестабильная громкость с PostEffects.
- [SO 19202306](https://stackoverflow.com/questions/19202306/how-do-you-release-an-mtaudioprocessingtap) — освобождение tap.
- [SO 46890403](https://stackoverflow.com/questions/46890403/correctly-deallocating-mtaudioprocessingtapref-in-swift3-2-4) — освобождение в Swift, лишний release.
- [Apple forums 746592](https://developer.apple.com/forums/thread/746592) — баг finalize в iOS 17.1 при нескольких плеерах.
- [Apple AudioTapProcessor sample](https://developer.apple.com/library/content/samplecode/AudioTapProcessor/Listings/AudioTapProcessor_MYAudioTapProcessor_m.html) — AudioUnit внутри tap.
- [SO 27368133](https://stackoverflow.com/questions/27368133/using-multiple-audiounits-with-mtaudioprocessingtap-on-ios?rq=3) — цепочка AU в tap.
- [jeffvautin: tap + biquad demo](https://jeffvautin.com/2016/05/mtaudioprocessingtap-biquad-demo) — vDSP biquad в tap.
- [cidre ProcessCb (зеркало заголовка)](https://docs.rs/cidre/latest/cidre/mt/audio_processing_tap/type.ProcessCb.html) — вызывающая сторона поглощает задержку; RT-ограничения.
- [Swift forums 65372](https://forums.swift.org/t/is-swift-really-not-performant-enough-for-realtime-audio/65372) — Swift и реальное время.
- [Swift UnderscoredAttributes.md](https://github.com/swiftlang/swift/blob/main/docs/ReferenceGuides/UnderscoredAttributes.md) — `@_noLocks` / `@_noAllocation`.
- [Clang RealtimeSanitizer](https://clang.llvm.org/docs/RealtimeSanitizer.html) — RTSan, `nonblocking`.
- [vDSP_biquadm_SetTargetsSingle](https://developer.apple.com/documentation/accelerate/1450077-vdsp_biquadm_settargetssingle) — плавная смена коэффициентов.
- [Equalizing audio with vDSP](https://developer.apple.com/documentation/accelerate/vdsp/biquadratic_iir_filters/equalizing_audio_with_vdsp) — `vDSP.Biquad` и пример EQ.
- [RBJ Audio EQ Cookbook (W3C)](https://w3.org/2011/audio/audio-eq-cookbook.html) — формулы фильтров.
- [SO 15755166](https://stackoverflow.com/questions/15755166/trying-to-figure-out-core-audios-nbandeq) — `AUNBandEQ`, максимум 16 полос, нужен `bypass = false`.
- [objc2-avf-audio AVAudioUnitEQ](https://docs.rs/objc2-avf-audio/0.3.0/aarch64-apple-ios/src/objc2_avf_audio/generated/AVAudioUnitEQ.rs.html) — перечень типов фильтров `AVAudioUnitEQ`.
- [TN2258](https://developer.apple.com/library/ios/technotes/tn2258/_index.html) — AAC priming 2112 сэмплов, gapless.
- [dimitris-c/AudioStreaming](https://github.com/dimitris-c/AudioStreaming) — HTTP-стриминг на `AVAudioEngine` с gapless-очередью (для варианта B).

### Маршруты

- [SO 59501241](https://stackoverflow.com/questions/59501241/how-to-detect-what-bluetooth-device-audio-is-coming-out-of) — `uid` на основе MAC, `-tacl` / `-tsco`.
- [Big Nerd Ranch: detecting carAudio](https://bignerdranch.com/blog/detecting-caraudio) — `.carAudio` только для CarPlay; BT машины = A2DP.
- [SO 79061759](https://stackoverflow.com/questions/79061759/is-it-possible-to-detect-when-the-device-is-connected-to-carplay) — CarPlay определяется без entitlement.
- [Apple forums 715244](https://developer.apple.com/forums/thread/715244) — определение CarPlay, проблемы в фоне.

### Ландшафт продуктов

- [powerampapp.com](https://powerampapp.com) и [Poweramp Equalizer (Play)](https://play.google.com/store/apps/details?id=com.maxmpz.equalizer) — функции Poweramp EQ.
- [Wavelet Features.md](https://raw.githubusercontent.com/Pittvandewitt/Wavelet/master/docs/Features.md) — функции Wavelet.
- [Wavelet import docs](https://pittvandewitt.github.io/Wavelet/Import/) — импорт из autoeq.app и squig.link.
- [neutroncode.com/apps/player](https://neutroncode.com/apps/player) — функции Neutron.
- [Neutron crossfeed](https://neutroncode.com/feature_crossfeed) — crossfeed в Neutron.
- [Neutron (App Store)](https://apps.apple.com/ml/app/neutron-music-player/id766858884) — iOS-версия.
- [Peace (SourceForge)](https://sourceforge.net/projects/peace-equalizer-apo-extension) — интерфейс Equalizer APO, автоматика по устройству.
- [equalizer-apo.app/peace](https://equalizer-apo.app/peace) — описание Peace.
- [Roon MUSE](https://help.roonlabs.com/portal/en/kb/articles/muse) — DSP-функции Roon.
- [kb.roonlabs.com/DSP_Engine](https://kb.roonlabs.com/DSP_Engine) — устройство DSP-движка Roon.
