#pragma once
// Внутренние структуры CEQ: кольцо параметров, фильтр (сетап vDSP + переходы), поток, измерители, стенд A/B.
#include "ceq.h"
#include "eq_low.h"
#include <Accelerate/Accelerate.h>
#include <pthread.h>
#include <stdatomic.h>

/// Слот кольца: seq нечётный — писатель внутри.
typedef struct {
    _Atomic uint32_t seq;
    eq_params params;
} eq_slot;

enum { EQ_DIP_NONE = 0, EQ_DIP_DOWN = 1, EQ_DIP_UP = 2 };

/// Авто-громкость звучащего блока (у фильтра: сейчас и на дне провала).
typedef struct {
    bool on;                          // EQ_PARAMS_AUTO_GAIN и не bypass
    float max_boost_db;
    float prior_db;
} eq_auto_params;

/// Авто-громкость элемента (eq_auto.c): K-энергия входа и выхода каскада блоками по 100 мс с начала элемента
/// (или смены кривой); цель — их отношение, сглаженное оценкой до замера, в границах eq_auto_bounds.
typedef struct {
    double co[2][5];                  // K-фильтр BS.1770 под fs
    double zin[EQ_MAX_CHANNELS][2][2];
    double zout[EQ_MAX_CHANNELS][2][2];
    double blk_in, blk_out;           // текущий блок
    int blk_fill, blk_len;
    double sum_in, sum_out;           // блоки громче −70 LUFS
    int blocks;
    double gate;                      // средний квадрат на −70 LUFS
    float headroom_db;                // NAN — неизвестен
    bool started;
    bool on;
    uint32_t version;                 // блок, под который копится
    double prior_db, lo_db, hi_db;
    double static_prior_db;           // оценка блока до замера (для переноса замера на новую кривую)
    bool informed;                    // цель уже опирается на замер этого элемента
    double gain;                      // применяемое (линейное)
    double target;
    double rate;                      // сглаживание на сэмпл: τ 0,1 с первые 2 с замера, потом 0,5 с
    double rate_fast, rate_slow;
} eq_auto;

/// Лимитер истинного пика с упреждением (план 25, eq_dyn.c). Живёт в фильтре: при P2 стык A→B его не рвёт.
/// Требуемое ослабление пика интервала → скользящий минимум за W = B + 2H → отпускание (дБ) → среднее за B →
/// звук, задержанный на D = B + 2H − 1: кадр и ±H его соседей ослаблены не меньше, чем нужно их пику.
typedef struct {
    int look;                         // B: упреждение (окно среднего), кадры
    int window;                       // W = B + 2H: окно минимума
    int delay;                        // D = B + 2H − 1: задержка звука
    double release;                   // отпускание: 1 − e^(−1/(0,1·fs)), в дБ
    float knee_lin;                   // ниже этого пика ослабления нет (колено − запас)
    float hist[EQ_MAX_CHANNELS][2 * EQ_TP_TAPS];      // вход детектора, двойной: окно всегда сплошное
    int hist_pos;
    float line[EQ_MAX_CHANNELS][EQ_LIM_MAX_WINDOW];   // задержка звука на D
    int line_pos;
    float dq_val[EQ_LIM_MAX_WINDOW];                  // монотонная очередь минимума: значения (дБ) …
    int64_t dq_t[EQ_LIM_MAX_WINDOW];                  // … и кадры
    int dq_head, dq_len;
    int64_t t;                        // кадров с последнего сброса
    float box[EQ_LIM_MAX_WINDOW];     // кольцо среднего
    int box_pos;
    double box_sum;
    double env_db;                    // минимум после отпускания, ≤ 0
    double gr_db;                     // применённое ослабление последнего кадра, ≤ 0
} eq_lim;

/// Биквад (a0 = 1), состояние — в массиве владельца (DF2T, double).
typedef struct { double b0, b1, b2, a1, a2; } eq_bq;

enum { EQ_XO_SECTIONS = 9 };          // низ: ФНЧ×2 + всепропускающий; остаток: ФВЧ×2; середина ФНЧ×2; верх ФВЧ×2

