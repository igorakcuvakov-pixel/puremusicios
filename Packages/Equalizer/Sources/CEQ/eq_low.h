#pragma once
// Огибающая баса (бочка и бас, ≈ 30–150 Гц) для «живой обложки» и карточки «Моя волна»: на моно-сумме — HP2 30 Гц
// и LP4 150 Гц (Баттерворт: две секции, Q 0,5412 и 1,3066), дальше пиковый детектор |x| — атака 3 мс, спад 160 мс.
// Атака сигнала с полосой (60 Гц, бочка) — 8–15 мс до 63 %: полосе нужен полупериод, чтобы «узнать» волну.
// 3 кГц той же громкости проходит на −100 dB и ниже: голос, тарелки и хэты баса не двигают.
// Только рендер: static inline внутри RT-единицы — ни аллокаций, ни блокировок, ни рантайма. Копия — CPlayer/pl_low.h.
#include <math.h>
#include <string.h>

#define EQ_LOW_HP_HZ 30.0
#define EQ_LOW_LP_HZ 150.0
#define EQ_LOW_ATTACK_S 0.003
#define EQ_LOW_RELEASE_S 0.16

typedef struct {
    double co[3][5];             // HP2 30 Гц, LP 150 Гц (Q 0,5412), LP 150 Гц (Q 1,3066): b0 b1 b2 a1 a2
    double z[3][2];
    double attack, release;      // коэффициенты одного полюса на сэмпл
    double env;                  // огибающая, линейная амплитуда
    double peak;                 // максимум огибающей с начала кадра
} eq_low;

/// RBJ LPF/HPF 2-го порядка с добротностью q.
static inline void eq_low_section(double fs, double f, double q, int high, double co[5]) {
    double w = 2 * 3.14159265358979323846 * f / fs, cw = cos(w), alpha = sin(w) / (2 * q);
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

/// С нуля на частоте fs: фильтры, огибающая и пик кадра — тишина.
static inline void eq_low_reset(eq_low *b, double fs) {
    memset(b, 0, sizeof *b);
    eq_low_section(fs, EQ_LOW_HP_HZ, 0.70710678118654752, 1, b->co[0]);
    eq_low_section(fs, EQ_LOW_LP_HZ, 0.54119610014619698, 0, b->co[1]);
    eq_low_section(fs, EQ_LOW_LP_HZ, 1.30656296487637652, 0, b->co[2]);
    b->attack = exp(-1 / (EQ_LOW_ATTACK_S * fs));
    b->release = exp(-1 / (EQ_LOW_RELEASE_S * fs));
}

/// Один сэмпл моно-суммы.
static inline void eq_low_feed(eq_low *b, double x) {
    for (int k = 0; k < 3; k++) {
        double *c = b->co[k], *z = b->z[k];
        double y = c[0] * x + z[0];
        z[0] = c[1] * x - c[3] * y + z[1];
        z[1] = c[2] * x - c[4] * y;
        x = y;
    }
    double a = fabs(x);
    double env = a > b->env ? a + b->attack * (b->env - a) : a + b->release * (b->env - a);
    if (env < 1e-12) env = 0;                        // −240 dB: без денормалов в долгой тишине
    b->env = env;
    if (env > b->peak) b->peak = env;
}

/// Пик огибающей кадра, dBFS (тишина ≈ −200); следующий кадр начинается с текущей огибающей.
static inline float eq_low_take(eq_low *b) {
    float db = (float)(20 * log10(b->peak + 1e-10));
    b->peak = b->env;
    return db;
}
