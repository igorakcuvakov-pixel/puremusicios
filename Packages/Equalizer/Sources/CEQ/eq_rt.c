// Аудиопоток: чтение кольца, переходы, каскад vDSP_biquadm, усиление, кроссфид, лимитер истинного пика (eq_dyn.c).
// Здесь нет malloc, free, мьютексов, dispatch и Objective-C — это проверяет Tools/check-rt-symbols.sh.
#include "eq_internal.h"
#include <mach/mach_time.h>
#include <math.h>
#include <string.h>

static const float lim_knee_start = 0.79432823f;   // −2 dBFS
/// Сэмпл с модулем больше +60 dBFS (или NaN, бесконечность) — сломанный звук: буфер в ноль, состояние сброшено (M3).
static const float sane_peak = 1e3f;

/// Целая копия блока или false. Рваная копия в out не попадает: читаем во временный блок (M2).
bool eq_read_block(eq_engine *e, eq_params *out) {
    eq_params tmp;
    for (int attempt = 0; attempt < 3; attempt++) {
        uint32_t idx = atomic_load_explicit(&e->latest, memory_order_acquire);
        eq_slot *slot = &e->ring[idx];
        uint32_t s1 = atomic_load_explicit(&slot->seq, memory_order_acquire);
        if (s1 & 1u) continue;
        memcpy(&tmp, &slot->params, sizeof tmp);
        atomic_thread_fence(memory_order_acquire);
        uint32_t s2 = atomic_load_explicit(&slot->seq, memory_order_relaxed);
        if (s1 == s2) {
            memcpy(out, &tmp, sizeof tmp);
            return true;
        }
    }
    return false;
}

static double db_to_lin(double db) { return exp(db * (M_LN10 / 20.0)); }

static bool is_bypass(const eq_params *p) { return (p->flags & EQ_PARAMS_BYPASS) != 0; }

static eq_auto_params auto_params(const eq_params *p) {
    return (eq_auto_params){(p->flags & EQ_PARAMS_AUTO_GAIN) && !is_bypass(p), p->max_boost_db, p->prior_db};
}

static bool section_is_identity(const float *sc, int channels) {
    for (int c = 0; c < channels; c++) {
        const float *q = sc + c * 5;
        if (q[0] != 1.0f || q[1] != 0.0f || q[2] != 0.0f || q[3] != 0.0f || q[4] != 0.0f) return false;
    }
    return true;
}

static void reset_cascade(eq_filter *f) {
    for (int s = 0; s < EQ_MAX_SECTIONS; s++) {
        if (f->sec_active[s]) vDSP_biquadm_ResetState(f->sec_setup[s]);
        f->sec_settle[s] = 0;
    }
}

/// Коэффициенты блока под fs фильтра в раскладке vDSP: (s·N + c)·5. Моно берёт спецификации канала L.
static void design_block(const eq_params *p, double fs, int channels, float *out) {
    for (int s = 0; s < EQ_MAX_SECTIONS; s++) {
        for (int c = 0; c < channels; c++) {
            double co[5];
            eq_design(p->specs[c * EQ_MAX_SECTIONS + s], fs, co);
            for (int k = 0; k < 5; k++) out[(s * channels + c) * 5 + k] = (float)co[k];
        }
    }
}

/// Поставить коэффициенты сразу (и как цель — чтобы старая интерполяция не тянула назад) и обнулить состояние.
static void set_now(eq_filter *f, const float *co) {
    for (int s = 0; s < EQ_MAX_SECTIONS; s++) {
        const float *sc = co + s * f->channels * 5;
        bool active = !section_is_identity(sc, f->channels);
        if (active || f->sec_active[s]) {
            vDSP_biquadm_SetCoefficientsSingle(f->sec_setup[s], sc, 0, 0, 1, (vDSP_Length)f->channels);
            vDSP_biquadm_SetTargetsSingle(f->sec_setup[s], sc, 1.0f, 1e-5f, 0, 0, 1, (vDSP_Length)f->channels);
            vDSP_biquadm_ResetState(f->sec_setup[s]);
        }
        f->sec_active[s] = active;
        f->sec_settle[s] = 0;
    }
}

