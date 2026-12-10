// Авто-громкость (баг «в машине тише», p10-fixes-report): эквалайзер меняет тембр, а не громкость.
// Цель — отношение K-энергий входа и выхода каскада с начала элемента (громкость как без эквалайзера),
// сверху — запас по пику элемента плюс бюджет лимитера. Всё, кроме eq_auto_prepare, — RT.
#include "eq_internal.h"
#include <math.h>
#include <string.h>

/// Оценка до замера весит как столько блоков по 100 мс.
static const double prior_blocks = 2;
/// Первые столько блоков замера усиление догоняет цель быстро (τ 0,1 с): оценка по розовому шуму у баса
/// ошибается на 3–6 дБ, и начало трека не должно звучать громче.
static const int fast_blocks = 20;

void eq_auto_bounds(float max_boost_db, float headroom_db, double *lo_db, double *hi_db) {
    double boost = isfinite(max_boost_db) && max_boost_db > 0 ? fmin(max_boost_db, 48) : 0;
    bool known = isfinite(headroom_db);
    double headroom = known && headroom_db > 0 ? fmin(headroom_db, 48) : 0;
    double clip = headroom + EQ_AUTO_LIMITER_BUDGET_DB - boost;
    double makeup = known ? fmin(headroom, EQ_AUTO_MAX_MAKEUP_DB) : 0;
    *lo_db = -boost - 0.5;
    *hi_db = fmin(clip, makeup);
}

/// K-фильтр BS.1770-4 под любую fs (те же формулы, что дают таблицу для 48 кГц). Его же меряет «Громче» (eq_dyn.c).
void eq_k_design(double fs, double co[2][5]) {
    double f0 = 1681.974450955533, g = 3.999843853973347, q = 0.7071752369554196;
    double k = tan(M_PI * f0 / fs), vh = pow(10, g / 20), vb = pow(vh, 0.4996667741545416);
    double a0 = 1 + k / q + k * k;
    co[0][0] = (vh + vb * k / q + k * k) / a0;
    co[0][1] = 2 * (k * k - vh) / a0;
    co[0][2] = (vh - vb * k / q + k * k) / a0;
    co[0][3] = 2 * (k * k - 1) / a0;
    co[0][4] = (1 - k / q + k * k) / a0;
    f0 = 38.13547087602444;
    q = 0.5003270373238773;
    k = tan(M_PI * f0 / fs);
    a0 = 1 + k / q + k * k;
    co[1][0] = 1;
    co[1][1] = -2;
    co[1][2] = 1;
    co[1][3] = 2 * (k * k - 1) / a0;
    co[1][4] = (1 - k / q + k * k) / a0;
}

void eq_auto_prepare(eq_auto *a, double fs, float headroom_db) {
    memset(a, 0, sizeof *a);
    if (fs > 0) eq_k_design(fs, a->co);
    a->blk_len = fs > 0 ? (int)lround(0.1 * fs) : 4800;
    if (a->blk_len < 1) a->blk_len = 1;
    a->gate = pow(10, (-70 + 0.691) / 10);
    a->headroom_db = headroom_db;
    a->rate_fast = fs > 0 ? 1 - exp(-1 / (0.1 * fs)) : 1;
    a->rate_slow = fs > 0 ? 1 - exp(-1 / (0.5 * fs)) : 1;
    a->rate = a->rate_fast;
    a->gain = a->target = 1;
}

void eq_auto_clear(eq_auto *a) {
    memset(a->zin, 0, sizeof a->zin);
    memset(a->zout, 0, sizeof a->zout);
    a->blk_in = a->blk_out = 0;
    a->blk_fill = 0;
}

/// Новая кривая. Замер элемента не выбрасывается: отличие цели от оценки до замера переносится на новую оценку,
/// иначе каждое движение ползунка возвращало бы громкость к оценке по розовому шуму.
void eq_auto_restart(eq_auto *a, uint32_t version, eq_auto_params p, bool snap) {
    double estimate = isfinite(p.prior_db) ? p.prior_db : 0;
    bool carry = a->started && a->on && p.on && a->informed;
    double prior = carry ? 20 * log10(a->target) + (estimate - a->static_prior_db) : estimate;
    a->started = true;
    a->version = version;
    a->on = p.on;
    a->informed = carry;
    a->static_prior_db = estimate;
    a->rate = carry ? a->rate_slow : a->rate_fast;
    a->sum_in = a->sum_out = 0;
    a->blocks = 0;
    a->blk_in = a->blk_out = 0;
    a->blk_fill = 0;
    eq_auto_bounds(p.max_boost_db, a->headroom_db, &a->lo_db, &a->hi_db);
    a->prior_db = isfinite(prior) ? fmin(fmax(prior, a->lo_db), a->hi_db) : fmin(fmax(0, a->lo_db), a->hi_db);
    a->target = a->on ? pow(10, a->prior_db / 20) : 1;
    if (snap) a->gain = a->target;
}

