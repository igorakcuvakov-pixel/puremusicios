#pragma once
// C-ABI эквалайзера (§4.4 спеки). Всё, что работает в аудиопотоке, и вся математика фильтров.
#include <MediaToolbox/MediaToolbox.h>
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Секций каскада на канал: вкус 2 + 4 (слоты 23–26) + тонкомпенсация 1 + коррекция 10 + ручные полосы 10 = 27,
/// остальное — запас.
#define EQ_MAX_SECTIONS 32
#define EQ_MAX_CHANNELS 2
#define EQ_SPEC_COUNT (EQ_MAX_SECTIONS * EQ_MAX_CHANNELS)
#define EQ_RING_SLOTS 8
#define EQ_MAX_SETUPS 8
#define EQ_METER_RING 64
#define EQ_METER_FRAME_SAMPLES 1024
#define EQ_NO_TIME INT64_MIN
#define EQ_FLAG_START_OF_STREAM (1u << 8)
#define EQ_FLAG_END_OF_STREAM (1u << 9)
// Кроссфид для наушников (план 10b): bs2b по умолчанию 700 Гц / 4,5 дБ; явная задержка 0,1 мс + групповая
// задержка ФНЧ ≈ 0,22 мс ≈ 0,3 мс — межушная разница колонок под ±30°.
#define EQ_CROSSFEED_CUT_HZ 700.0
#define EQ_CROSSFEED_FEED_DB 4.5
#define EQ_CROSSFEED_DELAY_MS 0.1
#define EQ_XF_MAX_DELAY 64
/// Флаг блока: эквалайзер не нужен (выключен или «Без обработки») — после провала tap пропускает звук
/// бит-в-бит: тождество, только громкость трека, без лимитера.
#define EQ_PARAMS_BYPASS (1u << 0)
/// Флаг блока: усиление считает поток (eq_auto.c) — громкость как без эквалайзера (интегральная K-громкость выхода
/// каскада = входа с начала элемента или смены кривой), но не больше, чем позволяет запас по пику элемента.
#define EQ_PARAMS_AUTO_GAIN (1u << 1)
/// Худший выброс пика над −1 dBFS (весь пик в поднятой полосе), который ловит лимитер, а не авто-громкость, дБ.
#define EQ_AUTO_LIMITER_BUDGET_DB 6.0
/// Подъём громкости у кривой-вырезки — только в известном запасе по пику и не больше этого, дБ.
#define EQ_AUTO_MAX_MAKEUP_DB 6.0
// Лимитер истинного пика (план 25): упреждение 3 мс, потолок −1 dBTP, межсэмпловые пики — 4× передискретизация
// фильтром ITU-R BS.1770-4, приложение 2 (48 отводов: 4 фазы × 12) — тем, что и определяет dBTP; плюс сам сэмпл.
// Задержка детектора — EQ_TP_TAPS / 2 кадров. На других fs — те же нормированные отводы (отклик относительно Найквиста).
#define EQ_LIM_LOOKAHEAD_MS 3.0
#define EQ_LIM_CEILING_DBTP (-1.0)
#define EQ_TP_OVERSAMPLE 4
#define EQ_TP_TAPS 12
/// Окно скользящего минимума W = B + 2H, кадры: B = 3 мс на fs ≤ 192 кГц с запасом.
#define EQ_LIM_MAX_WINDOW 1024
/// Запас на перемену усиления внутри опоры метра (замер худших сигналов, см. LimiterTests), дБ.
#define EQ_LIM_TP_MARGIN_DB 0.1
/// Индикатор «лимитер работает тяжело» (режим «Громче»): ослабление сильнее этого, дБ.
#define EQ_LIM_HARD_DB 3.0
// «Громче» (план 25): трёхполосный максимайзер перед лимитером. Кроссоверы Линквица — Райли 4-го порядка; на полосу —
// RMS-компрессор с мягким коленом по уровню «как если бы поднять на цель», с упреждением 5 мс; подъём полосы = цель +
// её добавка C (долгая потеря полосы в компрессоре: 100-мс блоки, утечка τ 3 с) в пределах 0…EQ_LOUDER_MAX_EXTRA_DB.
#define EQ_LOUDER_MAX_DB 12.0
#define EQ_LOUDER_MAX_EXTRA_DB 3.0
#define EQ_LOUDER_BANDS 3
#define EQ_XO_LOW_HZ 150.0
#define EQ_XO_HIGH_HZ 3000.0
#define EQ_LOUDER_LOOKAHEAD_MS 5.0
#define EQ_LOUDER_MAX_LOOK 1024
#define EQ_LOUDER_ATTACK_MS 5.0
#define EQ_LOUDER_RELEASE_MS 150.0
// Потолок «Громче»: до −5 LUFS и лимитер до −0,3 dBTP (+0,7 дБ к базовому −1,0 dBTP), чтобы ощущаться реально громче.
#define EQ_LOUDER_CEILING_LUFS (-5.0)
#define EQ_LOUDER_MIN_ROOM_DB 0.5
#define EQ_LOUDER_LIM_BOOST_DB 0.7