static void apply_block(eq_filter *f, const eq_params *p) {
    float co[EQ_SPEC_COUNT * 5];
    design_block(p, f->fs, f->channels, co);
    f->handled_version = p->version;
    if (f->fresh) {
        set_now(f, co);
        f->gain = f->gain_target = db_to_lin(p->chain_gain_db);
        f->applied_version = p->version;
        f->bypass = is_bypass(p);
        f->auto_now = auto_params(p);
        f->dip_phase = EQ_DIP_NONE;
        f->dip_pos = 0;
        f->fresh = false;
        return;
    }
    // Смена bypass — всегда провалом: лимитер включается и выключается на дне, где звука нет.
    if (p->transition == EQ_DIP || f->dip_phase == EQ_DIP_DOWN || is_bypass(p) != f->bypass) {
        // Провал побеждает: новые коэффициенты включатся на дне.
        memcpy(f->pending, co, sizeof(float) * (size_t)(EQ_MAX_SECTIONS * f->channels * 5));
        f->pending_gain_db = p->chain_gain_db;
        f->pending_version = p->version;
        f->pending_bypass = is_bypass(p);
        f->auto_pending = auto_params(p);
        if (f->dip_phase == EQ_DIP_UP) {
            int pos = f->dip_len - 2 - f->dip_pos;          // вниз с того же уровня
            f->dip_pos = pos > 0 ? pos : 0;
        } else if (f->dip_phase == EQ_DIP_NONE) {
            f->dip_pos = 0;
        }
        f->dip_phase = EQ_DIP_DOWN;
        return;
    }
    for (int s = 0; s < EQ_MAX_SECTIONS; s++) {
        const float *sc = co + s * f->channels * 5;
        bool want = !section_is_identity(sc, f->channels);
        if (!want && !f->sec_active[s]) continue;
        vDSP_biquadm_SetTargetsSingle(f->sec_setup[s], sc, f->coeff_rate, 1e-5f, 0, 0, 1, (vDSP_Length)f->channels);
        if (want) {
            f->sec_active[s] = true;
            f->sec_settle[s] = 0;
        } else {
            f->sec_settle[s] = f->settle_len;
        }
    }
    f->gain_target = db_to_lin(p->chain_gain_db);
    f->applied_version = p->version;
    f->auto_now = auto_params(p);
}

/// Чистое состояние кроссфида: вместе с ResetState каскада (перемотка, чужой хвост, сломанный буфер).
static void crossfeed_reset(eq_filter *f) {
    f->xf_lp = 0;
    f->xf_pos = 0;
    for (int i = 0; i < f->xf_len; i++) f->xf_line[i] = 0;
}

/// Перемотка, пропуск или чужой хвост в состоянии → ResetState (и чистая линия лимитера). Стык A→B при P2 состояние
/// сохраняет — и хвост A в линии задержки лимитера звучит в начале B. Чужой поток не на стыке (новый элемент с позиции,
/// пересборка) — как свежий фильтр: блок сразу, без провала (M7).
static void continuity(eq_engine *e, eq_filter *f, const eq_stream *s, int64_t start, int frames,
                       uint32_t flags, uint64_t now) {
    if (f->last_serial == s->serial) {
        bool jump = (start != EQ_NO_TIME && f->expected != EQ_NO_TIME && start != f->expected) ||
                    (start == EQ_NO_TIME && (flags & EQ_FLAG_START_OF_STREAM));
        if (jump) {
            reset_cascade(f);
            crossfeed_reset(f);
            eq_max_reset(&f->mx, EQ_MX_SEEK);
            eq_lim_reset(&f->lim);
        }
    } else if (f->last_serial != 0) {
        bool item_start = start == EQ_NO_TIME || (start >= -4096 && start <= 4096);
        bool join = item_start && now - f->last_host <= e->join_ticks;
        if (!join) {
            reset_cascade(f);
            crossfeed_reset(f);
            eq_max_reset(&f->mx, EQ_MX_NEW);
            eq_lim_reset(&f->lim);
            f->fresh = true;
        }
    }
    f->last_serial = s->serial;
    f->expected = start == EQ_NO_TIME ? EQ_NO_TIME : start + frames;
    f->last_host = now;
}

