// Динамика после каскада (план 25): «Громче» (трёхполосный максимайзер) и лимитер истинного пика с упреждением.
// eq_lim_prepare и eq_max_prepare — не RT (зовутся из eq_filter_new), остальное — RT: без malloc, free, мьютексов,
// dispatch и Objective-C (Tools/check-rt-symbols.sh).
#include "eq_internal.h"
#include <math.h>
#include <string.h>

enum { TP_HALF = EQ_TP_TAPS / 2 };   // H: задержка детектора, кадры

/// Фильтр 4× передискретизации ITU-R BS.1770-4, приложение 2 (48 кГц), по фазам: y_p[n] = Σ_k h_p[k]·x[n − k].
/// Точки фаз 0…3 лежат в (n − 6, n − 5) на ⅛, ⅜, ⅝, ⅞ кадра (групповая задержка 23,5 / 4 кадра).
static const float bs1770[EQ_TP_OVERSAMPLE][EQ_TP_TAPS] = {
    {0.0017089843750f, 0.0109863281250f, -0.0196533203125f, 0.0332031250000f, -0.0594482421875f, 0.1373291015625f,
     0.9721679687500f, -0.1022949218750f, 0.0476074218750f, -0.0266113281250f, 0.0148925781250f, -0.0083007812500f},
    {-0.0291748046875f, 0.0292968750000f, -0.0517578125000f, 0.0891113281250f, -0.1665039062500f, 0.4650878906250f,
     0.7797851562500f, -0.2003173828125f, 0.1015625000000f, -0.0582275390625f, 0.0330810546875f, -0.0189208984375f},
    {-0.0189208984375f, 0.0330810546875f, -0.0582275390625f, 0.1015625000000f, -0.2003173828125f, 0.7797851562500f,
     0.4650878906250f, -0.1665039062500f, 0.0891113281250f, -0.0517578125000f, 0.0292968750000f, -0.0291748046875f},
    {-0.0083007812500f, 0.0148925781250f, -0.0266113281250f, 0.0476074218750f, -0.1022949218750f, 0.9721679687500f,
     0.1373291015625f, -0.0594482421875f, 0.0332031250000f, -0.0196533203125f, 0.0109863281250f, 0.0017089843750f},
};

/// B: упреждение 3 мс в кадрах, не больше, чем помещается в окно.
static int look_frames(double fs) {
    long look = fs > 0 ? lround(EQ_LIM_LOOKAHEAD_MS * 0.001 * fs) : 1;
    if (look < 1) look = 1;
    if (look > EQ_LIM_MAX_WINDOW - 2 * TP_HALF) look = EQ_LIM_MAX_WINDOW - 2 * TP_HALF;
    return (int)look;
}

int eq_limiter_latency_frames(double fs) {
    return fs > 0 ? look_frames(fs) + 2 * TP_HALF - 1 : 0;
}

void eq_lim_prepare(eq_lim *l, double fs) {
    memset(l, 0, sizeof *l);
    l->look = look_frames(fs);
    l->window = l->look + 2 * TP_HALF;
    l->delay = l->window - 1;
    l->release = fs > 0 ? 1 - exp(-1 / (0.100 * fs)) : 1;
    l->knee_lin = (float)pow(10, (-2 - EQ_LIM_TP_MARGIN_DB) / 20);
}

void eq_lim_reset(eq_lim *l) {
    memset(l->hist, 0, sizeof l->hist);
    memset(l->line, 0, sizeof l->line);
    memset(l->box, 0, sizeof l->box);
    l->hist_pos = l->line_pos = l->box_pos = 0;
    l->dq_head = l->dq_len = 0;
    l->t = 0;
    l->box_sum = 0;
    l->env_db = l->gr_db = 0;
}

