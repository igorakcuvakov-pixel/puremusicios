#include "can.h"

#include <Accelerate/Accelerate.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

enum {
    ON_N = 2048,          // окно огибающей атак
    ON_LOG2 = 11,
    ON_HOP = 480,         // 10 мс при 48 кГц → огибающая 100 Гц
    ON_BINS = ON_N / 2,
    LOW_BINS = 6,         // до ≈ 150 Гц (23,4 Гц на бин)
    CH_N = 8192,          // окно хромы
    CH_LOG2 = 13,
    CH_HOP = 4800,        // 100 мс
    EN_HOP = 960,         // 20 мс → энергия 50 Гц
    RING = 8192,          // последние сэмплы моно (степень двойки, ≥ CH_N)
    METER = 4,
    BAR_BINS = 16,
    ACF_MAX = 330,        // лаги ACF, кадров: 2 × период 40 BPM с запасом
};

static const double MIN_BPM = 40, MAX_BPM = 220, PRIOR_BPM = 120, PRIOR_OCTAVES = 1;
static const double TIGHTNESS = 100;
/// Ниже этой нормированной ACF темп не найден: тишина, шум, свободный ритм — сетки нет (§2 «Не делать»).
static const double TEMPO_NONE_BELOW = 0.15;
/// Половинный период выбирается, если его ACF не слабее этой доли от найденного (клик-трек 174 против 87).
static const double HALF_PERIOD_RATIO = 0.9;
/// Сдвиг пика потока от конца окна, сэмплы: атака входит в окно Ханна с хвоста, лог-сжатие даёт пик рано.
/// Откалибровано клик-треком (тест «доли ложатся на клики»).
static const double ONSET_DELAY_SAMPLES = 616;

/// Профили Krumhansl–Kessler (1982), от тоники.
static const double KK_MAJOR[12] = {6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88};
static const double KK_MINOR[12] = {6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17};

typedef struct { float *d; int n, cap; } fvec;

static int fv_reserve(fvec *v, int need) {
    if (need <= v->cap) return 0;
    int cap = v->cap ? v->cap : 4096;
    while (cap < need) cap *= 2;
    float *d = realloc(v->d, (size_t)cap * sizeof(float));
    if (!d) return -1;
    v->d = d;
    v->cap = cap;
    return 0;
}

static int fv_push(fvec *v, float x) {
    if (fv_reserve(v, v->n + 1)) return -1;
    v->d[v->n++] = x;
    return 0;
}

static void fv_free(fvec *v) {
    free(v->d);
    v->d = NULL;
    v->n = v->cap = 0;
}

typedef struct { double b0, b1, b2, a1, a2, z1, z2; } biquad;

static inline double bq_run(biquad *f, double x) {
    double y = f->b0 * x + f->z1;
    f->z1 = f->b1 * x - f->a1 * y + f->z2;
    f->z2 = f->b2 * x - f->a2 * y;
    return y;
}

/// RBJ: ФНЧ (hp = 0) или ФВЧ (hp = 1) 2-го порядка.
static biquad bq_make(int hp, double fs, double f0, double q) {
    double w = 2 * M_PI * f0 / fs, c = cos(w), s = sin(w), alpha = s / (2 * q), a0 = 1 + alpha;
    biquad f;
    memset(&f, 0, sizeof f);
    if (hp) {
        f.b0 = (1 + c) / 2 / a0;
        f.b1 = -(1 + c) / a0;
        f.b2 = (1 + c) / 2 / a0;
    } else {
        f.b0 = (1 - c) / 2 / a0;
        f.b1 = (1 - c) / a0;
        f.b2 = (1 - c) / 2 / a0;
    }
    f.a1 = -2 * c / a0;
    f.a2 = (1 - alpha) / a0;
    return f;
}

struct can_state {
    double fs;
    FFTSetup fft;
    float ring[RING];
    long long total;
    float win_on[ON_N], win_ch[CH_N];
    float work[CH_N];
    float re[CH_N / 2], im[CH_N / 2];
    float prev_log[ON_BINS];
    signed char chroma_pc[CH_N / 2];
    float chroma_w[CH_N / 2];
    fvec flux, low_flux, chroma, energy;
    biquad lo, mid_hp, mid_lp, hi;
    double acc_all, acc_lo, acc_mid, acc_hi;
    int acc_n;
    int finished;
    double *beats;
    float *beat_strength, *beat_chroma, *bar_onsets;
    float mean_chroma[12];
    can_result res;
};