/// «Громче» (план 25, eq_dyn.c): кроссоверы LR4 150 Гц / 3 кГц, RMS-компрессор на полосу с упреждением, подъём
/// полосы = цель + её добавка C. Живёт в фильтре рядом с лимитером: при P2 стык A→B его не рвёт. Не в обходе звук
/// всегда идёт через линию упреждения (look кадров) — и с выключенным «Громче»: задержка цепочки постоянна.
typedef struct {
    eq_bq lp_low, hp_low, ap_high, lp_high, hp_high;
    double z[EQ_MAX_CHANNELS][EQ_XO_SECTIONS][2];
    float line[EQ_MAX_CHANNELS][EQ_LOUDER_BANDS + 1][EQ_LOUDER_MAX_LOOK];   // полосы и сухой сигнал
    int look, pos;
    int warm;                         // кадров до начала смешивания: линии полос ещё не заполнены
    double ms[EQ_LOUDER_BANDS];       // средний квадрат полосы (каналы сцеплены)
    double gr[EQ_LOUDER_BANDS];       // сглаженное ослабление, дБ ≤ 0
    double rms_rate[EQ_LOUDER_BANDS];
    double rms_rate8[EQ_LOUDER_BANDS];
    double att, rel;                  // сглаженное ослабление: 1 − e^(−1/(τ·fs))
    double att8, rel8;
    double blk_in[EQ_LOUDER_BANDS], blk_out[EQ_LOUDER_BANDS];
    int blk_fill, blk_len;
    double sum_in[EQ_LOUDER_BANDS], sum_out[EQ_LOUDER_BANDS];   // с утечкой τ 3 с
    double leak;
    double extra[EQ_LOUDER_BANDS], extra_target[EQ_LOUDER_BANDS], extra_rate, extra_rate8;   // добавки C полос, дБ
    double kco[2][5];                 // K-фильтр: громкость входа стадии
    double kz[EQ_MAX_CHANNELS][2][2];
    double k_blk;                     // K-энергия текущего блока (сумма по каналам)
    double k_est;                     // средний квадрат громких блоков (утечка τ 3 с, быстрый старт)
    int k_blocks, k_fill;
    double target;                    // звучащая цель, дБ (рампой к цели движка)
    double target_step;               // дБ на кадр: 16 дБ/с
    double mix, mix_step;             // сухое/мокрое: 20 мс
    float makeup_lin;                 // звучащий подъём одним числом (для пути без фильтра)
    int tail;                         // хвост кроссоверов после спада, кадры: столько ещё держит дно провала
} eq_max;

/// Каскад EQ_MAX_SECTIONS секций × каналы и всё, что должно жить вместе с его состоянием.
/// P1: у каждого потока свой. P2: общий на (fs, каналы) из таблицы движка.
typedef struct {
    vDSP_biquadm_Setup sec_setup[EQ_MAX_SECTIONS];
    bool sec_active[EQ_MAX_SECTIONS];
    int sec_settle[EQ_MAX_SECTIONS];
    int settle_len;
    double fs;
    int channels;
    bool fresh;                       // ещё ничего не применено: первый блок — сразу, без перехода
    uint32_t handled_version;         // последний блок, который уже разобран
    uint32_t applied_version;         // блок, чьи коэффициенты сейчас звучат
    double gain;                      // сглаженное усиление блока (линейное)
    double gain_target;
    double gain_rate;                 // рост: 1 − e^(−1/(0,01·fs))
    double gain_rate_down;            // спад: 1 − e^(−1/(0,0003·fs)) — коэффициенты vDSP переключаются за ≈ 0,5 мс (M8)
    float coeff_rate;                 // interp_rate vDSP (доля старого значения за сэмпл)
    bool bypass;                      // звучит блок с EQ_PARAMS_BYPASS: каскад — тождество, лимитера нет
    bool pending_bypass;              // bypass блока, который включится на дне провала
    eq_auto_params auto_now;          // авто-громкость звучащего блока
    eq_auto_params auto_pending;      // … и блока на дне провала
    int dip_len;                      // 15 мс в кадрах
    int dip_phase;                    // EQ_DIP_*
    int dip_pos;                      // вниз: после dip_len — удержание дна (выход в обход сливает линию лимитера)
    float pending[EQ_SPEC_COUNT * 5]; // коэффициенты, которые включатся на дне провала
    float pending_gain_db;
    uint32_t pending_version;
    uint32_t last_serial;             // поток, который обрабатывал последним
    int64_t expected;                 // ожидаемый start_frame следующего буфера
    uint64_t last_host;               // mach_absolute_time последнего буфера
    _Atomic int busy;                 // P2: фильтр занят потоком
    // Кроссфид (только стерео): состояние живёт с фильтром — при P2 стык его не рвёт.
    float xf_amount;                  // текущая доля 0…1, рампой к цели движка
    float xf_step;                    // шаг рампы: 1 / (0,02·fs)
    float xf_a;                       // ФНЧ 1-го порядка: 1 − e^(−2π·fc/fs)
    float xf_g;                       // r / (1 + r), r = 10^(−feed/20)
    float xf_lp;                      // состояние ФНЧ
    int xf_len;                       // задержка, кадры
    int xf_pos;
    float xf_line[EQ_XF_MAX_DELAY];   // линия задержки разности R − L
    eq_max mx;                        // «Громче» (не в обходе), перед лимитером
    eq_lim lim;                       // лимитер истинного пика (не в обходе)
} eq_filter;