/// Пик интервала кадра n − H по окну w (12 последних сэмплов, старые первыми: w[k] = x[n − 11 + k]):
/// четыре точки BS.1770 и сам сэмпл x[n − H] — читает не меньше, чем метр стандарта.
static inline float interval_peak(const float *w) {
    float p = fabsf(w[EQ_TP_TAPS - 1 - TP_HALF]);
    for (int ph = 0; ph < EQ_TP_OVERSAMPLE; ph++) {
        const float *h = bs1770[ph];
        float s0 = 0, s1 = 0, s2 = 0, s3 = 0;
        for (int k = 0; k < EQ_TP_TAPS; k += 4) {
            s0 += h[k] * w[EQ_TP_TAPS - 1 - k];
            s1 += h[k + 1] * w[EQ_TP_TAPS - 2 - k];
            s2 += h[k + 2] * w[EQ_TP_TAPS - 3 - k];
            s3 += h[k + 3] * w[EQ_TP_TAPS - 4 - k];
        }
        p = fmaxf(p, fabsf((s0 + s1) + (s2 + s3)));
    }
    return p;
}

static inline double db_to_lin_fast(double db) { return exp(db * (M_LN10 / 20.0)); }

static void delay_swap(float *line, int delay, int *pos_io, float *buf, int frames) {
    int pos = *pos_io;
    if (frames < delay) {
        float tmp[EQ_LIM_MAX_WINDOW];
        int first = delay - pos;
        if (first >= frames) {
            memcpy(tmp, line + pos, sizeof(float) * (size_t)frames);
            memcpy(line + pos, buf, sizeof(float) * (size_t)frames);
            pos += frames;
            if (pos == delay) pos = 0;
        } else {
            int second = frames - first;
            memcpy(tmp, line + pos, sizeof(float) * (size_t)first);
            memcpy(tmp + first, line, sizeof(float) * (size_t)second);
            memcpy(line + pos, buf, sizeof(float) * (size_t)first);
            memcpy(line, buf + first, sizeof(float) * (size_t)second);
            pos = second;
        }
        memcpy(buf, tmp, sizeof(float) * (size_t)frames);
        *pos_io = pos;
        return;
    }
    float tmp[EQ_LIM_MAX_WINDOW];
    int tail = delay - pos;
    memcpy(tmp, line + pos, sizeof(float) * (size_t)tail);
    if (pos > 0) memcpy(tmp + tail, line, sizeof(float) * (size_t)pos);
    memcpy(line, buf + (frames - delay), sizeof(float) * (size_t)delay);
    if (frames > delay) memmove(buf + delay, buf, sizeof(float) * (size_t)(frames - delay));
    memcpy(buf, tmp, sizeof(float) * (size_t)delay);
    *pos_io = 0;
}

void eq_lim_process(eq_lim *l, float *const *ch, int channels, int frames, uint64_t *hits, uint64_t *hard) {
    eq_lim_process_ceiling(l, ch, channels, frames, 0.0f, hits, hard);
}

