#pragma once
// Измеритель уровней узла движка (план 11, «живая обложка»): после обработки элемента и плавного входа/ухода —
// то, что уходит на выход. Моно (L+R)/2, кадр — 1024 сэмпла: RMS, пик, три полосы и огибающая баса 30–150 Гц. Кольцо 256 кадров (5,5 с — больше задержки AirPlay), seqlock на
// кадре: писатель — рендер (без аллокаций, блокировок и рантайма), читатель — любой поток. Выключен — ноль работы.
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define PL_METER_FRAME_SAMPLES 1024
#define PL_METER_RING 256

typedef struct pl_meter pl_meter;
typedef struct pl_state pl_state;

/// Кадр: уровни в dBFS (тишина ≈ −200). Полосы — RMS после фильтров Баттерворта 2-го порядка:
/// бас — LP 250 Гц; середина — HP 250 + LP 4000; верх — HP 4000. low_db — пик огибающей баса 30–150 Гц за кадр
/// (HP2 30 + LP4 150, атака 3 мс, спад 160 мс — pl_low.h): под него двигаются обложка и карточка волны.
typedef struct {
    uint64_t index;          // номер кадра с включения узла, растёт на 1
    float rms_db;
    float peak_db;
    float band_db[3];        // бас, середина, верх
    float low_db;            // пик огибающей баса 30–150 Гц за кадр
    uint64_t host_time;      // mHostTime буфера, в котором кадр закончился; 0 — неизвестно
    float host_offset_s;     // от начала того буфера до конца кадра, с
} pl_meter_frame;

/// Не RT: измеритель сам по себе (тесты). В узле он живёт внутри pl_state — `pl_state_meter`.
pl_meter *pl_meter_create(void);
void pl_meter_destroy(pl_meter *m);
/// Измеритель узла; живёт столько же, сколько pl_state.
pl_meter *pl_state_meter(pl_state *s);

/// Включить (1 владелец) или выключить (0) — только тесты: приложение берёт и отпускает (`acquire`/`release`).
void pl_meter_enable(pl_meter *m, bool on);
/// Взять измеритель: кадры пишутся, пока его держит хоть один владелец («живая обложка», карточка «Моя волна»).
void pl_meter_acquire(pl_meter *m);
/// Отпустить; лишний release счёт ниже нуля не уводит.
void pl_meter_release(pl_meter *m);
int pl_meter_owners(pl_meter *m);
bool pl_meter_enabled(pl_meter *m);
/// RT. Накопить frames сэмплов (ch — каналы на месте, 1 или 2). host_time — mHostTime начала буфера или 0.
void pl_meter_feed(pl_meter *m, float *const *ch, int channels, int frames, double fs, uint64_t host_time);
/// Сколько кадров записано всего.
uint64_t pl_meter_count(pl_meter *m);
/// Кадр номер index, если он ещё в кольце и целый (писатель не внутри).
bool pl_meter_read(pl_meter *m, uint64_t index, pl_meter_frame *out);

#ifdef __cplusplus
}
#endif