/// Удержание дна провала, кадры: выход в обход ждёт, пока линии упреждения «Громче» и лимитера сольют хвост спада
/// тишиной, иначе их последние кадры (до 22 % уровня) оборвались бы щелчком; со звучащим «Громче» — и хвост его
/// кроссоверов. Вход в обход и обычный провал — без удержания.
static int dip_hold(const eq_filter *f) {
    if (f->bypass || !f->pending_bypass) return 0;
    return f->mx.look + f->lim.delay + (f->mx.mix > 0 ? f->mx.tail : 0);
}

static double dip_level(eq_filter *f) {
    double level = 1;
    if (f->dip_phase == EQ_DIP_DOWN) {
        level = f->dip_pos < f->dip_len ? (double)(f->dip_len - 1 - f->dip_pos) / f->dip_len : 0;
        f->dip_pos++;
    } else if (f->dip_phase == EQ_DIP_UP) {
        level = (double)(f->dip_pos + 1) / f->dip_len;
        if (++f->dip_pos >= f->dip_len) {
            f->dip_phase = EQ_DIP_NONE;
            f->dip_pos = 0;
        }
    }
    return level;
}

static void dip_bottom(eq_filter *f) {
    set_now(f, f->pending);
    f->gain = f->gain_target = db_to_lin(f->pending_gain_db);
    f->applied_version = f->pending_version;
    f->bypass = f->pending_bypass;
    f->auto_now = f->auto_pending;
    f->dip_phase = EQ_DIP_UP;
    f->dip_pos = 0;
}

/// Путь без фильтра (общий занят, девятая fs): мгновенный лимитер по сэмплам — линии задержки здесь нет.
/// Мягкое колено: порог −1 dBFS, колено 2 dB, атака мгновенная, отпускание τ 100 мс, сцепка каналов.
static void limiter(eq_stream *s, float *const *ch, int channels, int frames) {
    double env = s->lim_env_db;
    uint64_t hits = 0;
    for (int i = 0; i < frames; i++) {
        float peak = fabsf(ch[0][i]);
        for (int c = 1; c < channels; c++) peak = fmaxf(peak, fabsf(ch[c][i]));
        double target = peak > lim_knee_start ? eq_limiter_static_gr_db(20 * log10(peak)) : 0;
        if (target < env) env = target;
        else env += (target - env) * s->lim_release;
        if (env > -1e-9) env = 0;
        if (env < 0) {
            float g = (float)db_to_lin(env);
            for (int c = 0; c < channels; c++) ch[c][i] *= g;
            if (env < -0.1) hits++;
        }
    }
    s->lim_env_db = env;
    if (hits) atomic_fetch_add_explicit(&s->engine->limiter_hits, hits, memory_order_relaxed);
}

/// Кроссфид (bs2b-подобный): y = g·ФНЧ(задержка(R − L)); L += y, R −= y. Каждый канал получает задержанный ФНЧ
/// соседнего с долей g, свой теряет столько же на низах; середина (L + R) не меняется — моно проходит бит в бит.
/// Доля идёт к цели рампой 20 мс; на нуле стадия молчит, а включение с нуля начинает с чистого состояния.
static void crossfeed(eq_filter *f, float *const *ch, int frames, float target) {
    if (f->channels != 2 || (f->xf_amount == 0 && target == 0)) return;
    if (f->xf_amount == 0) crossfeed_reset(f);
    float *l = ch[0], *r = ch[1];
    for (int i = 0; i < frames; i++) {
        if (f->xf_amount < target) {
            f->xf_amount += f->xf_step;
            if (f->xf_amount > target) f->xf_amount = target;
        } else if (f->xf_amount > target) {
            f->xf_amount -= f->xf_step;
            if (f->xf_amount < target) f->xf_amount = target;
        }
        float late = f->xf_line[f->xf_pos];
        f->xf_line[f->xf_pos] = r[i] - l[i];
        if (++f->xf_pos == f->xf_len) f->xf_pos = 0;
        f->xf_lp += f->xf_a * (late - f->xf_lp);
        float y = f->xf_g * f->xf_amount * f->xf_lp;
        l[i] += y;
        r[i] -= y;
    }
}