void eq_lim_process_ceiling(eq_lim *l, float *const *ch, int channels, int frames, float ceiling_boost_db,
                            uint64_t *hits, uint64_t *hard) {
    if (channels > EQ_MAX_CHANNELS) channels = EQ_MAX_CHANNELS;
    if (frames <= 0) return;
    const float knee_lin = ceiling_boost_db > 0.0f
        ? (float)(l->knee_lin * db_to_lin_fast((double)ceiling_boost_db))
        : l->knee_lin;
    const float safe_peak = knee_lin * 0.493f;
    float max_pk = 0.0f;
    for (int c = 0; c < channels; c++) {
        float bm = 0.0f, hm = 0.0f;
        vDSP_maxmgv(ch[c], 1, &bm, (vDSP_Length)frames);
        vDSP_maxmgv(l->hist[c], 1, &hm, EQ_TP_TAPS);
        if (bm > max_pk) max_pk = bm;
        if (hm > max_pk) max_pk = hm;
    }
    bool below_knee = max_pk <= safe_peak;
    if (below_knee && l->env_db == 0 && l->box_sum == 0 && (l->dq_len == 0 || l->dq_val[l->dq_head] == 0)) {
        int start = frames > EQ_TP_TAPS ? frames - EQ_TP_TAPS : 0;
        int hp = l->hist_pos;
        for (int i = start; i < frames; i++) {
            for (int c = 0; c < channels; c++) l->hist[c][hp] = l->hist[c][hp + EQ_TP_TAPS] = ch[c][i];
            hp = hp + 1 == EQ_TP_TAPS ? 0 : hp + 1;
        }
        l->hist_pos = hp;
        l->t += frames;
        l->dq_head = 0;
        l->dq_len = 1;
        l->dq_val[0] = 0;
        l->dq_t[0] = l->t - 1;
        l->box_pos = (l->box_pos + frames) % l->look;
        int lp = l->line_pos;
        for (int c = 0; c < channels; c++) {
            int p = lp;
            delay_swap(l->line[c], l->delay, &p, ch[c], frames);
            if (c == channels - 1) lp = p;
        }
        l->line_pos = lp;
        l->gr_db = 0;
        return;
    }
    const int cap = EQ_LIM_MAX_WINDOW;
    const double inv_look = 1.0 / l->look;
    uint64_t h = 0, hh = 0;
    for (int i = 0; i < frames; i++) {
        int hp = l->hist_pos;
        for (int c = 0; c < channels; c++) l->hist[c][hp] = l->hist[c][hp + EQ_TP_TAPS] = ch[c][i];
        hp = hp + 1 == EQ_TP_TAPS ? 0 : hp + 1;
        l->hist_pos = hp;
        float gr = 0;
        if (!below_knee) {
            float pk = 0;
            for (int c = 0; c < channels; c++) pk = fmaxf(pk, interval_peak(l->hist[c] + hp));
            if (pk > knee_lin) {
                gr = (float)eq_limiter_static_gr_db(20 * log10((double)pk) - (double)ceiling_boost_db + EQ_LIM_TP_MARGIN_DB);
            }
        }
        while (l->dq_len > 0) {
            int back = l->dq_head + l->dq_len - 1;
            if (back >= cap) back -= cap;
            if (l->dq_val[back] < gr) break;
            l->dq_len--;
        }
        int at = l->dq_head + l->dq_len;
        if (at >= cap) at -= cap;
        l->dq_val[at] = gr;
        l->dq_t[at] = l->t;
        l->dq_len++;
        if (l->dq_t[l->dq_head] <= l->t - l->window) {
            l->dq_head = l->dq_head + 1 == cap ? 0 : l->dq_head + 1;
            l->dq_len--;
        }
        double m = l->dq_val[l->dq_head], env = l->env_db;
        env = m < env ? m : env + (m - env) * l->release;
        if (env > -1e-9) env = 0;
        l->env_db = env;
        float e = (float)env;
        l->box_sum += (double)e - l->box[l->box_pos];
        l->box[l->box_pos] = e;
        if (++l->box_pos == l->look) {
            double sum = 0;
            for (int k = 0; k < l->look; k++) sum += l->box[k];
            l->box_sum = sum;
            l->box_pos = 0;
        }
        double s = l->box_sum * inv_look;
        if (s > -1e-9) s = 0;
        float g = s < 0 ? (float)db_to_lin_fast(s) : 1.0f;
        int lp = l->line_pos;
        for (int c = 0; c < channels; c++) {
            float y = l->line[c][lp];
            l->line[c][lp] = ch[c][i];
            ch[c][i] = y * g;
        }
        l->line_pos = lp + 1 == l->delay ? 0 : lp + 1;
        if (s < -0.1) h++;
        if (s < -EQ_LIM_HARD_DB) hh++;
        l->gr_db = s;
        l->t++;
    }
    *hits += h;
    *hard += hh;
}

double eq_true_peak_dbtp(const float *const *ch, int channels, int frames) {
    float peak = 0;
    for (int c = 0; c < channels; c++) {
        float hist[2 * EQ_TP_TAPS] = {0};
        int hp = 0;
        for (int i = 0; i < frames + EQ_TP_TAPS; i++) {     // хвост нулями: последние интервалы тоже прочитаны
            float x = i < frames ? ch[c][i] : 0;
            hist[hp] = hist[hp + EQ_TP_TAPS] = x;
            hp = hp + 1 == EQ_TP_TAPS ? 0 : hp + 1;
            peak = fmaxf(peak, interval_peak(hist + hp));
        }
    }
    return 20 * log10((double)peak + 1e-30);
}

// MARK: - «Громче»