typedef enum { EQ_IDENTITY = 0, EQ_PK = 1, EQ_LSC = 2, EQ_HSC = 3, EQ_LS1 = 4 } eq_kind;  // LS1 — полка 1-го порядка
typedef struct { uint8_t kind; float freq_hz, gain_db, q; } eq_section_spec;
typedef enum { EQ_SMOOTH = 0, EQ_DIP = 1 } eq_transition;
/// P2 — состояние фильтров общее на пару (fs, каналы); P1 — своё у каждого tap (S10.5).
typedef enum { EQ_STATE_SHARED = 0, EQ_STATE_PER_TAP = 1 } eq_state_policy;
typedef enum { EQ_MODE_OFF = 0, EQ_MODE_FULL = 1, EQ_MODE_GAIN_ONLY = 2, EQ_MODE_PASSTHROUGH = 3 } eq_mode;

/// Блок параметров в кольце. specs — канал-major: specs[c * EQ_MAX_SECTIONS + s].
typedef struct {
    uint32_t version;
    uint32_t transition;           // eq_transition
    uint32_t flags;                // EQ_PARAMS_*
    float chain_gain_db;           // преамп или усиление bypass, ≤ 0
    float max_boost_db;            // EQ_PARAMS_AUTO_GAIN: наибольший подъём кривой, ≥ 0
    float prior_db;                // EQ_PARAMS_AUTO_GAIN: оценка до замера (розовый шум), дБ
    eq_section_spec specs[EQ_SPEC_COUNT];
} eq_params;

/// Снимок состояния движка (атомарное чтение, любой поток).
typedef struct {
    uint32_t published_version;
    uint32_t applied_version;      // у потока, который обработал буфер последним
    uint32_t last_serial;
    uint32_t last_mode;            // eq_mode
    double last_sample_rate;
    int32_t live_taps;             // tap этого движка: init минус finalize
    uint32_t contention;           // P2: буферов, где общий фильтр был занят
    uint64_t limiter_hits;         // сэмплов с ослаблением сильнее −0,1 дБ
} eq_status;

/// Кадр ленты измерителей (§3.10): после громкости трека, до эквалайзера, моно (L+R)/2.
typedef struct { double item_time_s; float rms_db, peak_db, band_db[3]; uint32_t item_serial; float low_db; } eq_meter_frame;

typedef struct eq_engine eq_engine;
typedef struct eq_stream eq_stream;
typedef struct eq_ab_state eq_ab_state;
/// Состояние K-фильтра BS.1770 (две ступени на канал).
typedef struct { double z[EQ_MAX_CHANNELS][2][2]; } eq_kstate;

// Движок (не RT). Создаётся один раз и не освобождается.
eq_engine *eq_engine_create(void);
void eq_engine_set_state_policy(eq_engine *e, eq_state_policy policy);
// Писатель (один поток — MainActor). specs — EQ_SPEC_COUNT записей, flags — EQ_PARAMS_*. Возвращает версию блока.
uint32_t eq_publish(eq_engine *e, const eq_section_spec *specs, float chain_gain_db, eq_transition t, uint32_t flags);
/// Блок с авто-громкостью (EQ_PARAMS_AUTO_GAIN): max_boost_db — подъём кривой, prior_db — громкость до замера.
uint32_t eq_publish_auto(eq_engine *e, const eq_section_spec *specs, float max_boost_db, float prior_db, eq_transition t);
eq_status eq_engine_status(eq_engine *e);
bool eq_debug_read_params(eq_engine *e, eq_params *out);
uint64_t eq_limiter_hits(eq_engine *e);
/// Кадров с ослаблением лимитера сильнее EQ_LIM_HARD_DB («работает тяжело»).
uint64_t eq_limiter_hard_hits(eq_engine *e);
int32_t eq_live_taps(void);
// Кроссфид (план 10b): доля 0…1 (0 — выкл.), к ней рендер идёт рампой 20 мс. Работает и в обходе (bypass) — там
// без лимитера. Любой поток.
void eq_set_crossfeed(eq_engine *e, float amount);
float eq_crossfeed(eq_engine *e);
/// «Громче»: цель подъёма громкости 0…EQ_LOUDER_MAX_DB, дБ (0 — стадия молчит: только упреждение, звук бит-в-бит со
/// сдвигом). Вход и выход — рампой 20 мс (сухое/мокрое), смена цели — 16 дБ/с. Работает только не в обходе
/// (контроллер снимает обход). Любой поток.
void eq_set_louder(eq_engine *e, float target_db);
float eq_louder(eq_engine *e);
/// Подъём «Громче», который звучал последним (цель·доля + добавка C), дБ; 0 — стадия молчит.
float eq_louder_makeup_db(eq_engine *e);
/// Окно стыка A→B (по умолчанию 0,25 с): чужой поток, начавшийся у нуля не позже окна, продолжает состояние P2.
void eq_engine_set_join_window(eq_engine *e, double seconds);