static float crossfeed_target(eq_engine *e) {
    uint32_t bits = atomic_load_explicit(&e->crossfeed_bits, memory_order_relaxed);
    float a;
    memcpy(&a, &bits, sizeof a);
    return a;
}

static float atomic_float(_Atomic uint32_t *bits) {
    uint32_t b = atomic_load_explicit(bits, memory_order_relaxed);
    float v;
    memcpy(&v, &b, sizeof v);
    return v;
}

/// «Громче» перед лимитером (без него — только упреждение, бит в бит); звучащий подъём — в движок для пути
/// «фильтр занят».
static void louder(eq_filter *f, eq_engine *e, float *const *ch, int frames, float goal_db) {
    eq_max_process(&f->mx, ch, f->channels, frames, goal_db);
    float g = f->mx.makeup_lin;
    uint32_t bits;
    memcpy(&bits, &g, sizeof bits);
    atomic_store_explicit(&e->louder_gain_bits, bits, memory_order_relaxed);
}

/// Лимитер истинного пика фильтра и счётчики индикатора.
static void true_peak_limiter(eq_filter *f, eq_engine *e, float *const *ch, int frames) {
    uint64_t hits = 0, hard = 0;
    float ceiling_boost = f->mx.mix > 0 ? (float)(EQ_LOUDER_LIM_BOOST_DB * f->mx.mix) : 0.0f;
    eq_lim_process_ceiling(&f->lim, ch, f->channels, frames, ceiling_boost, &hits, &hard);
    if (hits) atomic_fetch_add_explicit(&e->limiter_hits, hits, memory_order_relaxed);
    if (hard) atomic_fetch_add_explicit(&e->limiter_hard_hits, hard, memory_order_relaxed);
}

/// Каскад, усиление, кроссфид, «Громче» и лимитер по сегментам: дно провала может попасть в середину буфера, а bypass
/// меняется на дне. Отрезок не пересекает и границу 100-мс блока авто-громкости: её вход и выход каскада меряются на
/// одних кадрах. Кроссфид — до лимитера (тот ловит и сумму) и в обходе тоже: там лимитера нет, звук не трогается.
/// «Громче» — только не в обходе, после кроссфида (меряет то, что услышат) и перед лимитером (тот ловит подъём).
static void scale(float *const *ch, int channels, int frames, float g) {
    if (g == 1.0f) return;
    for (int c = 0; c < channels; c++) vDSP_vsmul(ch[c], 1, &g, ch[c], 1, (vDSP_Length)frames);
}

