// Стенд подбора поиском по линии (спека 2026-12-07, §4.3): петля отрывка с швом 50 мс, 5 секций осей (TDF-II, double)
// с рампой 40 мс, усиление компенсации громкости, провал 30 + 30 мс на смене линии и отрывка, лимитер eq_lim −1 dBTP.
// RT: без malloc, free, мьютексов, dispatch и Objective-C (Tools/check-rt-symbols.sh). Создание и удаление — eq_engine.c.
#include "eq_internal.h"
#include <math.h>
#include <string.h>

static inline double ramp_value(double from, double to, int pos, int len) {
    return pos >= len ? to : from + (to - from) * ((double)pos / len);
}

static int clamp_excerpt(int e) { return e < 0 ? 0 : (e >= EQ_LINE_EXCERPTS ? EQ_LINE_EXCERPTS - 1 : e); }

/// Не число — 0, иначе — в ±EQ_LINE_LIMIT_DB.
static float sane_db(float db) {
    return isfinite(db) ? fminf(fmaxf(db, -(float)EQ_LINE_LIMIT_DB), (float)EQ_LINE_LIMIT_DB) : 0;
}

/// Писатель цели (один поток): seq нечётный, пока пишет. reset — цель от jump: аудиопоток держит прежнюю до дна провала.
/// Признак скачка лежит в той же записи, что и усиления: целая копия либо вся до jump, либо вся после — без окна, где
/// новая цель уже видна, а скачок ещё нет.
static void write_target(eq_line_state *s, const float *gains_db, const float *comp_db, bool reset) {
    uint32_t seq = atomic_load_explicit(&s->target_seq, memory_order_relaxed);
    atomic_store_explicit(&s->target_seq, seq + 1, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    s->target.version++;
    if (reset) s->target.reset++;
    for (int a = 0; a < EQ_LINE_AXES; a++) s->target.gains[a] = sane_db(gains_db[a]);
    for (int e = 0; e < EQ_LINE_EXCERPTS; e++) s->target.comp[e] = sane_db(comp_db[e]);
    atomic_store_explicit(&s->target_seq, seq + 2, memory_order_release);
}

/// Целая копия цели или false: рваная копия в out не попадает (как eq_read_block).
static bool read_target(eq_line_state *s, eq_line_target *out) {
    for (int attempt = 0; attempt < 3; attempt++) {
        uint32_t s1 = atomic_load_explicit(&s->target_seq, memory_order_acquire);
        if (s1 & 1u) continue;
        eq_line_target tmp;
        memcpy(&tmp, &s->target, sizeof tmp);
        atomic_thread_fence(memory_order_acquire);
        uint32_t s2 = atomic_load_explicit(&s->target_seq, memory_order_relaxed);
        if (s1 == s2) {
            *out = tmp;
            return true;
        }
    }
    return false;
}

void eq_line_set(eq_line_state *s, const float *gains_db, const float *comp_db) {
    write_target(s, gains_db, comp_db, false);
}

void eq_line_jump(eq_line_state *s, const float *gains_db, const float *comp_db, int excerpt) {
    atomic_store_explicit(&s->excerpt_req, clamp_excerpt(excerpt), memory_order_relaxed);
    write_target(s, gains_db, comp_db, true);
    atomic_fetch_add_explicit(&s->dip_req, 1, memory_order_release);
}

void eq_line_select(eq_line_state *s, int excerpt) {
    atomic_store_explicit(&s->excerpt_req, clamp_excerpt(excerpt), memory_order_relaxed);
    atomic_fetch_add_explicit(&s->dip_req, 1, memory_order_release);
}

int64_t eq_line_position(eq_line_state *s) { return atomic_load_explicit(&s->position, memory_order_relaxed); }

int eq_line_excerpt(eq_line_state *s) { return atomic_load_explicit(&s->excerpt_now, memory_order_relaxed); }

uint64_t eq_line_limiter_hits(eq_line_state *s) { return atomic_load_explicit(&s->limiter_hits, memory_order_relaxed); }

/// Начало блока 32 кадров: запрос провала; новая цель — рампа от текущих значений, а цель от jump ждёт дна (провал
/// прячет скачок: старый звук гаснет без изменений); коэффициенты по середине блока.
static void begin_block(eq_line_state *s) {
    uint32_t dip = atomic_load_explicit(&s->dip_req, memory_order_acquire);
    if (dip != s->seen_dip) {
        s->seen_dip = dip;
        s->dip_phase = EQ_LINE_DOWN;
    }
    eq_line_target t;
    if (read_target(s, &t)) {             // писатель внутри — цель в следующем блоке
        if (t.reset != s->seen_reset) {
            // Скачок ждёт дна: рампы нет. Провал уже идёт или начнётся по dip_req; если запрос провала съело прежнее
            // дно (там цель не прочиталась), провал начинается здесь — иначе цель ждала бы следующего jump.
            s->dip_phase = EQ_LINE_DOWN;
        } else if (t.version != s->seen_version) {
            s->seen_version = t.version;
            for (int a = 0; a < EQ_LINE_AXES; a++) {
                s->g_from[a] = ramp_value(s->g_from[a], s->g_to[a], s->ramp_pos, s->ramp_len);
                s->g_to[a] = t.gains[a];
            }
            for (int e = 0; e < EQ_LINE_EXCERPTS; e++) {
                s->c_from[e] = ramp_value(s->c_from[e], s->c_to[e], s->ramp_pos, s->ramp_len);
                s->c_to[e] = t.comp[e];
            }
            s->ramp_pos = 0;
        }
    }
    int mid = s->ramp_pos + EQ_LINE_BLOCK / 2;
    for (int a = 0; a < EQ_LINE_AXES; a++) {
        float g = (float)ramp_value(s->g_from[a], s->g_to[a], mid, s->ramp_len);
        if (g != s->designed[a]) {
            eq_section_spec spec = s->axes[a];
            spec.gain_db = g;
            eq_design(spec, s->fs, s->co[a]);
            s->designed[a] = g;
        }
    }
    s->block_left = EQ_LINE_BLOCK;
}

/// Дно провала: jump — последняя цель сразу и фильтры в ноль; jump и select — отрывок с начала.
static void at_bottom(eq_line_state *s) {
    s->seen_dip = atomic_load_explicit(&s->dip_req, memory_order_acquire);
    eq_line_target t;
    if (read_target(s, &t) && t.reset != s->seen_reset) {
        s->seen_reset = t.reset;
        s->seen_version = t.version;
        for (int a = 0; a < EQ_LINE_AXES; a++) s->g_to[a] = t.gains[a];
        for (int e = 0; e < EQ_LINE_EXCERPTS; e++) s->c_to[e] = t.comp[e];
        for (int a = 0; a < EQ_LINE_AXES; a++) s->g_from[a] = s->g_to[a];
        for (int e = 0; e < EQ_LINE_EXCERPTS; e++) s->c_from[e] = s->c_to[e];
        s->ramp_pos = s->ramp_len;
        memset(s->z, 0, sizeof s->z);
        s->block_left = 0;                // коэффициенты под новые цели — со следующего кадра
    }
    s->excerpt = atomic_load_explicit(&s->excerpt_req, memory_order_relaxed);
    s->pos = 0;
}

void eq_line_render(eq_line_state *s, float *const *out, int channels, int frames) {
    if (channels > EQ_MAX_CHANNELS) channels = EQ_MAX_CHANNELS;
    const double dip_step = 1.0 / s->dip_len, ln10_20 = 0.11512925464970229;   // ln 10 / 20
    const int64_t tail = s->frames - s->seam;
    for (int i = 0; i < frames; i++) {
        if (s->block_left == 0) begin_block(s);
        s->block_left--;
        float *const *buf = &s->buf[s->excerpt * EQ_MAX_CHANNELS];
        int64_t p = s->pos;
        double comp = ramp_value(s->c_from[s->excerpt], s->c_to[s->excerpt], s->ramp_pos, s->ramp_len);
        double g = exp(comp * ln10_20) * s->level;
        for (int c = 0; c < channels; c++) {
            double x = buf[c][p];
            if (p >= tail) {
                // Шов петли: конец гаснет, начало входит (равная мощность).
                int j = (int)(p - tail);
                x = x * s->seam_ramp[s->seam - 1 - j] + buf[c][j] * s->seam_ramp[j];
            }
            for (int a = 0; a < EQ_LINE_AXES; a++) {
                const double *co = s->co[a];
                double *z = s->z[c][a];
                double y = co[0] * x + z[0];
                z[0] = co[1] * x - co[3] * y + z[1];
                z[1] = co[2] * x - co[4] * y;
                x = y;
            }
            out[c][i] = (float)(x * g);
        }
        p++;
        s->pos = p >= s->frames ? s->seam : p;
        if (s->ramp_pos < s->ramp_len) s->ramp_pos++;
        if (s->dip_phase == EQ_LINE_DOWN) {
            s->level -= dip_step;
            if (s->level <= 0) {
                s->level = 0;
                s->dip_phase = EQ_LINE_UP;
                at_bottom(s);
            }
        } else if (s->dip_phase == EQ_LINE_UP) {
            s->level += dip_step;
            if (s->level >= 1) {
                s->level = 1;
                s->dip_phase = EQ_LINE_STEADY;
            }
        }
    }
    uint64_t hits = 0, hard = 0;
    eq_lim_process(&s->lim, out, channels, frames, &hits, &hard);
    if (hits) atomic_fetch_add_explicit(&s->limiter_hits, hits, memory_order_relaxed);
    atomic_store_explicit(&s->position, s->pos, memory_order_relaxed);
    atomic_store_explicit(&s->excerpt_now, s->excerpt, memory_order_relaxed);
}

void eq_line_render_abl(eq_line_state *s, AudioBufferList *abl, int frames) {
    float *out[EQ_MAX_CHANNELS] = {NULL, NULL};
    int channels = (int)abl->mNumberBuffers;
    if (channels > EQ_MAX_CHANNELS) channels = EQ_MAX_CHANNELS;
    for (int c = 0; c < channels; c++) out[c] = abl->mBuffers[c].mData;
    eq_line_render(s, out, channels, frames);
}