double can_onset_frame_time(int frame, double fs) {
    return ((double)(frame + 1) * ON_HOP - ONSET_DELAY_SAMPLES) / fs;
}

static double frame_time(double frame, double fs) {
    return ((frame + 1) * ON_HOP - ONSET_DELAY_SAMPLES) / fs;
}

static double time_frame(double t, double fs) {
    return (t * fs + ONSET_DELAY_SAMPLES) / ON_HOP - 1;
}

can_state *can_create(double fs) {
    if (fs <= 0) return NULL;
    can_state *s = calloc(1, sizeof *s);
    if (!s) return NULL;
    s->fs = fs;
    s->fft = vDSP_create_fftsetup(CH_LOG2, kFFTRadix2);
    if (!s->fft) {
        free(s);
        return NULL;
    }
    vDSP_hann_window(s->win_on, ON_N, vDSP_HANN_NORM);
    vDSP_hann_window(s->win_ch, CH_N, vDSP_HANN_NORM);
    for (int k = 0; k < CH_N / 2; k++) {
        double f = k * fs / CH_N;
        s->chroma_pc[k] = -1;
        if (k == 0 || f < 65 || f > 5000) continue;
        double midi = 69 + 12 * log2(f / 440);
        long n = lround(midi);
        double w = 1 - 2 * fabs(midi - (double)n);
        if (w <= 0) continue;
        s->chroma_pc[k] = (signed char)(((n % 12) + 12) % 12);
        s->chroma_w[k] = (float)w;
    }
    s->lo = bq_make(0, fs, 150, M_SQRT1_2);
    s->mid_hp = bq_make(1, fs, 150, M_SQRT1_2);
    s->mid_lp = bq_make(0, fs, 4000, M_SQRT1_2);
    s->hi = bq_make(1, fs, 4000, M_SQRT1_2);
    return s;
}

void can_destroy(can_state *s) {
    if (!s) return;
    vDSP_destroy_fftsetup(s->fft);
    fv_free(&s->flux);
    fv_free(&s->low_flux);
    fv_free(&s->chroma);
    fv_free(&s->energy);
    free(s->beats);
    free(s->beat_strength);
    free(s->beat_chroma);
    free(s->bar_onsets);
    free(s);
}

static void last_samples(const can_state *s, float *dst, int n) {
    long long start = s->total - n;
    for (int i = 0; i < n; i++) {
        long long k = start + i;
        dst[i] = k < 0 ? 0 : s->ring[k & (RING - 1)];
    }
}

static void spectrum(can_state *s, int n, int log2n, const float *win) {
    last_samples(s, s->work, n);
    vDSP_vmul(s->work, 1, win, 1, s->work, 1, (vDSP_Length)n);
    DSPSplitComplex sc = {s->re, s->im};
    vDSP_ctoz((const DSPComplex *)s->work, 2, &sc, 1, (vDSP_Length)(n / 2));
    vDSP_fft_zrip(s->fft, &sc, 1, (vDSP_Length)log2n, FFT_FORWARD);
}

static void onset_frame(can_state *s) {
    spectrum(s, ON_N, ON_LOG2, s->win_on);
    float flux = 0, low = 0;
    for (int k = 1; k < ON_BINS; k++) {
        float mag = sqrtf(s->re[k] * s->re[k] + s->im[k] * s->im[k]);
        float lg = log1pf(mag);
        float d = lg - s->prev_log[k];
        if (d > 0) {
            flux += d;
            if (k <= LOW_BINS) low += d;
        }
        s->prev_log[k] = lg;
    }
    fv_push(&s->flux, flux);
    fv_push(&s->low_flux, low);
}

static void chroma_frame(can_state *s) {
    spectrum(s, CH_N, CH_LOG2, s->win_ch);
    float c[12] = {0};
    for (int k = 1; k < CH_N / 2; k++) {
        int pc = s->chroma_pc[k];
        if (pc < 0) continue;
        c[pc] += s->chroma_w[k] * sqrtf(s->re[k] * s->re[k] + s->im[k] * s->im[k]);
    }
    if (fv_reserve(&s->chroma, s->chroma.n + 12)) return;
    memcpy(s->chroma.d + s->chroma.n, c, sizeof c);
    s->chroma.n += 12;
}

