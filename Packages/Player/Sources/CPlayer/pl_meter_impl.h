#pragma once
// Устройство pl_meter: накопитель (только рендер) и кольцо кадров на seqlock (читатели — любые потоки).
#include "pl_meter.h"
#include "pl_low.h"
#include <stdatomic.h>

typedef struct {
    _Atomic uint32_t seq;        // нечётный — писатель внутри; 0 — ни разу не писан
    uint64_t index;
    pl_meter_frame frame;
} pl_meter_slot;

struct pl_meter {
    _Atomic int on;              // сколько владельцев держат измеритель (0 — выключен)
    // Только рендер
    int idle;                    // был выключен: перед первым кадром — чистый накопитель и фильтры
    double fs;
    double co[4][5];             // LP250, HP250, LP4000, HP4000: b0 b1 b2 a1 a2
    double z[4][2];
    double sum, band[3];
    float peak;
    int count;
    pl_low low;                  // огибающая баса 30–150 Гц
    // Кольцо
    _Atomic uint64_t written;
    pl_meter_slot slots[PL_METER_RING];
};