/// Компрессор полосы (низ, середина, верх): порог по RMS «как если бы уже поднять на цель», dBFS; отношение; τ RMS.
/// Замер (лаборатория 2026-12-06, синтетический поп-микс после мастеринга, нормализованный к −14 LUFS; бочка + тон
/// 1 кГц): без упреждения сжатие + добавка поднимают атаки ударов и только гонят лимитер; с упреждением 5 мс, атакой
/// 5 мс и этими порогами «качание» тона под бочкой при +8 дБ — 4,8 дБ против 6,7 у голого подъёма в лимитер.
static const double mx_threshold[EQ_LOUDER_BANDS] = {-12, -12, -16};
static const double mx_ratio[EQ_LOUDER_BANDS] = {3, 2, 2};
static const double mx_rms_tau[EQ_LOUDER_BANDS] = {0.005, 0.005, 0.002};
static const double mx_knee_db = 8;
/// Ниже этой цели сжатие гаснет линейно к нулю: выключение (цель рампой к 0) снимает сжатие плавно.
static const double mx_fade_db = 1;
static const double mx_target_db_per_s = 16;
static const double mx_mix_s = 0.020;
static const double mx_extra_leak_s = 3;
static const double mx_extra_tau_s = 1;
static const double mx_gate = 1e-7;                 // средний квадрат полосы −70 dBFS: тишина добавку не трогает
/// Хвост кроссоверов (групповая задержка низа ~6 мс): после спада провала полоса 150 Гц ещё звучит.
static const double mx_tail_ms = 20;
static const double mx_k_gate = 1.1724653045822964e-07;     // 10^((−70 + 0,691)/10): блок тише −70 LUFS не в счёт

static int look_of(double fs) {
    long look = fs > 0 ? lround(EQ_LOUDER_LOOKAHEAD_MS * 0.001 * fs) : 0;
    return (int)(look < 1 ? 1 : (look > EQ_LOUDER_MAX_LOOK ? EQ_LOUDER_MAX_LOOK : look));
}

int eq_louder_latency_frames(double fs) { return fs > 0 ? look_of(fs) : 0; }

int eq_processing_latency_frames(double fs) { return eq_louder_latency_frames(fs) + eq_limiter_latency_frames(fs); }

double eq_louder_static_gr_db(int band, double level_db) {
    if (band < 0 || band >= EQ_LOUDER_BANDS || !(level_db > -400)) return 0;
    double over = level_db - mx_threshold[band], slope = 1 / mx_ratio[band] - 1;
    if (2 * over <= -mx_knee_db) return 0;
    if (2 * over >= mx_knee_db) return slope * over;
    double t = over + mx_knee_db / 2;
    return slope * t * t / (2 * mx_knee_db);
}

/// Биквад RBJ (Q = 1/√2): 0 — ФНЧ, 1 — ФВЧ, 2 — всепропускающий. Пары ФНЧ² + ФВЧ² — Линквиц — Райли 4-го порядка;
/// их сумма — всепропускающий 2-го порядка с тем же f0 (билинейное преобразование сохраняет тождество).
static eq_bq mx_design(int kind, double f0, double fs) {
    double w = 2 * M_PI * f0 / fs, cw = cos(w), alpha = sin(w) / (2 * M_SQRT1_2);
    double b0, b1, b2, a0 = 1 + alpha, a1 = -2 * cw, a2 = 1 - alpha;
    if (kind == 0) {
        b0 = b2 = (1 - cw) / 2;
        b1 = 1 - cw;
    } else if (kind == 1) {
        b0 = b2 = (1 + cw) / 2;
        b1 = -(1 + cw);
    } else {
        b0 = 1 - alpha;
        b1 = -2 * cw;
        b2 = 1 + alpha;
    }
    return (eq_bq){b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0};
}