int eq_auto_span(const eq_auto *a, int frames) {
    if (!a->on) return frames;
    int left = a->blk_len - a->blk_fill;
    return frames < left ? frames : left;
}

static void close_block(eq_auto *a) {
    double in = a->blk_in, out = a->blk_out;
    a->blk_in = a->blk_out = 0;
    a->blk_fill = 0;
    if (!isfinite(in) || !isfinite(out)) {
        eq_auto_clear(a);
        return;
    }
    if (!(in / a->blk_len > a->gate) || !(out > 0)) return;     // тишина не двигает цель
    a->sum_in += in;
    a->sum_out += out;
    a->blocks++;
    a->informed = true;
    if (a->blocks >= fast_blocks) a->rate = a->rate_slow;
    double measured = 10 * log10(a->sum_in / a->sum_out);
    double db = (a->blocks * measured + prior_blocks * a->prior_db) / (a->blocks + prior_blocks);
    if (!isfinite(db)) return;
    db = fmin(fmax(db, a->lo_db), a->hi_db);
    a->target = pow(10, db / 20);
}

/// Вход (output = false) или выход каскада (true) одного отрезка внутри блока: K-энергия в блок.
void eq_auto_feed(eq_auto *a, double (*z)[2][2], const float *const *ch, int channels, int frames, bool output) {
    if (!a->on) return;
    if (channels > EQ_MAX_CHANNELS) channels = EQ_MAX_CHANNELS;
    const double b0 = a->co[0][0], b1 = a->co[0][1], b2 = a->co[0][2], a1 = a->co[0][3], a2 = a->co[0][4];
    const double c0 = a->co[1][0], c1 = a->co[1][1], c2 = a->co[1][2], d1 = a->co[1][3], d2 = a->co[1][4];
    double sum = 0;
    if (channels == 2) {
        const float *sL = ch[0], *sR = ch[1];
        double l00 = z[0][0][0], l01 = z[0][0][1], l10 = z[0][1][0], l11 = z[0][1][1];
        double r00 = z[1][0][0], r01 = z[1][0][1], r10 = z[1][1][0], r11 = z[1][1][1];
        double sumL = 0, sumR = 0;
        for (int i = 0; i < frames; i++) {
            double xL = sL[i], xR = sR[i];
            double y0L = b0 * xL + l00, y0R = b0 * xR + r00;
            l00 = b1 * xL - a1 * y0L + l01; r00 = b1 * xR - a1 * y0R + r01;
            l01 = b2 * xL - a2 * y0L;       r01 = b2 * xR - a2 * y0R;
            double y1L = c0 * y0L + l10, y1R = c0 * y0R + r10;
            l10 = c1 * y0L - d1 * y1L + l11; r10 = c1 * y0R - d1 * y1R + r11;
            l11 = c2 * y0L - d2 * y1L;       r11 = c2 * y0R - d2 * y1R;
            sumL += y1L * y1L;
            sumR += y1R * y1R;
        }
        z[0][0][0] = l00; z[0][0][1] = l01; z[0][1][0] = l10; z[0][1][1] = l11;
        z[1][0][0] = r00; z[1][0][1] = r01; z[1][1][0] = r10; z[1][1][1] = r11;
        sum = sumL + sumR;
    } else {
        for (int c = 0; c < channels; c++) {
            const float *src = ch[c];
            double z00 = z[c][0][0], z01 = z[c][0][1];
            double z10 = z[c][1][0], z11 = z[c][1][1];
            double ch_sum = 0;
            for (int i = 0; i < frames; i++) {
                double x = src[i];
                double y0 = b0 * x + z00;
                z00 = b1 * x - a1 * y0 + z01;
                z01 = b2 * x - a2 * y0;
                double y1 = c0 * y0 + z10;
                z10 = c1 * y0 - d1 * y1 + z11;
                z11 = c2 * y0 - d2 * y1;
                ch_sum += y1 * y1;
            }
            z[c][0][0] = z00;
            z[c][0][1] = z01;
            z[c][1][0] = z10;
            z[c][1][1] = z11;
            sum += ch_sum;
        }
    }
    if (!output) {
        a->blk_in += sum;
        return;
    }
    a->blk_out += sum;
    a->blk_fill += frames;
    if (a->blk_fill >= a->blk_len) close_block(a);
}
