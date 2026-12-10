// RT-часть измерителя (план 11): накопление и запись кадра. Здесь нет malloc, free, мьютексов, dispatch и
// Objective-C — это проверяет Tools/check-rt-symbols.sh. Жизнь измерителя — pl_meter_life.c.
#include "pl_internal.h"
#include <math.h>
#include <string.h>

/// RBJ LPF/HPF 2-го порядка, Q = 1/√2 (Баттерворт) — те же, что у ленты эквалайзера (eq_meter.c).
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

static void restart(pl_meter *m, double fs) {
    m->fs = fs;
    butterworth(fs, 250, false, m->co[0]);
    butterworth(fs, 250, true, m->co[1]);
    butterworth(fs, 4000, false, m->co[2]);
    butterworth(fs, 4000, true, m->co[3]);
    memset(m->z, 0, sizeof m->z);
    pl_low_reset(&m->low, fs);
    m->sum = 0;
    m->band[0] = m->band[1] = m->band[2] = 0;
    m->peak = 0;
    m->count = 0;
}

static double biquad(pl_meter *m, int k, double x) {
    double *c = m->co[k], *z = m->z[k];
    double y = c[0] * x + z[0];
    z[0] = c[1] * x - c[3] * y + z[1];
    z[1] = c[2] * x - c[4] * y;
    return y;
}

static float power_db(double mean_square) { return (float)(10 * log10(mean_square + 1e-20)); }

static void emit(pl_meter *m, uint64_t host_time, float host_offset_s) {
    const double n = PL_METER_FRAME_SAMPLES;
    uint64_t index = atomic_load_explicit(&m->written, memory_order_relaxed);
    pl_meter_frame frame;
    frame.index = index;
    frame.rms_db = power_db(m->sum / n);
    frame.peak_db = (float)(20 * log10((double)m->peak + 1e-10));
    for (int b = 0; b < 3; b++) frame.band_db[b] = power_db(m->band[b] / n);
    frame.low_db = pl_low_take(&m->low);
    frame.host_time = host_time;
    frame.host_offset_s = host_time ? host_offset_s : 0;
    pl_meter_slot *slot = &m->slots[index % PL_METER_RING];
    uint32_t seq = atomic_load_explicit(&slot->seq, memory_order_relaxed);
    atomic_store_explicit(&slot->seq, seq + 1, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    slot->index = index;
    slot->frame = frame;
    atomic_store_explicit(&slot->seq, seq + 2, memory_order_release);
    atomic_store_explicit(&m->written, index + 1, memory_order_release);
    m->sum = 0;
    m->band[0] = m->band[1] = m->band[2] = 0;
    m->peak = 0;
    m->count = 0;
}

void pl_meter_feed(pl_meter *m, float *const *ch, int channels, int frames, double fs, uint64_t host_time) {
    if (!atomic_load_explicit(&m->on, memory_order_relaxed)) {
        m->idle = 1;
        return;
    }
    if (frames <= 0 || channels < 1 || !ch || !ch[0] || !(fs > 0)) return;
    if (m->idle || m->fs != fs) {
        restart(m, fs);
        m->idle = 0;
    }
    bool stereo = channels > 1 && ch[1];
    for (int i = 0; i < frames; i++) {
        double x = stereo ? 0.5 * ((double)ch[0][i] + ch[1][i]) : ch[0][i];
        m->sum += x * x;
        float ax = (float)fabs(x);
        if (ax > m->peak) m->peak = ax;
        double bass = biquad(m, 0, x);
        double mid = biquad(m, 2, biquad(m, 1, x));
        double treble = biquad(m, 3, x);
        m->band[0] += bass * bass;
        m->band[1] += mid * mid;
        m->band[2] += treble * treble;
        pl_low_feed(&m->low, x);
        if (++m->count == PL_METER_FRAME_SAMPLES) emit(m, host_time, (float)((i + 1) / fs));
    }
}

void pl_meter_enable(pl_meter *m, bool on) { atomic_store(&m->on, on ? 1 : 0); }

void pl_meter_acquire(pl_meter *m) { atomic_fetch_add(&m->on, 1); }

void pl_meter_release(pl_meter *m) {
    int owners = atomic_load(&m->on);
    while (owners > 0 && !atomic_compare_exchange_weak(&m->on, &owners, owners - 1)) {}
}

int pl_meter_owners(pl_meter *m) { return atomic_load(&m->on); }

bool pl_meter_enabled(pl_meter *m) { return atomic_load(&m->on) > 0; }

uint64_t pl_meter_count(pl_meter *m) { return atomic_load_explicit(&m->written, memory_order_acquire); }

bool pl_meter_read(pl_meter *m, uint64_t index, pl_meter_frame *out) {
    pl_meter_slot *slot = &m->slots[index % PL_METER_RING];
    uint32_t s1 = atomic_load_explicit(&slot->seq, memory_order_acquire);
    if (s1 == 0 || (s1 & 1u)) return false;
    uint64_t stored = slot->index;
    pl_meter_frame frame = slot->frame;
    atomic_thread_fence(memory_order_acquire);
    if (atomic_load_explicit(&slot->seq, memory_order_relaxed) != s1 || stored != index) return false;
    *out = frame;
    return true;
}