void eq_max_prepare(eq_max *m, double fs) {
    memset(m, 0, sizeof *m);
    if (!(fs > 0)) fs = 48000;
    double lo = EQ_XO_LOW_HZ, hi = fmin(EQ_XO_HIGH_HZ, 0.45 * fs);
    m->lp_low = mx_design(0, lo, fs);
    m->hp_low = mx_design(1, lo, fs);
    m->ap_high = mx_design(2, hi, fs);
    m->lp_high = mx_design(0, hi, fs);
    m->hp_high = mx_design(1, hi, fs);
    m->look = look_of(fs);
    for (int b = 0; b < EQ_LOUDER_BANDS; b++) {
        m->rms_rate[b] = 1 - exp(-1 / (mx_rms_tau[b] * fs));
        m->rms_rate8[b] = 1 - exp(-8 / (mx_rms_tau[b] * fs));
    }
    m->att = 1 - exp(-1 / (EQ_LOUDER_ATTACK_MS * 0.001 * fs));
    m->att8 = 1 - exp(-8 / (EQ_LOUDER_ATTACK_MS * 0.001 * fs));
    m->rel = 1 - exp(-1 / (EQ_LOUDER_RELEASE_MS * 0.001 * fs));
    m->rel8 = 1 - exp(-8 / (EQ_LOUDER_RELEASE_MS * 0.001 * fs));
    m->blk_len = (int)lround(0.1 * fs);
    if (m->blk_len < 1) m->blk_len = 1;
    m->leak = exp(-0.1 / mx_extra_leak_s);
    m->extra_rate = 1 - exp(-1 / (mx_extra_tau_s * fs));
    m->extra_rate8 = 1 - exp(-8 / (mx_extra_tau_s * fs));
    m->target_step = mx_target_db_per_s / fs;
    m->mix_step = 1 / (mx_mix_s * fs);
    m->makeup_lin = 1;
    m->tail = (int)lround(mx_tail_ms * 0.001 * fs);
    eq_k_design(fs, m->kco);
}

/// Чистые полосы: фильтры, огибающие, линии полос, текущий блок замера. Сухая линия и цель — как были.
static void clear_bands(eq_max *m) {
    memset(m->z, 0, sizeof m->z);
    for (int c = 0; c < EQ_MAX_CHANNELS; c++)
        for (int b = 0; b < EQ_LOUDER_BANDS; b++) memset(m->line[c][b], 0, sizeof m->line[c][b]);
    for (int b = 0; b < EQ_LOUDER_BANDS; b++) m->ms[b] = m->gr[b] = m->blk_in[b] = m->blk_out[b] = 0;
    m->blk_fill = 0;
    m->warm = m->look;
}

void eq_max_reset(eq_max *m, eq_mx_reset level) {
    clear_bands(m);
    for (int c = 0; c < EQ_MAX_CHANNELS; c++) memset(m->line[c][EQ_LOUDER_BANDS], 0, sizeof m->line[c][EQ_LOUDER_BANDS]);
    m->pos = 0;
    memset(m->kz, 0, sizeof m->kz);
    m->k_blk = 0;
    m->k_fill = 0;
    if (level == EQ_MX_SEEK) return;
    m->k_est = 0;
    m->k_blocks = 0;
    if (level == EQ_MX_NEW) return;
    for (int b = 0; b < EQ_LOUDER_BANDS; b++) m->sum_in[b] = m->sum_out[b] = m->extra[b] = m->extra_target[b] = 0;
    m->target = 0;
    m->mix = 0;
    m->makeup_lin = 1;
}

static inline double bq_run(const eq_bq *q, double *z, double x) {
    double y = q->b0 * x + z[0];
    z[0] = q->b1 * x - q->a1 * y + z[1];
    z[1] = q->b2 * x - q->a2 * y;
    return y;
}

/// Закрыть 100-мс блок: мощность полосы до и после компрессора (до подъёма) в суммы с утечкой τ 3 с; тишина память не
/// стирает. Добавка полосы C = её долгая потеря в компрессоре, 0…EQ_LOUDER_MAX_EXTRA_DB: тембр не наклоняется, а пики,
/// которые компрессор снял, назад не возвращаются.
static void close_block(eq_max *m) {
    for (int b = 0; b < EQ_LOUDER_BANDS; b++) {
        if (m->blk_in[b] > mx_gate * m->blk_fill) {
            m->sum_in[b] = m->sum_in[b] * m->leak + m->blk_in[b];
            m->sum_out[b] = m->sum_out[b] * m->leak + m->blk_out[b];
            double c = m->sum_out[b] > 0 ? 10 * log10(m->sum_in[b] / m->sum_out[b]) : 0;
            m->extra_target[b] = c > 0 ? (c < EQ_LOUDER_MAX_EXTRA_DB ? c : EQ_LOUDER_MAX_EXTRA_DB) : 0;
        }
        m->blk_in[b] = m->blk_out[b] = 0;
    }
    m->blk_fill = 0;
}