static float to_db(double ms) {
    double db = 10 * log10(ms + 1e-12);
    return (float)(db < -120 ? -120 : db);
}

static void energy_frame(can_state *s) {
    if (s->acc_n == 0) return;
    double n = s->acc_n;
    if (fv_reserve(&s->energy, s->energy.n + 4)) return;
    s->energy.d[s->energy.n++] = to_db(s->acc_all / n);
    s->energy.d[s->energy.n++] = to_db(s->acc_lo / n);
    s->energy.d[s->energy.n++] = to_db(s->acc_mid / n);
    s->energy.d[s->energy.n++] = to_db(s->acc_hi / n);
    s->acc_all = s->acc_lo = s->acc_mid = s->acc_hi = 0;
    s->acc_n = 0;
}

void can_feed(can_state *s, const float *const *ch, int channels, int frames) {
    if (!s || s->finished || !ch || channels < 1 || frames <= 0) return;
    for (int i = 0; i < frames; i++) {
        float x = ch[0][i];
        if (channels > 1) x = 0.5f * (x + ch[1][i]);
        s->ring[s->total & (RING - 1)] = x;
        s->total++;
        double l = bq_run(&s->lo, x);
        double m = bq_run(&s->mid_lp, bq_run(&s->mid_hp, x));
        double h = bq_run(&s->hi, x);
        s->acc_all += (double)x * x;
        s->acc_lo += l * l;
        s->acc_mid += m * m;
        s->acc_hi += h * h;
        if (++s->acc_n == EN_HOP) energy_frame(s);
        if (s->total % ON_HOP == 0) onset_frame(s);
        if (s->total % CH_HOP == 0) chroma_frame(s);
    }
}

// MARK: - Тональность

static double pearson(const double *a, const double *b, int n) {
    double ma = 0, mb = 0;
    for (int i = 0; i < n; i++) {
        ma += a[i];
        mb += b[i];
    }
    ma /= n;
    mb /= n;
    double num = 0, da = 0, db = 0;
    for (int i = 0; i < n; i++) {
        num += (a[i] - ma) * (b[i] - mb);
        da += (a[i] - ma) * (a[i] - ma);
        db += (b[i] - mb) * (b[i] - mb);
    }
    if (da <= 0 || db <= 0) return 0;
    return num / sqrt(da * db);
}

static void find_key(can_state *s) {
    int frames = s->chroma.n / 12;
    double sum[12] = {0}, total = 0;
    for (int j = 0; j < frames; j++) {
        for (int p = 0; p < 12; p++) sum[p] += s->chroma.d[12 * j + p];
    }
    for (int p = 0; p < 12; p++) total += sum[p];
    for (int p = 0; p < 12; p++) s->mean_chroma[p] = total > 0 ? (float)(sum[p] / total) : 0;
    s->res.mean_chroma = s->mean_chroma;
    s->res.key_pc = -1;
    // Тишина: хромы нет или трек тише −70 dBFS — тональности нет.
    float loudest = -120;
    for (int j = 0; j < s->energy.n / 4; j++) {
        if (s->energy.d[4 * j] > loudest) loudest = s->energy.d[4 * j];
    }
    if (total <= 0 || loudest < -70) return;
    double r[24];
    for (int mode = 0; mode < 2; mode++) {
        const double *prof = mode == 0 ? KK_MAJOR : KK_MINOR;
        for (int tonic = 0; tonic < 12; tonic++) {
            double rot[12];
            for (int p = 0; p < 12; p++) rot[p] = prof[(p - tonic + 12) % 12];
            r[12 * mode + tonic] = pearson(sum, rot, 12);
        }
    }
    int best = 0;
    for (int i = 1; i < 24; i++) {
        if (r[i] > r[best]) best = i;
    }
    double second = -2;
    for (int i = 0; i < 24; i++) {
        if (i != best && r[i] > second) second = r[i];
    }
    s->res.key_pc = best % 12;
    s->res.key_mode = best / 12;
    s->res.key_r1 = r[best];
    s->res.key_r2 = second;
    s->res.key_conf = r[best] - second;
}

