// Лента измерителей для плана 11 (§3.10): RMS, пик, 3 полосы и огибающая баса 30–150 Гц (eq_low.h) каждые 1024 кадра.
// Сигнал — после громкости трека, до эквалайзера, моно (L+R)/2. Кольцо 64 кадра, seqlock на кадре.
#include "eq_internal.h"
#include <math.h>
#include <string.h>

/// RBJ LPF/HPF 2-го порядка, Q = 1/√2 (Баттерворт).
static void butterworth(double fs, double f, bool high, double co[5]) {
    double w = 2 * 3.14159265358979323846 * f / fs, cw = cos(w), alpha = sin(w) * 0.70710678118654752;
    double a0 = 1 + alpha, b0, b1;
    if (high) {
        b0 = (1 + cw) / 2;
        b1 = -(1 + cw);
    } else {
        b0 = (1 - cw) / 2;
        b1 = 1 - cw;
    }
    co[0] = b0 / a0;
    co[1] = b1 / a0;
    co[2] = b0 / a0;
    co[3] = -2 * cw / a0;
    co[4] = (1 - alpha) / a0;
}

static void meter_reset(eq_meter_state *m, double fs) {
    memset(m, 0, sizeof *m);
    m->fs = fs;
    m->start = EQ_NO_TIME;
    butterworth(fs, 250, false, m->co[0]);
    butterworth(fs, 250, true, m->co[1]);
    butterworth(fs, 4000, false, m->co[2]);
    butterworth(fs, 4000, true, m->co[3]);
    eq_low_reset(&m->low, fs);
    m->next = EQ_NO_TIME;
}

static double biquad(eq_meter_state *m, int k, double x) {
    double *c = m->co[k], *z = m->z[k];
    double y = c[0] * x + z[0];
    z[0] = c[1] * x - c[3] * y + z[1];
    z[1] = c[2] * x - c[4] * y;
    return y;
}

static float power_db(double mean_square) { return (float)(10 * log10(mean_square + 1e-20)); }

static void emit(eq_engine *e, const eq_stream *s, eq_meter_state *m) {
    const double n = EQ_METER_FRAME_SAMPLES;
    eq_meter_frame frame;
    frame.item_time_s = m->start == EQ_NO_TIME ? -1.0 : (double)m->start / m->fs;
    frame.rms_db = power_db(m->sum / n);
    frame.peak_db = (float)(20 * log10((double)m->peak + 1e-10));
    for (int b = 0; b < 3; b++) frame.band_db[b] = power_db(m->band[b] / n);
    frame.item_serial = s->serial;
    frame.low_db = eq_low_take(&m->low);
    uint64_t index = atomic_fetch_add_explicit(&e->meter_count, 1, memory_order_relaxed);
    eq_meter_slot *slot = &e->meters[index % EQ_METER_RING];
    uint32_t seq = atomic_load_explicit(&slot->seq, memory_order_relaxed);
    atomic_store_explicit(&slot->seq, seq + 1, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    slot->index = index;
    slot->frame = frame;
    atomic_store_explicit(&slot->seq, seq + 2, memory_order_release);
    m->sum = 0;
    m->peak = 0;
    m->band[0] = m->band[1] = m->band[2] = 0;
    m->count = 0;
}

void eq_meter_feed(eq_engine *e, eq_stream *s, float *const *ch, int channels, int frames, int64_t start) {
    eq_meter_state *m = &s->meter;
    if (m->fs != s->fs) meter_reset(m, s->fs);
    // Лента была выключена или перемотали (разрыв больше 50 мс; округление времени tap — ±1 сэмпл): старый удар
    // не должен вспыхнуть в первом кадре — огибающая баса с нуля.
    if (start != EQ_NO_TIME) {
        int64_t far = (int64_t)(0.05 * m->fs);
        if (m->next == EQ_NO_TIME || start > m->next + far || start < m->next - far) eq_low_reset(&m->low, m->fs);
    }
    m->next = start == EQ_NO_TIME ? EQ_NO_TIME : start + frames;
    for (int i = 0; i < frames; i++) {
        double x = channels > 1 ? 0.5 * ((double)ch[0][i] + ch[1][i]) : ch[0][i];
        x *= s->item_gain;
        if (m->count == 0) m->start = start == EQ_NO_TIME ? EQ_NO_TIME : start + i;
        m->sum += x * x;
        float ax = (float)fabs(x);
        if (ax > m->peak) m->peak = ax;
        double bass = biquad(m, 0, x);
        double mid = biquad(m, 2, biquad(m, 1, x));
        double treble = biquad(m, 3, x);
        m->band[0] += bass * bass;
        m->band[1] += mid * mid;
        m->band[2] += treble * treble;
        eq_low_feed(&m->low, x);
        if (++m->count == EQ_METER_FRAME_SAMPLES) emit(e, s, m);
    }
}

void eq_meters_enable(eq_engine *e, bool on) { atomic_store(&e->meters_on, on); }

bool eq_meters_enabled(eq_engine *e) { return atomic_load(&e->meters_on); }

/// Кадр номер index, если он целиком в слоте. Счётчик растёт до записи: слот ещё может держать кадр прошлого
/// круга (index − 64) — его отличает номер внутри seqlock (M1).
static bool read_slot(eq_engine *e, uint64_t index, eq_meter_frame *out) {
    eq_meter_slot *slot = &e->meters[index % EQ_METER_RING];
    uint32_t s1 = atomic_load_explicit(&slot->seq, memory_order_acquire);
    if (s1 == 0 || (s1 & 1u)) return false;                     // ни разу не писан или писатель внутри
    uint64_t stored = slot->index;
    eq_meter_frame frame = slot->frame;
    atomic_thread_fence(memory_order_acquire);
    if (atomic_load_explicit(&slot->seq, memory_order_relaxed) != s1 || stored != index) return false;
    *out = frame;
    return true;
}

bool eq_meters_latest(eq_engine *e, eq_meter_frame *out) {
    uint64_t count = atomic_load_explicit(&e->meter_count, memory_order_acquire);
    for (uint64_t k = 1; k <= 3 && k <= count; k++)
        if (read_slot(e, count - k, out)) return true;
    return false;
}

int eq_meters_recent(eq_engine *e, eq_meter_frame *out, int max) {
    uint64_t count = atomic_load_explicit(&e->meter_count, memory_order_acquire);
    int n = 0;
    for (uint64_t k = 1; k <= count && k <= EQ_METER_RING && n < max; k++)
        if (read_slot(e, count - k, &out[n])) n++;
    return n;
}

void eq_debug_meter_reserve(eq_engine *e) { atomic_fetch_add(&e->meter_count, 1); }