/// Громкость входа стадии: K-взвешенные 100-мс блоки; в оценку — только громкие (выше −70 LUFS и не тише оценки на
/// 10 LU), с утечкой τ 3 с и быстрым стартом (первые 3 с — среднее). Её и потолок сравнивает `eq_max_goal`.
static void meter(eq_max *m, double k) {
    m->k_blk += k;
    if (++m->k_fill < m->blk_len) return;
    double ms = m->k_blk / m->k_fill;
    if (ms > mx_k_gate && (m->k_blocks == 0 || ms > 0.1 * m->k_est)) {
        m->k_blocks++;
        double w = 1.0 / m->k_blocks;
        if (w < 1 - m->leak) w = 1 - m->leak;
        m->k_est += (ms - m->k_est) * w;
    }
    m->k_blk = 0;
    m->k_fill = 0;
}

static inline double k_run(const double co[2][5], double z[2][2], double x) {
    for (int st = 0; st < 2; st++) {
        double y = co[st][0] * x + z[st][0];
        z[st][0] = co[st][1] * x - co[st][3] * y + z[st][1];
        z[st][1] = co[st][2] * x - co[st][4] * y;
        x = y;
    }
    return x;
}

double eq_max_goal(const eq_max *m, double goal_db) {
    if (!(goal_db > 0) || m->k_blocks == 0) return 0;
    double room = EQ_LOUDER_CEILING_LUFS - (-0.691 + 10 * log10(m->k_est));
    if (room < EQ_LOUDER_MIN_ROOM_DB) return 0;           // уже громкая запись: стадия не звучит вовсе
    return room < goal_db ? room : goal_db;
}

/// Только задержка на look кадров (стадия молчит): бит в бит, сдвинуто. Пока «Громче» включено, громкость входа
/// меряется и здесь — стадия вернётся, когда запись станет тише потолка.
static void delay_only(eq_max *m, float *const *ch, int channels, int frames, bool measure) {
    if (!measure) {
        int pos = m->pos;
        for (int c = 0; c < channels; c++) {
            int p = pos;
            delay_swap(m->line[c][EQ_LOUDER_BANDS], m->look, &p, ch[c], frames);
            if (c == channels - 1) pos = p;
        }
        m->pos = pos;
        return;
    }
    int pos = m->pos;
    for (int i = 0; i < frames; i++) {
        double k = 0;
        for (int c = 0; c < channels; c++) {
            float *dry = m->line[c][EQ_LOUDER_BANDS];
            float x = ch[c][i];
            double kx = k_run(m->kco, m->kz[c], x);
            k += kx * kx;
            ch[c][i] = dry[pos];
            dry[pos] = x;
        }
        meter(m, k);
        if (++pos == m->look) pos = 0;
    }
    m->pos = pos;
}