/// Измерители одного потока: 4 моно-секции и накопители кадра.
typedef struct {
    double fs;
    double co[4][5];                  // LP2 250, HP2 250, LP2 4000, HP2 4000
    double z[4][2];
    double sum, band[3];
    float peak;
    int count;
    int64_t start;                    // кадр начала окна или EQ_NO_TIME
    eq_low low;                       // огибающая баса 30–150 Гц (eq_low.h)
    int64_t next;                     // где ждём следующий буфер; разрыв — огибающая с нуля
} eq_meter_state;

/// Слот ленты: index — номер кадра от начала (под seqlock), читатель сверяет его с ожидаемым (M1).
typedef struct {
    _Atomic uint32_t seq;
    uint64_t index;
    eq_meter_frame frame;
} eq_meter_slot;

struct eq_engine {
    eq_slot ring[EQ_RING_SLOTS];
    _Atomic uint32_t latest;
    uint32_t version;                 // только писатель
    _Atomic uint32_t published;
    _Atomic int policy;               // eq_state_policy
    pthread_mutex_t table_lock;       // только prepare (не RT)
    eq_filter *table[EQ_MAX_SETUPS];  // P2
    int table_count;
    _Atomic uint32_t next_serial;
    _Atomic uint64_t limiter_hits;
    _Atomic uint64_t limiter_hard_hits;
    _Atomic uint32_t contention;
    _Atomic int32_t live_taps;
    _Atomic uint32_t last_serial;
    _Atomic uint32_t last_mode;
    _Atomic uint32_t last_applied;
    _Atomic uint64_t last_fs_bits;
    uint64_t join_ticks;              // 0,25 с в тиках mach_absolute_time
    _Atomic uint32_t crossfeed_bits;  // float доля кроссфида 0…1
    _Atomic uint32_t louder_bits;     // float цель «Громче», дБ
    _Atomic uint32_t louder_gain_bits;    // float звучащий подъём «Громче», линейно (путь «фильтр занят»)
    _Atomic bool meters_on;
    _Atomic uint64_t meter_count;
    eq_meter_slot meters[EQ_METER_RING];
};

struct eq_stream {
    eq_engine *engine;
    uint32_t serial;
    float item_gain;                  // 10^(item_gain_db/20), ≤ 1
    float headroom_db;                // запас по пику после громкости трека до −1 dBFS; NAN — неизвестен
    eq_mode mode;
    bool format_float32;              // PASSTHROUGH: звук float32 — громкость трека применима (M6)
    double fs;
    int channels;
    eq_filter *own;                   // P1
    eq_filter *shared;                // P2
    eq_params block;                  // последняя целая копия из кольца
    bool has_block;
    double lim_env_db;                // мгновенный лимитер пути без фильтра (занят, девятая fs): ослабление, ≤ 0
    double lim_release;               // 1 − e^(−1/(0,1·fs))
    uint32_t applied_version;
    eq_meter_state meter;
    eq_auto au;
};

struct eq_ab_state {
    float *buf[2][EQ_MAX_CHANNELS];   // [A/B][канал]
    int channels;
    int frames;
    int seam;                         // шов петли, кадры
    float *seam_ramp;                 // sin(π/2·(j + 0,5)/seam)
    double step;                      // 1 / кадры кроссфейда A↔B
    double mix;                       // 0 = A … 1 = B
    int64_t pos;
    _Atomic int target;
    _Atomic int64_t position;
    _Atomic uint32_t mix_bits;
};

/// Цель стенда линии: читается под seqlock `target_seq` (нечётный — писатель внутри), как eq_read_block.
typedef struct {
    uint32_t version;                 // растёт на каждой записи цели
    uint32_t reset;                   // растёт на jump: эта цель ждёт дна провала (под тем же seqlock, что и version)
    float gains[EQ_LINE_AXES];
    float comp[EQ_LINE_EXCERPTS];
} eq_line_target;