// Дизайн (чистые функции, любой поток, без аллокаций).
void eq_design(eq_section_spec s, double fs, double coeffs_out[5]);       // [b0 b1 b2 a1 a2], a0 = 1
double eq_response_db(const eq_section_spec *s, int n, double fs, double freq_hz);
double eq_kweight_db(double freq_hz);                                    // K-фильтр BS.1770 на 48 кГц
double eq_limiter_static_gr_db(double peak_dbfs);                        // статическая кривая лимитера
/// Статика компрессора полосы band (0 — низ, 1 — середина, 2 — верх) при RMS-уровне level_db (уже с целью), дБ ≤ 0.
double eq_louder_static_gr_db(int band, double level_db);
/// Задержка звука лимитером истинного пика при fs, кадры: D = B + 2H − 1 (B — упреждение 3 мс, H — полудетектор).
int eq_limiter_latency_frames(double fs);
/// Упреждение «Громче», кадры: round(5 мс · fs). Не в обходе звук идёт через него всегда (и без «Громче»).
int eq_louder_latency_frames(double fs);
/// Вся задержка цепочки не в обходе, кадры: упреждение «Громче» + лимитер (393 на 48 кГц).
int eq_processing_latency_frames(double fs);
/// Истинный пик каналов (dBTP) тем же 4× детектором, что у лимитера (BS.1770-4 + сам сэмпл): замеры и тесты.
double eq_true_peak_dbtp(const float *const *ch, int channels, int frames);
/// Границы авто-громкости: снизу −подъём, сверху запас по пику + бюджет лимитера − подъём и не выше запаса
/// (неизвестный запас, NAN, — как нулевой). Конечны при любом входе.
void eq_auto_bounds(float max_boost_db, float headroom_db, double *lo_db, double *hi_db);
void eq_render_offline(const eq_section_spec *specs, int n, double fs,
                       const float *const *in, float *const *out, int channels, int frames, float gain_db);

// Поток — то, что живёт внутри одного tap. create/prepare/unprepare/destroy — не RT, process — RT.
eq_stream *eq_stream_create(eq_engine *e, float item_gain_db);
/// Запас по пику элемента после громкости трека до −1 dBFS (NAN — неизвестен, у потока). До prepare.
void eq_stream_set_headroom(eq_stream *s, float headroom_db);
eq_mode eq_stream_prepare(eq_stream *s, double fs, int channels, bool float_noninterleaved);
/// prepare по формату tap: запоминает, float32 ли звук, — PASSTHROUGH тогда сохраняет громкость трека.
eq_mode eq_stream_prepare_format(eq_stream *s, const AudioStreamBasicDescription *format);
void eq_stream_process(eq_stream *s, float *const *ch, int channels, int frames, int64_t start_frame, uint32_t flags);
/// То, что зовёт tap: буферы как есть. PASSTHROUGH float32 (перемежённый, > 2 каналов) — только громкость трека.
void eq_stream_process_abl(eq_stream *s, AudioBufferList *abl, int frames, int64_t start_frame, uint32_t flags);
void eq_stream_unprepare(eq_stream *s);
void eq_stream_destroy(eq_stream *s);
uint32_t eq_stream_applied_version(const eq_stream *s);
float eq_stream_limiter_gr_db(const eq_stream *s);
/// Задержка звука потоком, кадры: упреждение «Громче» + лимитер истинного пика в полном режиме (не в обходе);
/// 0 — обход, только громкость, PASSTHROUGH.
int eq_stream_latency_frames(const eq_stream *s);
/// Текущее ослабление компрессора полосы band «Громче», дБ ≤ 0 (0 — стадия молчит или пути без фильтра).
float eq_stream_louder_gr_db(const eq_stream *s, int band);
eq_mode eq_stream_mode(const eq_stream *s);
float eq_stream_auto_gain_db(const eq_stream *s);   // текущее авто-усиление, дБ
uint32_t eq_stream_serial(const eq_stream *s);