void eq_max_process(eq_max *m, float *const *ch, int channels, int frames, float goal_db) {
    if (channels > EQ_MAX_CHANNELS) channels = EQ_MAX_CHANNELS;
    double asked = goal_db > 0 ? (goal_db < EQ_LOUDER_MAX_DB ? goal_db : EQ_LOUDER_MAX_DB) : 0;
    double goal = eq_max_goal(m, asked);
    if (goal == 0 && m->mix == 0 && m->target == 0) {
        delay_only(m, ch, channels, frames, asked > 0);
        m->makeup_lin = 1;
        return;
    }
    if (m->mix == 0 && m->target == 0) clear_bands(m);  // включение с нуля — с чистого состояния
    const double inv_ch = 1.0 / channels;
    const eq_bq lp_low = m->lp_low, hp_low = m->hp_low, ap_high = m->ap_high;
    const eq_bq lp_high = m->lp_high, hp_high = m->hp_high;
    const double kb0 = m->kco[0][0], kb1 = m->kco[0][1], kb2 = m->kco[0][2], ka1 = m->kco[0][3], ka2 = m->kco[0][4];
    const double kb3 = m->kco[1][0], kb4 = m->kco[1][1], kb5 = m->kco[1][2], ka3 = m->kco[1][3], ka4 = m->kco[1][4];
    int pos = m->pos;
    enum { CTRL_STEP = 8 };
    int i = 0;
    while (i < frames) {
        int step = frames - i;
        if (step > CTRL_STEP) step = CTRL_STEP;
        int blk_left = m->blk_len - m->blk_fill;
        if (blk_left < step) step = blk_left;
        int k_left = m->blk_len - m->k_fill;
        if (k_left < step) step = k_left;
        if (m->warm > 0 && m->warm < step) step = m->warm;

        double band_buf[EQ_MAX_CHANNELS][EQ_LOUDER_BANDS][CTRL_STEP];
        double power[EQ_LOUDER_BANDS] = {0, 0, 0};
        double k_sum = 0;
        for (int c = 0; c < channels; c++) {
            const float *src = ch[c] + i;
            double kz00 = m->kz[c][0][0], kz01 = m->kz[c][0][1];
            double kz10 = m->kz[c][1][0], kz11 = m->kz[c][1][1];
            double (*z)[2] = m->z[c];
            double z00 = z[0][0], z01 = z[0][1], z10 = z[1][0], z11 = z[1][1], z20 = z[2][0], z21 = z[2][1];
            double z30 = z[3][0], z31 = z[3][1], z40 = z[4][0], z41 = z[4][1], z50 = z[5][0], z51 = z[5][1];
            double z60 = z[6][0], z61 = z[6][1], z70 = z[7][0], z71 = z[7][1], z80 = z[8][0], z81 = z[8][1];
            double p0 = 0, p1 = 0, p2 = 0;
            for (int j = 0; j < step; j++) {
                double x = src[j];
                double ky0 = kb0 * x + kz00;
                kz00 = kb1 * x - ka1 * ky0 + kz01;
                kz01 = kb2 * x - ka2 * ky0;
                double ky1 = kb3 * ky0 + kz10;
                kz10 = kb4 * ky0 - ka3 * ky1 + kz11;
                kz11 = kb5 * ky0 - ka4 * ky1;
                k_sum += ky1 * ky1;

                double lo = lp_low.b0 * x + z00;
                z00 = lp_low.b1 * x - lp_low.a1 * lo + z01;
                z01 = lp_low.b2 * x - lp_low.a2 * lo;
                double lo2 = lp_low.b0 * lo + z10;
                z10 = lp_low.b1 * lo - lp_low.a1 * lo2 + z11;
                z11 = lp_low.b2 * lo - lp_low.a2 * lo2;
                double lo3 = ap_high.b0 * lo2 + z20;
                z20 = ap_high.b1 * lo2 - ap_high.a1 * lo3 + z21;
                z21 = ap_high.b2 * lo2 - ap_high.a2 * lo3;

                double r1 = hp_low.b0 * x + z30;
                z30 = hp_low.b1 * x - hp_low.a1 * r1 + z31;
                z31 = hp_low.b2 * x - hp_low.a2 * r1;
                double rest = hp_low.b0 * r1 + z40;
                z40 = hp_low.b1 * r1 - hp_low.a1 * rest + z41;
                z41 = hp_low.b2 * r1 - hp_low.a2 * rest;

                double m1 = lp_high.b0 * rest + z50;
                z50 = lp_high.b1 * rest - lp_high.a1 * m1 + z51;
                z51 = lp_high.b2 * rest - lp_high.a2 * m1;
                double mid = lp_high.b0 * m1 + z60;
                z60 = lp_high.b1 * m1 - lp_high.a1 * mid + z61;
                z61 = lp_high.b2 * m1 - lp_high.a2 * mid;

                double h1 = hp_high.b0 * rest + z70;
                z70 = hp_high.b1 * rest - hp_high.a1 * h1 + z71;
                z71 = hp_high.b2 * rest - hp_high.a2 * h1;
                double high = hp_high.b0 * h1 + z80;
                z80 = hp_high.b1 * h1 - hp_high.a1 * high + z81;
                z81 = hp_high.b2 * h1 - hp_high.a2 * high;

                band_buf[c][0][j] = lo3;
                band_buf[c][1][j] = mid;
                band_buf[c][2][j] = high;
                p0 += lo3 * lo3;
                p1 += mid * mid;
                p2 += high * high;
            }
            m->kz[c][0][0] = kz00; m->kz[c][0][1] = kz01;
            m->kz[c][1][0] = kz10; m->kz[c][1][1] = kz11;
            z[0][0] = z00; z[0][1] = z01; z[1][0] = z10; z[1][1] = z11; z[2][0] = z20; z[2][1] = z21;
            z[3][0] = z30; z[3][1] = z31; z[4][0] = z40; z[4][1] = z41; z[5][0] = z50; z[5][1] = z51;
            z[6][0] = z60; z[6][1] = z61; z[7][0] = z70; z[7][1] = z71; z[8][0] = z80; z[8][1] = z81;
            power[0] += p0;
            power[1] += p1;
            power[2] += p2;
        }

        double d_target = m->target_step * step;
        if (m->target < goal) m->target = fmin(goal, m->target + d_target);
        else if (m->target > goal) m->target = fmax(goal, m->target - d_target);
        double mix_goal = goal > 0 || m->target > 0 ? 1 : 0;
        if (m->warm > 0) {
            m->warm -= step;
        } else if (m->mix < mix_goal) {
            m->mix = fmin(mix_goal, m->mix + m->mix_step * step);
        } else if (m->mix > mix_goal) {
            m->mix = fmax(mix_goal, m->mix - m->mix_step * step);
        }

        double fade = m->target < mx_fade_db ? m->target / mx_fade_db : 1;
        double inv_step_ch = inv_ch / step;
        double g[EQ_LOUDER_BANDS];
        for (int b = 0; b < EQ_LOUDER_BANDS; b++) {
            double p_avg = power[b] * inv_step_ch;
            double r_rms = step == CTRL_STEP ? m->rms_rate8[b] : 1 - pow(1 - m->rms_rate[b], step);
            m->ms[b] += (p_avg - m->ms[b]) * r_rms;
            double want = fade * eq_louder_static_gr_db(b, 10 * log10(m->ms[b] + 1e-30) + m->target);
            double r_env;
            if (want < m->gr[b]) r_env = step == CTRL_STEP ? m->att8 : 1 - pow(1 - m->att, step);
            else r_env = step == CTRL_STEP ? m->rel8 : 1 - pow(1 - m->rel, step);
            m->gr[b] += (want - m->gr[b]) * r_env;
            if (m->gr[b] > -1e-9) m->gr[b] = 0;
            double comp = m->gr[b] < 0 ? db_to_lin_fast(m->gr[b]) : 1;
            double p_tot = power[b] * inv_ch;
            m->blk_in[b] += p_tot;
            m->blk_out[b] += p_tot * comp * comp;
            double r_ext = step == CTRL_STEP ? m->extra_rate8 : 1 - pow(1 - m->extra_rate, step);
            m->extra[b] += (m->extra_target[b] - m->extra[b]) * r_ext;
            g[b] = comp * db_to_lin_fast(m->target + m->extra[b]);
        }

        double mix = m->mix;
        for (int j = 0; j < step; j++) {
            for (int c = 0; c < channels; c++) {
                float (*line)[EQ_LOUDER_MAX_LOOK] = m->line[c];
                double dry = line[EQ_LOUDER_BANDS][pos];
                line[EQ_LOUDER_BANDS][pos] = ch[c][i + j];
                double wet = line[0][pos] * g[0] + line[1][pos] * g[1] + line[2][pos] * g[2];
                line[0][pos] = (float)band_buf[c][0][j];
                line[1][pos] = (float)band_buf[c][1][j];
                line[2][pos] = (float)band_buf[c][2][j];
                ch[c][i + j] = (float)(dry + mix * (wet - dry));
            }
            if (++pos == m->look) pos = 0;
        }
        m->blk_fill += step;
        if (m->blk_fill >= m->blk_len) close_block(m);
        m->k_blk += k_sum;
        m->k_fill += step;
        if (m->k_fill >= m->blk_len) {
            double ms = m->k_blk / m->k_fill;
            if (ms > mx_k_gate && (m->k_blocks == 0 || ms > 0.1 * m->k_est)) {
                m->k_blocks++;
                double w = 1.0 / m->k_blocks;
                if (w < 1 - m->leak) w = 1 - m->leak;
                m->k_est += (ms - m->k_est) * w;
            }
            m->k_blk = 0;
            m->k_fill = 0;
        }
        i += step;
    }
    m->pos = pos;
    double extra = (m->extra[0] + m->extra[1] + m->extra[2]) / EQ_LOUDER_BANDS;
    m->makeup_lin = (float)(1 + m->mix * (db_to_lin_fast(m->target + extra) - 1));
}