/// Фаза провала стенда линии (`eq_line_state.dip_phase`).
enum { EQ_LINE_STEADY = 0, EQ_LINE_DOWN = 1, EQ_LINE_UP = 2 };

/// Стенд подбора поиском по линии (eq_line.c; создание — eq_engine.c).
struct eq_line_state {
    float *buf[EQ_LINE_EXCERPTS * EQ_MAX_CHANNELS];   // [отрывок·2 + канал]
    int frames;
    int seam;                         // шов петли 50 мс, кадры
    float *seam_ramp;                 // sin(π/2·(j + 0,5)/seam)
    double fs;
    eq_section_spec axes[EQ_LINE_AXES];
    // Писатель (MainActor) → аудиопоток.
    _Atomic uint32_t target_seq;
    eq_line_target target;
    _Atomic uint32_t dip_req;         // растёт на jump и select
    _Atomic int excerpt_req;
    // Только аудиопоток.
    uint32_t seen_version, seen_dip, seen_reset;
    int excerpt;
    int64_t pos;
    double g_from[EQ_LINE_AXES], g_to[EQ_LINE_AXES];         // рампа усилений осей, dB
    double c_from[EQ_LINE_EXCERPTS], c_to[EQ_LINE_EXCERPTS]; // рампа компенсации, dB
    int ramp_len, ramp_pos;
    int block_left;                   // кадров до пересчёта коэффициентов
    float designed[EQ_LINE_AXES];     // усиления, под которые посчитаны co
    double co[EQ_LINE_AXES][5];
    double z[EQ_MAX_CHANNELS][EQ_LINE_AXES][2];
    int dip_phase;                    // EQ_LINE_STEADY / EQ_LINE_DOWN / EQ_LINE_UP
    int dip_len;
    double level;                     // 0…1, провал
    eq_lim lim;
    _Atomic int64_t position;
    _Atomic int excerpt_now;
    _Atomic uint64_t limiter_hits;
};

// eq_rt.c
bool eq_read_block(eq_engine *e, eq_params *out);
// eq_engine.c
eq_filter *eq_filter_new(double fs, int channels);
void eq_filter_free(eq_filter *f);
// eq_auto.c (prepare — не RT, остальное — RT)
void eq_auto_prepare(eq_auto *a, double fs, float headroom_db);
void eq_auto_restart(eq_auto *a, uint32_t version, eq_auto_params p, bool snap);
void eq_auto_clear(eq_auto *a);
int eq_auto_span(const eq_auto *a, int frames);
void eq_auto_feed(eq_auto *a, double (*z)[2][2], const float *const *ch, int channels, int frames, bool output);

/// Следующее значение авто-усиления (на сэмпл).
static inline double eq_auto_step(eq_auto *a) {
    a->gain += (a->target - a->gain) * a->rate;
    return a->gain;
}

// eq_dyn.c (prepare — не RT: зовётся из eq_filter_new; reset и process — RT)
void eq_lim_prepare(eq_lim *l, double fs);
void eq_lim_reset(eq_lim *l);
void eq_lim_process(eq_lim *l, float *const *ch, int channels, int frames, uint64_t *hits, uint64_t *hard);
void eq_lim_process_ceiling(eq_lim *l, float *const *ch, int channels, int frames, float ceiling_boost_db,
                            uint64_t *hits, uint64_t *hard);
void eq_max_prepare(eq_max *m, double fs);
/// Сброс «Громче»: перемотка — фильтры, огибающие и линии упреждения чистые; чужой поток — ещё и замер громкости
/// входа; полный (сломанный буфер, смена обхода) — ещё и цель, смешивание, добавки C.
typedef enum { EQ_MX_SEEK, EQ_MX_NEW, EQ_MX_FULL } eq_mx_reset;
void eq_max_reset(eq_max *m, eq_mx_reset level);
/// Стадия «Громче» не в обходе: неактивна (цель 0, смешивание 0) — только задержка на look кадров, бит в бит.
void eq_max_process(eq_max *m, float *const *ch, int channels, int frames, float goal_db);
/// Цель с учётом потолка громкости: громкость входа + цель ≤ EQ_LOUDER_CEILING_LUFS (≥ 0, ≤ goal).
double eq_max_goal(const eq_max *m, double goal_db);
// eq_auto.c
void eq_k_design(double fs, double co[2][5]);

// eq_meter.c
void eq_meter_feed(eq_engine *e, eq_stream *s, float *const *ch, int channels, int frames, int64_t start);