static void run_filter(eq_filter *f, eq_stream *s, float *const *ch, int frames, float crossfeed_to, float louder_to) {
    eq_auto *a = &s->au;
    int off = 0;
    while (off < frames) {
        if (!a->started || a->version != f->applied_version) eq_auto_restart(a, f->applied_version, f->auto_now, !a->started);
        int n = eq_auto_span(a, frames - off);
        int bottom = f->dip_len + dip_hold(f) - f->dip_pos;
        if (f->dip_phase == EQ_DIP_DOWN && bottom < n) n = bottom > 0 ? bottom : 0;
        const float *in[EQ_MAX_CHANNELS];
        float *out[EQ_MAX_CHANNELS];
        for (int c = 0; c < f->channels; c++) {
            in[c] = ch[c] + off;
            out[c] = ch[c] + off;
        }
        if (n > 0) {
            if (!(f->bypass && f->dip_phase == EQ_DIP_NONE)) {
                eq_auto_feed(a, a->zin, in, f->channels, n, false);
                for (int sec = 0; sec < EQ_MAX_SECTIONS; sec++) {
                    if (!f->sec_active[sec]) continue;
                    vDSP_biquadm(f->sec_setup[sec], in, 1, out, 1, (vDSP_Length)n);
                    if (f->sec_settle[sec] > 0) {
                        f->sec_settle[sec] -= n;
                        if (f->sec_settle[sec] <= 0) {
                            f->sec_settle[sec] = 0;
                            f->sec_active[sec] = false;
                            vDSP_biquadm_ResetState(f->sec_setup[sec]);
                        }
                    }
                }
                eq_auto_feed(a, a->zout, (const float *const *)out, f->channels, n, true);
            }
            bool steady = f->dip_phase == EQ_DIP_NONE && fabs(f->gain - f->gain_target) < 1e-12
                          && (!a->on || fabs(a->gain - a->target) < 1e-12);
            if (steady) {
                f->gain = f->gain_target;
                if (a->on) a->gain = a->target;
                scale(out, f->channels, n, (float)(s->item_gain * f->gain * a->gain));
            } else {
                for (int i = 0; i < n; i++) {
                    double rate = f->gain_target < f->gain ? f->gain_rate_down : f->gain_rate;
                    f->gain += (f->gain_target - f->gain) * rate;
                    float g = (float)(s->item_gain * f->gain * dip_level(f) * eq_auto_step(a));
                    for (int c = 0; c < f->channels; c++) out[c][i] *= g;
                }
            }
            crossfeed(f, out, n, crossfeed_to);
            if (!f->bypass) {
                louder(f, s->engine, out, n, louder_to);
                true_peak_limiter(f, s->engine, out, n);
            }
        }
        off += n;
        if (f->dip_phase == EQ_DIP_DOWN && f->dip_pos >= f->dip_len + dip_hold(f)) {
            bool was = f->bypass;
            dip_bottom(f);
            if (was != f->bypass) {                         // лимитер и «Громче» начинают заново, а не со старого
                s->lim_env_db = 0;
                eq_max_reset(&f->mx, EQ_MX_FULL);
                eq_lim_reset(&f->lim);
            }
            eq_auto_restart(a, f->applied_version, f->auto_now, true);   // на дне звука нет: новая цель сразу
        }
    }
}

/// true — все сэмплы конечны и не больше +60 dBFS.
static bool sane(float *const *ch, int channels, int frames) {
    for (int c = 0; c < channels; c++) {
        float mx = 0.0f, sum = 0.0f;
        vDSP_maxmgv(ch[c], 1, &mx, (vDSP_Length)frames);
        vDSP_sve(ch[c], 1, &sum, (vDSP_Length)frames);
        if (!(mx <= sane_peak) || !isfinite(sum)) return false;
    }
    return true;
}

static void silence(float *const *ch, int channels, int frames) {
    for (int c = 0; c < channels; c++) memset(ch[c], 0, sizeof(float) * (size_t)frames);
}

static void report(eq_engine *e, const eq_stream *s) {
    uint64_t bits;
    memcpy(&bits, &s->fs, sizeof bits);
    atomic_store_explicit(&e->last_serial, s->serial, memory_order_relaxed);
    atomic_store_explicit(&e->last_mode, (uint32_t)s->mode, memory_order_relaxed);
    atomic_store_explicit(&e->last_applied, s->applied_version, memory_order_relaxed);
    atomic_store_explicit(&e->last_fs_bits, bits, memory_order_relaxed);
}