// Tap: PreEffects, колбэки целиком на C. Swift делает takeRetainedValue() ровно один раз.
OSStatus eq_tap_create(eq_engine *e, float item_gain_db, float headroom_db, MTAudioProcessingTapRef *out);

// Узел движка сохранённых треков (план 10b): pl_process_fn над eq_stream (ctx = eq_stream *). RT.
void eq_node_process(void *ctx, float *const *ch, int channels, int frames, int64_t item_frame, uint32_t flags);

// Лента измерителей (план 11). По умолчанию выключена.
void eq_meters_enable(eq_engine *e, bool on);
bool eq_meters_enabled(eq_engine *e);
bool eq_meters_latest(eq_engine *e, eq_meter_frame *out);
int eq_meters_recent(eq_engine *e, eq_meter_frame *out, int max);         // новые первыми
/// Тесты: писатель занял следующий слот ленты и ещё не начал его писать.
void eq_debug_meter_reserve(eq_engine *e);

// Тест подбора: K-энергия и стенд A/B.
void eq_kstate_reset(eq_kstate *k);
double eq_kweight_block(eq_kstate *k, const float *const *ch, int channels, int frames);  // сумма квадратов
eq_ab_state *eq_ab_create(const float *const *a, const float *const *b, int channels, int frames, double fs);
void eq_ab_destroy(eq_ab_state *ab);
void eq_ab_render(eq_ab_state *ab, float *const *out, int channels, int frames);           // RT
void eq_ab_render_abl(eq_ab_state *ab, AudioBufferList *abl, int frames);                 // RT
void eq_ab_select(eq_ab_state *ab, int which);                                            // 0 = A, 1 = B
int64_t eq_ab_position(eq_ab_state *ab);
float eq_ab_mix(eq_ab_state *ab);                                                         // 0 = A … 1 = B

// Стенд подбора поиском по линии (спека 2026-12-07, §4.3): петля трёх отрывков, 5 секций осей с рампой 40 мс,
// компенсация громкости отрывка, провал 30 + 30 мс на смене линии и отрывка, лимитер eq_lim −1 dBTP.
#define EQ_LINE_AXES 5
#define EQ_LINE_EXCERPTS 3
#define EQ_LINE_RAMP_MS 40.0      // рампа усилений осей и компенсации к новой цели
#define EQ_LINE_BLOCK 32          // коэффициенты пересчитываются раз в 32 кадра (по середине блока)
#define EQ_LINE_DIP_MS 30.0       // новая линия или отрывок: 30 мс вниз, смена на дне, 30 мс вверх
#define EQ_LINE_LIMIT_DB 24.0     // цели стенда (усиления осей и компенсация) зажимаются в ±24 dB
typedef struct eq_line_state eq_line_state;
/// Не RT. ex[e * 2 + c] — 3 отрывка × 2 канала по frames кадров (уже с коррекцией, на −14 LUFS); axes — 5 секций
/// осей (вид, f, Q; усиление не важно). Старт — тишина с подъёмом 30 мс, усиления 0. NULL — нет памяти или отрывок
/// короче двух швов.
eq_line_state *eq_line_create(const float *const *ex, int frames, double fs, const eq_section_spec *axes);
void eq_line_destroy(eq_line_state *s);                                              // не RT
/// Любой поток (пишет один — MainActor): цель — усиления 5 осей (dB) и компенсация каждого отрывка (dB), рампа 40 мс.
/// Не числа и ±∞ — 0, вне ±EQ_LINE_LIMIT_DB — зажимаются.
void eq_line_set(eq_line_state *s, const float *gains_db, const float *comp_db);
/// Новая линия или «шаг сначала»: провал, на дне — цели сразу, отрывок excerpt с начала, состояние фильтров — в ноль.
/// Старый звук гаснет без изменений: к новой цели (и к set после jump) рампы до дна нет.
void eq_line_jump(eq_line_state *s, const float *gains_db, const float *comp_db, int excerpt);
/// Другой отрывок того же шага: провал, на дне — отрывок excerpt с начала, цели те же.
void eq_line_select(eq_line_state *s, int excerpt);
void eq_line_render(eq_line_state *s, float *const *out, int channels, int frames);  // RT
void eq_line_render_abl(eq_line_state *s, AudioBufferList *abl, int frames);         // RT
/// Кадр звучащего отрывка (после шва петли — от начала шва).
int64_t eq_line_position(eq_line_state *s);
/// Звучащий отрывок 0…2.
int eq_line_excerpt(eq_line_state *s);
/// Кадров с ослаблением лимитера сильнее −0,1 dB с создания.
uint64_t eq_line_limiter_hits(eq_line_state *s);

#ifdef __cplusplus
}
#endif