// MARK: - Темп и доли

static double parabolic_peak(const double *y, int n, int i) {
    if (i <= 0 || i >= n - 1) return i;
    double a = y[i - 1], b = y[i], c = y[i + 1];
    double den = a - 2 * b + c;
    if (den >= 0) return i;
    double d = 0.5 * (a - c) / den;
    if (d > 0.5) d = 0.5;
    if (d < -0.5) d = -0.5;
    return i + d;
}

static double interp(const double *y, int n, double x) {
    int i = (int)floor(x);
    if (i < 0) return y[0];
    if (i >= n - 1) return y[n - 1];
    double f = x - i;
    return y[i] * (1 - f) + y[i + 1] * f;
}

/// Огибающая для темпа и долей: поток минус скользящее среднее (±0,5 с), только положительное, / σ.
static double *novelty(const fvec *flux) {
    int n = flux->n;
    double *o = malloc((size_t)n * sizeof(double));
    double *cs = malloc((size_t)(n + 1) * sizeof(double));
    if (!o || !cs) {
        free(o);
        free(cs);
        return NULL;
    }
    cs[0] = 0;
    for (int t = 0; t < n; t++) cs[t + 1] = cs[t] + flux->d[t];
    const int w = 50;
    double sq = 0;
    for (int t = 0; t < n; t++) {
        int lo = t - w < 0 ? 0 : t - w, hi = t + w >= n ? n - 1 : t + w;
        double mean = (cs[hi + 1] - cs[lo]) / (hi - lo + 1);
        double v = flux->d[t] - mean;
        o[t] = v > 0 ? v : 0;
        sq += o[t] * o[t];
    }
    free(cs);
    double sd = sqrt(sq / n);
    if (sd < 1e-9) {
        free(o);
        return NULL;
    }
    for (int t = 0; t < n; t++) o[t] /= sd;
    return o;
}

/// Период доли в кадрах огибающей и уверенность; 0 — не найден.
static double tempo_period(const double *o, int n, double *conf) {
    *conf = 0;
    int maxlag = ACF_MAX < n / 2 ? ACF_MAX : n / 2;
    // Сглаживание [1 4 6 4 1]/16: пики атак шире кадра, и дробный период (174 BPM = 34,48 кадра) не теряется
    // между целыми лагами.
    double *z = malloc((size_t)n * sizeof(double));
    if (!z) return 0;
    static const double kernel[5] = {1.0 / 16, 4.0 / 16, 6.0 / 16, 4.0 / 16, 1.0 / 16};
    double mean = 0;
    for (int t = 0; t < n; t++) {
        double v = 0;
        for (int k = -2; k <= 2; k++) {
            int i = t + k;
            if (i >= 0 && i < n) v += kernel[k + 2] * o[i];
        }
        z[t] = v;
        mean += v;
    }
    mean /= n;
    for (int t = 0; t < n; t++) z[t] -= mean;
    double acf[ACF_MAX + 1];
    for (int lag = 0; lag <= maxlag; lag++) {
        double sum = 0;
        vDSP_dotprD(z, 1, z + lag, 1, &sum, (vDSP_Length)(n - lag));
        acf[lag] = sum / (n - lag);
    }
    free(z);
    if (acf[0] <= 0) return 0;
    for (int lag = maxlag; lag >= 0; lag--) acf[lag] /= acf[0];
    double minlag = 6000.0 / MAX_BPM, maxlagbpm = 6000.0 / MIN_BPM, prior = 6000.0 / PRIOR_BPM;
    int best = -1;
    double best_score = 0;
    for (int lag = (int)ceil(minlag); lag <= (int)floor(maxlagbpm) && lag < maxlag; lag++) {
        if (!(acf[lag] > acf[lag - 1] && acf[lag] >= acf[lag + 1]) || acf[lag] <= 0) continue;
        double z = log2(lag / prior) / PRIOR_OCTAVES;
        double score = exp(-0.5 * z * z) * acf[lag];
        if (score > best_score) {
            best_score = score;
            best = lag;
        }
    }
    if (best < 0) return 0;
    double period = parabolic_peak(acf, maxlag + 1, best);
    double strength = interp(acf, maxlag + 1, period);
    double half = period / 2;
    if (half >= minlag - 0.5) {
        int c = (int)lround(half), hp = -1;
        for (int lag = c - 2; lag <= c + 2; lag++) {
            if (lag < 1 || lag >= maxlag) continue;
            if (hp < 0 || acf[lag] > acf[hp]) hp = lag;
        }
        if (hp > 0 && acf[hp] >= HALF_PERIOD_RATIO * strength) {
            period = parabolic_peak(acf, maxlag + 1, hp);
            strength = interp(acf, maxlag + 1, period);
        }
    }
    *conf = strength < 0 ? 0 : strength > 1 ? 1 : strength;
    return period;
}

