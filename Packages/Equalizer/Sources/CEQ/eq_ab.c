// Тест подбора: K-энергия блока (выбор окна отрывка) и стенд A/B (RT): петля с швом 50 мс, A↔B за 15 мс.
#include "eq_internal.h"
#include <string.h>

// K-фильтр BS.1770-4 для 48 кГц (как в Packer/Loudness.swift).
static const double k_co[2][5] = {
    {1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585},
    {1.0, -2.0, 1.0, -1.99004745483398, 0.99007225036621},
};

void eq_kstate_reset(eq_kstate *k) { memset(k, 0, sizeof *k); }

double eq_kweight_block(eq_kstate *k, const float *const *ch, int channels, int frames) {
    double sum = 0;
    if (channels > EQ_MAX_CHANNELS) channels = EQ_MAX_CHANNELS;
    for (int c = 0; c < channels; c++) {
        for (int i = 0; i < frames; i++) {
            double x = ch[c][i];
            for (int st = 0; st < 2; st++) {
                const double *co = k_co[st];
                double *z = k->z[c][st];
                double y = co[0] * x + z[0];
                z[0] = co[1] * x - co[3] * y + z[1];
                z[1] = co[2] * x - co[4] * y;
                x = y;
            }
            sum += x * x;
        }
    }
    return sum;
}

void eq_ab_select(eq_ab_state *ab, int which) { atomic_store(&ab->target, which ? 1 : 0); }

int64_t eq_ab_position(eq_ab_state *ab) { return atomic_load(&ab->position); }

float eq_ab_mix(eq_ab_state *ab) {
    uint32_t bits = atomic_load(&ab->mix_bits);
    float mix;
    memcpy(&mix, &bits, sizeof mix);
    return mix;
}

void eq_ab_render(eq_ab_state *ab, float *const *out, int channels, int frames) {
    double goal = atomic_load_explicit(&ab->target, memory_order_relaxed);
    int64_t tail = ab->frames - ab->seam;
    for (int i = 0; i < frames; i++) {
        if (ab->mix < goal) ab->mix = ab->mix + ab->step > goal ? goal : ab->mix + ab->step;
        else if (ab->mix > goal) ab->mix = ab->mix - ab->step < goal ? goal : ab->mix - ab->step;
        int64_t p = ab->pos;
        for (int c = 0; c < channels; c++) {
            int src = c < ab->channels ? c : ab->channels - 1;
            float a = ab->buf[0][src][p], b = ab->buf[1][src][p];
            if (p >= tail) {
                // Шов петли: конец гаснет, начало входит (равная мощность).
                int j = (int)(p - tail);
                float fade_in = ab->seam_ramp[j], fade_out = ab->seam_ramp[ab->seam - 1 - j];
                a = a * fade_out + ab->buf[0][src][j] * fade_in;
                b = b * fade_out + ab->buf[1][src][j] * fade_in;
            }
            out[c][i] = (float)((1 - ab->mix) * a + ab->mix * b);
        }
        p++;
        ab->pos = p >= ab->frames ? ab->seam : p;
    }
    float mix = (float)ab->mix;
    uint32_t bits;
    memcpy(&bits, &mix, sizeof bits);
    atomic_store_explicit(&ab->mix_bits, bits, memory_order_relaxed);
    atomic_store_explicit(&ab->position, ab->pos, memory_order_relaxed);
}

void eq_ab_render_abl(eq_ab_state *ab, AudioBufferList *abl, int frames) {
    float *out[EQ_MAX_CHANNELS] = {NULL, NULL};
    int channels = (int)abl->mNumberBuffers;
    if (channels > EQ_MAX_CHANNELS) channels = EQ_MAX_CHANNELS;
    for (int c = 0; c < channels; c++) out[c] = abl->mBuffers[c].mData;
    eq_ab_render(ab, out, channels, frames);
}