void eq_stream_process(eq_stream *s, float *const *ch, int channels, int frames, int64_t start, uint32_t flags) {
    eq_engine *e = s->engine;
    if (frames <= 0 || s->mode == EQ_MODE_OFF) return;
    if (s->mode == EQ_MODE_PASSTHROUGH) {
        report(e, s);
        return;
    }
    if (channels != s->channels) {
        // Число буферов не то, что было в prepare (M4): каскад на s->channels указателей не трогаем.
        scale(ch, channels, frames, s->item_gain);
        report(e, s);
        return;
    }
    if (eq_read_block(e, &s->block)) s->has_block = true;
    if (atomic_load_explicit(&e->meters_on, memory_order_relaxed)) eq_meter_feed(e, s, ch, channels, frames, start);
    eq_filter *f = s->mode == EQ_MODE_FULL ? s->own : NULL;
    bool locked = false;
    if (s->mode == EQ_MODE_FULL && !f && s->shared) {
        int expected = 0;
        if (atomic_compare_exchange_strong(&s->shared->busy, &expected, 1)) {
            f = s->shared;
            locked = true;
        } else {
            atomic_fetch_add_explicit(&e->contention, 1, memory_order_relaxed);
        }
    }
    if (f) {
        continuity(e, f, s, start, frames, flags, mach_absolute_time());
        if (s->has_block && (f->fresh || s->block.version != f->handled_version)) apply_block(f, &s->block);
        // Вход проверяется и до обработки: сломанный сэмпл в линиях упреждения вышел бы только в следующем буфере.
        bool ok_in = sane(ch, channels, frames);
        run_filter(f, s, ch, frames, crossfeed_target(e), atomic_float(&e->louder_bits));
        s->applied_version = f->applied_version;
        if (!ok_in || !sane(ch, channels, frames)) {
            silence(ch, channels, frames);
            reset_cascade(f);
            crossfeed_reset(f);
            eq_max_reset(&f->mx, EQ_MX_FULL);
            eq_lim_reset(&f->lim);
            eq_auto_clear(&s->au);
            s->lim_env_db = 0;
        }
        if (locked) atomic_store(&f->busy, 0);
    } else {
        // GAIN_ONLY (девятая частота дискретизации) — только громкость трека; общий фильтр занят (P2) — плюс усиление блока.
        float block_gain = s->mode == EQ_MODE_FULL && s->has_block ? (float)db_to_lin(s->block.chain_gain_db) : 1.0f;
        float auto_gain = s->mode == EQ_MODE_FULL && s->au.started ? (float)s->au.gain : 1.0f;
        // «Громче» здесь — только звучащий подъём одним числом (уровень не проваливается, пока фильтр занят).
        bool processed = s->mode == EQ_MODE_FULL && s->has_block && !is_bypass(&s->block);
        float louder_gain = processed && eq_louder(e) > 0 ? atomic_float(&e->louder_gain_bits) : 1.0f;
        if (!(louder_gain > 0 && louder_gain < 8)) louder_gain = 1.0f;
        scale(ch, channels, frames, s->item_gain * block_gain * auto_gain * louder_gain);
        if (!(s->has_block && is_bypass(&s->block))) limiter(s, ch, channels, frames);
        if (s->has_block) s->applied_version = s->block.version;
        if (!sane(ch, channels, frames)) silence(ch, channels, frames);
    }
    report(e, s);
}

void eq_stream_process_abl(eq_stream *s, AudioBufferList *abl, int frames, int64_t start, uint32_t flags) {
    if (s->mode == EQ_MODE_PASSTHROUGH) {
        // Формат не для каскада (перемежённый, больше 2 каналов): только громкость трека, если звук float32 (M6).
        float g = s->item_gain;
        if (s->format_float32 && g != 1.0f && frames > 0) {
            for (UInt32 b = 0; b < abl->mNumberBuffers; b++) {
                float *data = abl->mBuffers[b].mData;
                size_t n = (size_t)frames * abl->mBuffers[b].mNumberChannels;
                size_t cap = abl->mBuffers[b].mDataByteSize / sizeof(float);
                if (n > cap) n = cap;
                if (data && n) vDSP_vsmul(data, 1, &g, data, 1, (vDSP_Length)n);
            }
        }
        report(s->engine, s);
        return;
    }
    float *ch[EQ_MAX_CHANNELS] = {NULL, NULL};
    int channels = (int)abl->mNumberBuffers;
    if (channels > EQ_MAX_CHANNELS) channels = EQ_MAX_CHANNELS;
    for (int c = 0; c < channels; c++) ch[c] = abl->mBuffers[c].mData;
    eq_stream_process(s, ch, channels, frames, start, flags);
}

void eq_node_process(void *ctx, float *const *ch, int channels, int frames, int64_t item_frame, uint32_t flags) {
    if (ctx) eq_stream_process((eq_stream *)ctx, ch, channels, frames, item_frame, flags);
}
