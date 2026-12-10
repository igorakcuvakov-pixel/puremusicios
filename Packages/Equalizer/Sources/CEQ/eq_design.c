// Дизайн фильтров: RBJ cookbook (PK, LSC, HSC с Q, как у Equalizer APO), полка 1-го порядка,
// АЧХ, K-взвешивание BS.1770, статика лимитера и офлайн-рендер. Без аллокаций: зовётся и из аудиопотока.
#include "ceq.h"
#include <math.h>

static const double eq_pi = 3.14159265358979323846;

static void identity(double c[5]) {
    c[0] = 1; c[1] = 0; c[2] = 0; c[3] = 0; c[4] = 0;
}

void eq_design(eq_section_spec s, double fs, double c[5]) {
    double f = s.freq_hz, g = s.gain_db, q = s.q;
    // Нечисловые параметры (NaN, бесконечность) — тождество, а не NaN-коэффициенты (M3).
    if (s.kind == EQ_IDENTITY || !(fs > 0) || !(f > 0) || f >= fs / 2 || !isfinite(g) || !isfinite(f)) {
        identity(c);
        return;
    }
    if (s.kind == EQ_LS1) {
        // Билинейное преобразование с предыскажением: DC = G, Найквист = 0 dB.
        double w = tan(eq_pi * f / fs), sg = pow(10.0, g / 40.0), a0 = 1 + w / sg;
        c[0] = (1 + w * sg) / a0;
        c[1] = (w * sg - 1) / a0;
        c[2] = 0;
        c[3] = (w / sg - 1) / a0;
        c[4] = 0;
        return;
    }
    if (!(q > 0) || !isfinite(q)) {
        identity(c);
        return;
    }
    double a = pow(10.0, g / 40.0), w0 = 2 * eq_pi * f / fs, cw = cos(w0), alpha = sin(w0) / (2 * q);
    double sa = sqrt(a), b0, b1, b2, a0, a1, a2;
    switch (s.kind) {
    case EQ_PK:
        b0 = 1 + alpha * a;
        b1 = -2 * cw;
        b2 = 1 - alpha * a;
        a0 = 1 + alpha / a;
        a1 = -2 * cw;
        a2 = 1 - alpha / a;
        break;
    case EQ_LSC:
        b0 = a * ((a + 1) - (a - 1) * cw + 2 * sa * alpha);
        b1 = 2 * a * ((a - 1) - (a + 1) * cw);
        b2 = a * ((a + 1) - (a - 1) * cw - 2 * sa * alpha);
        a0 = (a + 1) + (a - 1) * cw + 2 * sa * alpha;
        a1 = -2 * ((a - 1) + (a + 1) * cw);
        a2 = (a + 1) + (a - 1) * cw - 2 * sa * alpha;
        break;
    case EQ_HSC:
        b0 = a * ((a + 1) + (a - 1) * cw + 2 * sa * alpha);
        b1 = -2 * a * ((a - 1) + (a + 1) * cw);
        b2 = a * ((a + 1) + (a - 1) * cw - 2 * sa * alpha);
        a0 = (a + 1) - (a - 1) * cw + 2 * sa * alpha;
        a1 = 2 * ((a - 1) - (a + 1) * cw);
        a2 = (a + 1) - (a - 1) * cw - 2 * sa * alpha;
        break;
    default:
        identity(c);
        return;
    }
    c[0] = b0 / a0;
    c[1] = b1 / a0;
    c[2] = b2 / a0;
    c[3] = a1 / a0;
    c[4] = a2 / a0;
}

/// |H(e^jw)|² одной секции в дБ.
static double section_db(const double c[5], double w) {
    double c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w);
    double nr = c[0] + c[1] * c1 + c[2] * c2, ni = -(c[1] * s1 + c[2] * s2);
    double dr = 1 + c[3] * c1 + c[4] * c2, di = -(c[3] * s1 + c[4] * s2);
    return 10 * log10((nr * nr + ni * ni) / (dr * dr + di * di));
}

double eq_response_db(const eq_section_spec *s, int n, double fs, double freq_hz) {
    double w = 2 * eq_pi * freq_hz / fs, sum = 0, c[5];
    for (int i = 0; i < n; i++) {
        eq_design(s[i], fs, c);
        sum += section_db(c, w);
    }
    return sum;
}

// Коэффициенты K-фильтра BS.1770-4 для 48 кГц — те же, что в Packer/Loudness.swift.
static const double k_shelf[5] = {1.53512485958697, -2.69169618940638, 1.19839281085285,
                                  -1.69065929318241, 0.73248077421585};
static const double k_highpass[5] = {1.0, -2.0, 1.0, -1.99004745483398, 0.99007225036621};

double eq_kweight_db(double freq_hz) {
    double w = 2 * eq_pi * freq_hz / 48000.0;
    return section_db(k_shelf, w) + section_db(k_highpass, w);
}

double eq_limiter_static_gr_db(double x) {
    if (x < -2) return 0;
    if (x <= 0) return -(x + 2) * (x + 2) / 4;
    return -(x + 1);
}

void eq_render_offline(const eq_section_spec *specs, int n, double fs,
                       const float *const *in, float *const *out, int channels, int frames, float gain_db) {
    double co[EQ_MAX_SECTIONS][5];
    if (n > EQ_MAX_SECTIONS) n = EQ_MAX_SECTIONS;
    for (int s = 0; s < n; s++) eq_design(specs[s], fs, co[s]);
    double g = pow(10.0, gain_db / 20.0);
    for (int c = 0; c < channels; c++) {
        double z[EQ_MAX_SECTIONS][2] = {{0}};
        for (int i = 0; i < frames; i++) {
            double x = in[c][i];
            for (int s = 0; s < n; s++) {
                double y = co[s][0] * x + z[s][0];
                z[s][0] = co[s][1] * x - co[s][3] * y + z[s][1];
                z[s][1] = co[s][2] * x - co[s][4] * y;
                x = y;
            }
            out[c][i] = (float)(x * g);
        }
    }
}