/// DP Эллиса (2007): лучшая последовательность долей при периоде `period` кадров. Возвращает число долей.
static int track_beats(const double *o, int n, double period, int **out) {
    double *score = malloc((size_t)n * sizeof(double));
    int *back = malloc((size_t)n * sizeof(int));
    int *beats = NULL;
    if (!score || !back) goto fail;
    int lo = (int)lround(period / 2), hi = (int)lround(2 * period);
    if (lo < 1) lo = 1;
    for (int t = 0; t < n; t++) {
        double best = -1e300;
        int arg = -1;
        for (int prev = t - hi; prev <= t - lo; prev++) {
            if (prev < 0) continue;
            double d = log((t - prev) / period);
            double sc = score[prev] - TIGHTNESS * d * d;
            if (sc > best) {
                best = sc;
                arg = prev;
            }
        }
        // Цепочка может начаться где угодно: предшественник с отрицательным счётом не берётся (иначе первая
        // доля трека тянет за собой выдуманную долю в тишине перед ней).
        if (arg >= 0 && best > 0) {
            score[t] = o[t] + best;
            back[t] = arg;
        } else {
            score[t] = o[t];
            back[t] = -1;
        }
    }
    int end = n - 1;
    int from = n - (int)lround(period);
    if (from < 0) from = 0;
    for (int t = from; t < n; t++) {
        if (score[t] > score[end]) end = t;
    }
    int count = 0;
    for (int t = end; t >= 0; t = back[t]) count++;
    beats = malloc((size_t)(count > 0 ? count : 1) * sizeof(int));
    if (!beats) goto fail;
    int i = count;
    for (int t = end; t >= 0; t = back[t]) beats[--i] = t;
    free(score);
    free(back);
    *out = beats;
    return count;
fail:
    free(score);
    free(back);
    free(beats);
    *out = NULL;
    return -1;
}

static int cmp_double(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return x < y ? -1 : x > y;
}

/// Темп по долям: регрессия времени доли по её номеру (пропуски в паузах — по медианному интервалу).
static double regression_bpm(const double *t, int n) {
    if (n < 8) return 0;
    double *d = malloc((size_t)(n - 1) * sizeof(double));
    if (!d) return 0;
    for (int i = 1; i < n; i++) d[i - 1] = t[i] - t[i - 1];
    qsort(d, (size_t)(n - 1), sizeof(double), cmp_double);
    double med = d[(n - 1) / 2];
    free(d);
    if (med <= 0) return 0;
    double sx = 0, sy = 0, sxx = 0, sxy = 0, idx = 0;
    for (int i = 0; i < n; i++) {
        if (i > 0) {
            long step = lround((t[i] - t[i - 1]) / med);
            idx += step < 1 ? 1 : step;
        }
        sx += idx;
        sy += t[i];
        sxx += idx * idx;
        sxy += idx * t[i];
    }
    double den = n * sxx - sx * sx;
    if (den <= 0) return 0;
    double slope = (n * sxy - sx * sy) / den;
    return slope > 0 ? 60 / slope : 0;
}

static double local_max(const double *y, int n, int i) {
    double m = y[i];
    if (i > 0 && y[i - 1] > m) m = y[i - 1];
    if (i + 1 < n && y[i + 1] > m) m = y[i + 1];
    return m;
}

static double cosine(const float *a, const float *b) {
    double ab = 0, aa = 0, bb = 0;
    for (int p = 0; p < 12; p++) {
        ab += a[p] * b[p];
        aa += a[p] * a[p];
        bb += b[p] * b[p];
    }
    return aa > 0 && bb > 0 ? ab / sqrt(aa * bb) : 0;
}

