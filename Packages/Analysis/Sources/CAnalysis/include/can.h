#ifndef CAN_H
#define CAN_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Анализ трека своим DSP (спека миксапов §3.3, §4.5): потоковый ввод кусков PCM, итог в `can_finish`.
/// Не RT: работает в проходе упаковки и в фоновом догоне. Вход — 48 кГц float32, не перемежённый, 1–2 канала.
///
/// - огибающая атак: STFT 2048 / hop 480 (100 Гц), спектральный поток Σ max(0, Δ log(1 + |X|));
/// - темп: ACF огибающей, 40–220 BPM, лог-гаусс у 120 BPM (σ = 1 октава), проверка половинного периода;
/// - доли: DP Эллиса (tightness 100), уточнение по параболе, темп — регрессия по долям;
/// - сильная доля (4/4): фаза 0–3 по атакам низов, силе доли и смене хромы;
/// - хрома: FFT 8192 / hop 4800 (10 Гц), 65 Гц – 5 кГц → 12 классов; тональность — 24 профиля Krumhansl–Kessler;
/// - энергия: RMS каждые 20 мс — всего и 3 полосы (< 150, 150–4000, > 4000 Гц), dBFS.
typedef struct can_state can_state;

/// Итог. Указатели принадлежат состоянию и живут до `can_destroy`.
typedef struct {
    double duration_s;
    /// 0 — темп не найден (тишина, шум): сетки нет, n_beats = 0.
    double tempo_bpm;
    /// Нормированная ACF огибающей на периоде доли, 0…1.
    double tempo_conf;
    int n_beats;
    const double *beat_s;
    /// Сила атаки на доле, 0…1 (к самой сильной доле трека).
    const float *beat_strength;
    int meter;
    /// Индекс первой сильной доли в beat_s, 0…meter−1.
    int downbeat_phase;
    double downbeat_conf;
    /// 0 = C … 11 = B; −1 — тональность не найдена (тишина).
    int key_pc;
    /// 0 — мажор, 1 — минор.
    int key_mode;
    /// Корреляция лучшего профиля, второго (другой тональности), r1 − r2.
    double key_r1, key_r2, key_conf;
    /// Средняя хрома трека, сумма = 1.
    const float *mean_chroma;
    /// Хрома по долям: 12 × n_beats, максимум в доле = 1.
    const float *beat_chroma;
    /// Атаки на такт: 16 бинов × n_bars, максимум в такте = 1. Такт m начинается с доли downbeat_phase + meter·m.
    int n_bars;
    const float *bar_onsets;
    /// Энергия: 4 × n_energy (всего, низ, середина, верх), dBFS, кадр 20 мс.
    int n_energy;
    const float *energy_db;
} can_result;

can_state *can_create(double fs);
void can_feed(can_state *s, const float *const *ch, int channels, int frames);
/// 0 — готово, −1 — нет памяти. Повторный вызов отдаёт тот же итог.
int can_finish(can_state *s, can_result *out);
void can_destroy(can_state *s);

/// Время кадра огибающей атак (с): кадр k — окно, кончающееся на сэмпле (k + 1)·480; пик потока — у входа атаки.
double can_onset_frame_time(int frame, double fs);

#ifdef __cplusplus
}
#endif

#endif
