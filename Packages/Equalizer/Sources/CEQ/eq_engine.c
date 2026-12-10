// Движок вне аудиопотока: создание, писатель кольца, таблица общих фильтров (P2), жизнь потока, стенд A/B.
// Здесь можно аллоцировать и брать мьютекс; в eq_rt.c — нельзя.
#include "eq_internal.h"
#include <mach/mach_time.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static void identity_specs(eq_section_spec *specs) {
    for (int i = 0; i < EQ_SPEC_COUNT; i++) specs[i] = (eq_section_spec){EQ_IDENTITY, 0, 0, 0};
}

eq_engine *eq_engine_create(void) {
    eq_engine *e = calloc(1, sizeof *e);
    if (!e) return NULL;
    pthread_mutex_init(&e->table_lock, NULL);
    atomic_store(&e->policy, EQ_STATE_PER_TAP);
    float unity = 1;
    uint32_t unity_bits;
    memcpy(&unity_bits, &unity, sizeof unity_bits);
    atomic_store(&e->louder_gain_bits, unity_bits);
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    e->join_ticks = (uint64_t)(0.25e9 * tb.denom / tb.numer);
    // Версия 0: тождественные секции, 0 dB, bypass — звук как без эквалайзера.
    e->ring[0].params.version = 0;
    e->ring[0].params.transition = EQ_DIP;
    e->ring[0].params.flags = EQ_PARAMS_BYPASS;
    identity_specs(e->ring[0].params.specs);
    atomic_store(&e->ring[0].seq, 2);
    atomic_store(&e->latest, 0);
    return e;
}

void eq_engine_set_state_policy(eq_engine *e, eq_state_policy policy) {
    atomic_store(&e->policy, (int)policy);
}