/// Активная часть трека (громче −50 dBFS и не тише пика на 45 dB), с: доли вне неё — в тишине, их нет.
static void active_range(const can_state *s, double *from, double *to) {
    int frames = s->energy.n / 4;
    float peak = -120;
    for (int j = 0; j < frames; j++) {
        if (s->energy.d[4 * j] > peak) peak = s->energy.d[4 * j];
    }
    float floor_db = peak - 45 > -50 ? peak - 45 : -50;
    int first = -1, last = -1;
    for (int j = 0; j < frames; j++) {
        if (s->energy.d[4 * j] >= floor_db) {
            if (first < 0) first = j;
            last = j;
        }
    }
    double hop = (double)EN_HOP / s->fs;
    *from = first < 0 ? 0 : first * hop;
    *to = last < 0 ? 0 : (last + 1) * hop;
}

static int beats_and_bars(can_state *s) {
    int n = s->flux.n;
    if (n < 400) return 0;   // короче 4 с — сетки нет
    double *o = novelty(&s->flux);
    if (!o) return 0;
    double conf = 0;
    double period = tempo_period(o, n, &conf);
    s->res.tempo_conf = conf;
    if (period <= 0 || conf < TEMPO_NONE_BELOW) {
        free(o);
        return 0;
    }
    int *frames = NULL;
    int count = track_beats(o, n, period, &frames);
    if (count < 0) {
        free(o);
        return -1;
    }
    double from, to;
    active_range(s, &from, &to);
    double period_s = period * ON_HOP / s->fs;
    s->beats = malloc((size_t)(count > 0 ? count : 1) * sizeof(double));
    int *kept = malloc((size_t)(count > 0 ? count : 1) * sizeof(int));
    if (!s->beats || !kept) {
        free(o);
        free(frames);
        free(kept);
        return -1;
    }
    int nb = 0;
    for (int i = 0; i < count; i++) {
        int b = frames[i];
        double x = b;
        if (b > 0 && b < n - 1 && o[b] >= o[b - 1] && o[b] >= o[b + 1]) x = parabolic_peak(o, n, b);
        double t = frame_time(x, s->fs);
        if (t < from - period_s / 2 || t > to + period_s / 2 || t < 0) continue;
        s->beats[nb] = t;
        kept[nb] = b;
        nb++;
    }
    free(frames);
    if (nb < 8) {
        free(o);
        free(kept);
        s->res.tempo_conf = conf;
        return 0;
    }
    double bpm = 6000.0 / period;
    double reg = regression_bpm(s->beats, nb);
    if (reg > 0 && fabs(reg / bpm - 1) < 0.04) bpm = reg;
    period_s = 60 / bpm;

    // Сила доли и атаки низов.
    s->beat_strength = malloc((size_t)nb * sizeof(float));
    double *low = malloc((size_t)nb * sizeof(double));
    double *lowflux = malloc((size_t)n * sizeof(double));
    s->beat_chroma = calloc((size_t)nb * 12, sizeof(float));
    if (!s->beat_strength || !low || !lowflux || !s->beat_chroma) {
        free(o);
        free(kept);
        free(low);
        free(lowflux);
        return -1;
    }
    for (int t = 0; t < n; t++) lowflux[t] = s->low_flux.d[t];
    double smax = 0, lmax = 0;
    for (int i = 0; i < nb; i++) {
        double v = local_max(o, n, kept[i]);
        s->beat_strength[i] = (float)v;
        if (v > smax) smax = v;
        low[i] = local_max(lowflux, n, kept[i]);
        if (low[i] > lmax) lmax = low[i];
    }
    for (int i = 0; i < nb; i++) {
        s->beat_strength[i] = smax > 0 ? (float)(s->beat_strength[i] / smax) : 0;
        low[i] = lmax > 0 ? low[i] / lmax : 0;
    }
    free(lowflux);

    // Хрома по долям: среднее кадров хромы с центром внутри доли (нет такого — ближайший).
    int cframes = s->chroma.n / 12;
    for (int i = 0; i < nb && cframes > 0; i++) {
        double a = s->beats[i], b = i + 1 < nb ? s->beats[i + 1] : a + period_s;
        float *dst = s->beat_chroma + 12 * i;
        int used = 0;
        for (int j = 0; j < cframes; j++) {
            double center = ((double)(j + 1) * CH_HOP - CH_N / 2.0) / s->fs;
            if (center < a || center >= b) continue;
            for (int p = 0; p < 12; p++) dst[p] += s->chroma.d[12 * j + p];
            used++;
        }
        if (!used) {
            long j = lround(((a + b) / 2 * s->fs + CH_N / 2.0) / CH_HOP - 1);
            if (j < 0) j = 0;
            if (j >= cframes) j = cframes - 1;
            for (int p = 0; p < 12; p++) dst[p] = s->chroma.d[12 * j + p];
        }
        float m = 0;
        for (int p = 0; p < 12; p++) m = dst[p] > m ? dst[p] : m;
        for (int p = 0; p < 12; p++) dst[p] = m > 0 ? dst[p] / m : 0;
    }

    // Сильная доля: фаза с наибольшими атаками низов, силой доли и сменой гармонии.
    double score[METER] = {0};
    int cnt[METER] = {0};
    for (int i = 0; i < nb; i++) {
        double change = i > 0 ? 1 - cosine(s->beat_chroma + 12 * (i - 1), s->beat_chroma + 12 * i) : 0;
        score[i % METER] += low[i] + 0.5 * s->beat_strength[i] + change;
        cnt[i % METER]++;
    }
    free(low);
    int phase = 0;
    for (int p = 0; p < METER; p++) {
        score[p] = cnt[p] ? score[p] / cnt[p] : 0;
        if (score[p] > score[phase]) phase = p;
    }
    double second = 0;
    for (int p = 0; p < METER; p++) {
        if (p != phase && score[p] > second) second = score[p];
    }

    // Атаки на такт: 16 бинов, максимум огибающей в бине, к максимуму такта.
    int bars = 0;
    for (int b = phase; b < nb; b += METER) bars++;
    s->bar_onsets = calloc((size_t)(bars > 0 ? bars : 1) * BAR_BINS, sizeof(float));
    if (!s->bar_onsets) {
        free(o);
        free(kept);
        return -1;
    }
    for (int m = 0; m < bars; m++) {
        int bi = phase + METER * m;
        double start = s->beats[bi];
        double end = bi + METER < nb ? s->beats[bi + METER] : start + METER * period_s;
        float *dst = s->bar_onsets + BAR_BINS * m;
        float mx = 0;
        for (int k = 0; k < BAR_BINS; k++) {
            double a = start + (end - start) * k / BAR_BINS, b = start + (end - start) * (k + 1) / BAR_BINS;
            int fa = (int)floor(time_frame(a, s->fs)), fb = (int)ceil(time_frame(b, s->fs));
            double v = 0;
            for (int f = fa; f < fb; f++) {
                if (f >= 0 && f < n && o[f] > v) v = o[f];
            }
            dst[k] = (float)v;
            if (dst[k] > mx) mx = dst[k];
        }
        for (int k = 0; k < BAR_BINS; k++) dst[k] = mx > 0 ? dst[k] / mx : 0;
    }
    free(o);
    free(kept);

    s->res.tempo_bpm = bpm;
    s->res.tempo_conf = conf;
    s->res.n_beats = nb;
    s->res.beat_s = s->beats;
    s->res.beat_strength = s->beat_strength;
    s->res.beat_chroma = s->beat_chroma;
    s->res.downbeat_phase = phase;
    s->res.downbeat_conf = score[phase] > 0 ? (score[phase] - second) / score[phase] : 0;
    s->res.n_bars = bars;
    s->res.bar_onsets = s->bar_onsets;
    return 0;
}

int can_finish(can_state *s, can_result *out) {
    if (!s || !out) return -1;
    if (s->finished) {
        *out = s->res;
        return 0;
    }
    if (s->acc_n >= EN_HOP / 2) energy_frame(s);
    s->finished = 1;
    memset(&s->res, 0, sizeof s->res);
    s->res.duration_s = (double)s->total / s->fs;
    s->res.meter = METER;
    find_key(s);
    int rc = beats_and_bars(s);
    s->res.n_energy = s->energy.n / 4;
    s->res.energy_db = s->energy.d;
    *out = s->res;
    return rc;
}