static uint32_t publish_block(eq_engine *e, const eq_section_spec *specs, float chain_gain_db, float max_boost_db,
                              float prior_db, eq_transition t, uint32_t flags) {
    uint32_t version = ++e->version;
    uint32_t idx = (atomic_load_explicit(&e->latest, memory_order_relaxed) + 1) % EQ_RING_SLOTS;
    eq_slot *slot = &e->ring[idx];
    uint32_t seq = atomic_load_explicit(&slot->seq, memory_order_relaxed);
    atomic_store_explicit(&slot->seq, seq + 1, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    slot->params.version = version;
    slot->params.transition = (uint32_t)t;
    slot->params.flags = flags;
    slot->params.chain_gain_db = chain_gain_db;
    slot->params.max_boost_db = max_boost_db;
    slot->params.prior_db = prior_db;
    memcpy(slot->params.specs, specs, sizeof slot->params.specs);
    atomic_store_explicit(&slot->seq, seq + 2, memory_order_release);
    atomic_store_explicit(&e->latest, idx, memory_order_release);
    atomic_store_explicit(&e->published, version, memory_order_relaxed);
    return version;
}

uint32_t eq_publish(eq_engine *e, const eq_section_spec *specs, float chain_gain_db, eq_transition t, uint32_t flags) {
    return publish_block(e, specs, chain_gain_db, 0, 0, t, flags & ~EQ_PARAMS_AUTO_GAIN);
}

uint32_t eq_publish_auto(eq_engine *e, const eq_section_spec *specs, float max_boost_db, float prior_db, eq_transition t) {
    return publish_block(e, specs, 0, max_boost_db, prior_db, t, EQ_PARAMS_AUTO_GAIN);
}

eq_status eq_engine_status(eq_engine *e) {
    eq_status s;
    s.published_version = atomic_load(&e->published);
    s.applied_version = atomic_load(&e->last_applied);
    s.last_serial = atomic_load(&e->last_serial);
    s.last_mode = atomic_load(&e->last_mode);
    uint64_t bits = atomic_load(&e->last_fs_bits);
    memcpy(&s.last_sample_rate, &bits, sizeof bits);
    s.live_taps = atomic_load(&e->live_taps);
    s.contention = atomic_load(&e->contention);
    s.limiter_hits = atomic_load(&e->limiter_hits);
    return s;
}

bool eq_debug_read_params(eq_engine *e, eq_params *out) { return eq_read_block(e, out); }

uint64_t eq_limiter_hits(eq_engine *e) { return atomic_load(&e->limiter_hits); }

uint64_t eq_limiter_hard_hits(eq_engine *e) { return atomic_load(&e->limiter_hard_hits); }

void eq_engine_set_join_window(eq_engine *e, double seconds) {
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    e->join_ticks = (uint64_t)(seconds * 1e9 * tb.denom / tb.numer);
}

eq_filter *eq_filter_new(double fs, int channels) {
    eq_filter *f = calloc(1, sizeof *f);
    if (!f) return NULL;
    double co[EQ_MAX_CHANNELS * 5] = {0};
    for (int c = 0; c < channels; c++) co[c * 5] = 1;
    for (int s = 0; s < EQ_MAX_SECTIONS; s++) {
        f->sec_setup[s] = vDSP_biquadm_CreateSetup(co, 1, (vDSP_Length)channels);
        if (!f->sec_setup[s]) {
            for (int k = 0; k < s; k++) vDSP_biquadm_DestroySetup(f->sec_setup[k]);
            free(f);
            return NULL;
        }
    }
    f->settle_len = (int)lround(0.05 * fs);
    if (f->settle_len < 1) f->settle_len = 1;
    f->fs = fs;
    f->channels = channels;
    f->fresh = true;
    f->gain = f->gain_target = 1;
    f->gain_rate = 1 - exp(-1 / (0.010 * fs));
    f->gain_rate_down = 1 - exp(-1 / (0.0003 * fs));
    // interp_rate vDSP — доля старого коэффициента за сэмпл: это значение (≈ 0,001) переключает коэффициенты
    // за ≈ 0,5 мс (замер 2026-12-06, см. p10-fixes-report). Поведение не меняем, под него подстроен спад усиления.
    f->coeff_rate = (float)(1 - exp(-1 / (0.020 * fs)));
    f->dip_len = (int)lround(0.015 * fs);
    f->expected = EQ_NO_TIME;
    f->xf_step = (float)(1 / (0.020 * fs));
    f->xf_a = (float)(1 - exp(-2 * M_PI * EQ_CROSSFEED_CUT_HZ / fs));
    double r = pow(10, -EQ_CROSSFEED_FEED_DB / 20);
    f->xf_g = (float)(r / (1 + r));
    long len = lround(EQ_CROSSFEED_DELAY_MS * 0.001 * fs);
    f->xf_len = len < 1 ? 1 : (len > EQ_XF_MAX_DELAY ? EQ_XF_MAX_DELAY : (int)len);
    eq_max_prepare(&f->mx, fs);
    eq_lim_prepare(&f->lim, fs);
    return f;
}

void eq_set_crossfeed(eq_engine *e, float amount) {
    float a = amount > 0 ? (amount < 1 ? amount : 1) : 0;
    uint32_t bits;
    memcpy(&bits, &a, sizeof bits);
    atomic_store_explicit(&e->crossfeed_bits, bits, memory_order_relaxed);
}

float eq_crossfeed(eq_engine *e) {
    uint32_t bits = atomic_load_explicit(&e->crossfeed_bits, memory_order_relaxed);
    float a;
    memcpy(&a, &bits, sizeof a);
    return a;
}

void eq_set_louder(eq_engine *e, float target_db) {
    float t = target_db > 0 ? (target_db < EQ_LOUDER_MAX_DB ? target_db : (float)EQ_LOUDER_MAX_DB) : 0;
    uint32_t bits;
    memcpy(&bits, &t, sizeof bits);
    atomic_store_explicit(&e->louder_bits, bits, memory_order_relaxed);
}

float eq_louder(eq_engine *e) {
    uint32_t bits = atomic_load_explicit(&e->louder_bits, memory_order_relaxed);
    float t;
    memcpy(&t, &bits, sizeof t);
    return t;
}

float eq_louder_makeup_db(eq_engine *e) {
    uint32_t bits = atomic_load_explicit(&e->louder_gain_bits, memory_order_relaxed);
    float g;
    memcpy(&g, &bits, sizeof g);
    return g > 0 ? (float)(20 * log10(g)) : 0;
}

void eq_filter_free(eq_filter *f) {
    if (!f) return;
    for (int s = 0; s < EQ_MAX_SECTIONS; s++) {
        if (f->sec_setup[s]) vDSP_biquadm_DestroySetup(f->sec_setup[s]);
    }
    free(f);
}

/// P2: общий фильтр для (fs, каналы); не больше EQ_MAX_SETUPS разных пар, девятая — NULL.
static eq_filter *shared_filter(eq_engine *e, double fs, int channels) {
    eq_filter *found = NULL;
    pthread_mutex_lock(&e->table_lock);
    for (int i = 0; i < e->table_count; i++)
        if (e->table[i]->fs == fs && e->table[i]->channels == channels) found = e->table[i];
    if (!found && e->table_count < EQ_MAX_SETUPS) {
        found = eq_filter_new(fs, channels);
        if (found) e->table[e->table_count++] = found;
    }
    pthread_mutex_unlock(&e->table_lock);
    return found;
}

eq_stream *eq_stream_create(eq_engine *e, float item_gain_db) {
    eq_stream *s = calloc(1, sizeof *s);
    if (!s) return NULL;
    s->engine = e;
    s->serial = atomic_fetch_add(&e->next_serial, 1) + 1;
    s->item_gain = powf(10.0f, fminf(0.0f, item_gain_db) / 20.0f);
    s->mode = EQ_MODE_OFF;
    s->headroom_db = NAN;
    return s;
}

void eq_stream_set_headroom(eq_stream *s, float headroom_db) { s->headroom_db = headroom_db; }

eq_mode eq_stream_prepare(eq_stream *s, double fs, int channels, bool float_noninterleaved) {
    eq_stream_unprepare(s);
    s->fs = fs;
    s->channels = channels;
    s->lim_env_db = 0;
    s->lim_release = fs > 0 ? 1 - exp(-1 / (0.100 * fs)) : 1;
    s->has_block = false;
    s->format_float32 = float_noninterleaved;
    eq_auto_prepare(&s->au, fs, s->headroom_db);
    if (!float_noninterleaved || channels < 1 || channels > EQ_MAX_CHANNELS || !(fs > 0)) {
        s->mode = EQ_MODE_PASSTHROUGH;
        return s->mode;
    }
    if (atomic_load(&s->engine->policy) == EQ_STATE_SHARED) {
        s->shared = shared_filter(s->engine, fs, channels);
    } else {
        s->own = eq_filter_new(fs, channels);
    }
    s->mode = (s->shared || s->own) ? EQ_MODE_FULL : EQ_MODE_GAIN_ONLY;
    return s->mode;
}

eq_mode eq_stream_prepare_format(eq_stream *s, const AudioStreamBasicDescription *f) {
    bool float32 = f->mFormatID == kAudioFormatLinearPCM && (f->mFormatFlags & kAudioFormatFlagIsFloat) &&
                   f->mBitsPerChannel == 32;
    bool fni = float32 && (f->mFormatFlags & kAudioFormatFlagIsNonInterleaved);
    eq_mode mode = eq_stream_prepare(s, f->mSampleRate, (int)f->mChannelsPerFrame, fni);
    s->format_float32 = float32;
    return mode;
}

void eq_stream_unprepare(eq_stream *s) {
    eq_filter_free(s->own);
    s->own = NULL;
    s->shared = NULL;
    s->mode = EQ_MODE_OFF;
}

void eq_stream_destroy(eq_stream *s) {
    if (!s) return;
    eq_stream_unprepare(s);
    free(s);
}

uint32_t eq_stream_applied_version(const eq_stream *s) { return s->applied_version; }
/// Фильтр потока в полном режиме (P1 — свой, P2 — общий); NULL — путь только громкости.
static const eq_filter *stream_filter(const eq_stream *s) {
    return s->mode == EQ_MODE_FULL ? (s->own ? s->own : s->shared) : NULL;
}

float eq_stream_limiter_gr_db(const eq_stream *s) {
    const eq_filter *f = stream_filter(s);
    return (float)(f ? f->lim.gr_db : s->lim_env_db);
}

float eq_stream_louder_gr_db(const eq_stream *s, int band) {
    const eq_filter *f = stream_filter(s);
    return f && band >= 0 && band < EQ_LOUDER_BANDS ? (float)f->mx.gr[band] : 0;
}

int eq_stream_latency_frames(const eq_stream *s) {
    const eq_filter *f = stream_filter(s);
    return f && !f->bypass ? f->mx.look + f->lim.delay : 0;
}
eq_mode eq_stream_mode(const eq_stream *s) { return s->mode; }
float eq_stream_auto_gain_db(const eq_stream *s) { return (float)(20 * log10(s->au.gain > 0 ? s->au.gain : 1e-12)); }
uint32_t eq_stream_serial(const eq_stream *s) { return s->serial; }

eq_ab_state *eq_ab_create(const float *const *a, const float *const *b, int channels, int frames, double fs) {
    int seam = (int)lround(0.050 * fs), fade = (int)lround(0.015 * fs);
    if (channels < 1 || channels > EQ_MAX_CHANNELS || frames <= 2 * seam || fade < 1) return NULL;
    eq_ab_state *ab = calloc(1, sizeof *ab);
    if (!ab) return NULL;
    ab->channels = channels;
    ab->frames = frames;
    ab->seam = seam;
    ab->step = 1.0 / fade;
    ab->seam_ramp = malloc(sizeof(float) * (size_t)seam);
    bool ok = ab->seam_ramp != NULL;
    for (int c = 0; c < channels && ok; c++) {
        ab->buf[0][c] = malloc(sizeof(float) * (size_t)frames);
        ab->buf[1][c] = malloc(sizeof(float) * (size_t)frames);
        ok = ab->buf[0][c] && ab->buf[1][c];
        if (ok) {
            memcpy(ab->buf[0][c], a[c], sizeof(float) * (size_t)frames);
            memcpy(ab->buf[1][c], b[c], sizeof(float) * (size_t)frames);
        }
    }
    if (!ok) {
        eq_ab_destroy(ab);
        return NULL;
    }
    for (int j = 0; j < seam; j++) ab->seam_ramp[j] = (float)sin(1.5707963267948966 * (j + 0.5) / seam);
    return ab;
}

void eq_ab_destroy(eq_ab_state *ab) {
    if (!ab) return;
    for (int c = 0; c < EQ_MAX_CHANNELS; c++) {
        free(ab->buf[0][c]);
        free(ab->buf[1][c]);
    }
    free(ab->seam_ramp);
    free(ab);
}

eq_line_state *eq_line_create(const float *const *ex, int frames, double fs, const eq_section_spec *axes) {
    int seam = fs > 0 ? (int)lround(0.050 * fs) : 0;
    if (!ex || !axes || seam < 1 || frames <= 2 * seam) return NULL;
    eq_line_state *s = calloc(1, sizeof *s);
    if (!s) return NULL;
    s->frames = frames;
    s->seam = seam;
    s->fs = fs;
    s->seam_ramp = malloc(sizeof(float) * (size_t)seam);
    bool ok = s->seam_ramp != NULL;
    for (int i = 0; i < EQ_LINE_EXCERPTS * EQ_MAX_CHANNELS && ok; i++) {
        ok = ex[i] != NULL && (s->buf[i] = malloc(sizeof(float) * (size_t)frames)) != NULL;
        if (ok) memcpy(s->buf[i], ex[i], sizeof(float) * (size_t)frames);
    }
    if (!ok) {
        eq_line_destroy(s);
        return NULL;
    }
    for (int j = 0; j < seam; j++) s->seam_ramp[j] = (float)sin(1.5707963267948966 * (j + 0.5) / seam);
    for (int a = 0; a < EQ_LINE_AXES; a++) {
        s->axes[a] = axes[a];
        s->axes[a].gain_db = 0;
        eq_design(s->axes[a], fs, s->co[a]);
    }
    s->ramp_len = (int)lround(EQ_LINE_RAMP_MS * 0.001 * fs);
    s->ramp_pos = s->ramp_len;
    s->dip_len = (int)lround(EQ_LINE_DIP_MS * 0.001 * fs);
    s->dip_phase = EQ_LINE_UP;        // старт из тишины: подъём 30 мс, без щелчка
    s->level = 0;
    eq_lim_prepare(&s->lim, fs);
    return s;
}

void eq_line_destroy(eq_line_state *s) {
    if (!s) return;
    for (int i = 0; i < EQ_LINE_EXCERPTS * EQ_MAX_CHANNELS; i++) free(s->buf[i]);
    free(s->seam_ramp);
    free(s);
}
