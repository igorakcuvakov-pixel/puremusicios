#pragma once
// Внутреннее устройство pl_state: кольцо шкал на seqlock, вход рендера, состояние плавного входа и позиции.
#include "pl_render.h"
#include "pl_meter_impl.h"
#include <stdatomic.h>

#define PL_RING 4

typedef struct {
    _Atomic uint32_t seq;            // нечётный — писатель внутри
    uint32_t version;
    pl_timeline t;
} pl_slot;

/// AudioBufferList на два канала.
typedef struct {
    UInt32 mNumberBuffers;
    AudioBuffer mBuffers[PL_MAX_CHANNELS];
} pl_abl;

struct pl_state {
    // Писатель
    pl_slot ring[PL_RING];
    _Atomic uint32_t latest;
    _Atomic uint32_t published;
    uint32_t version;                // только писатель
    int64_t last_anchor;             // только писатель
    _Atomic int fade_target;         // 1 — звук, 0 — тишина
    // Настройка (рендер стоит)
    pl_process_fn process;
    double fs;
    int channels;
    uint32_t max_frames;
    float *in_data[PL_MAX_CHANNELS];
    pl_abl in;
    // Только рендер
    pl_timeline tl;
    uint32_t tl_version;
    float level;                     // 0…1, плавный вход и уход
    float level_step;                // 1 / (0,010·fs)
    double expected_ts;
    bool has_expected;
    pl_position pos_local;
    // Чтение снаружи
    _Atomic uint32_t ack;
    _Atomic uint32_t pos_seq;
    pl_position pos;
    _Atomic uint64_t renders;
    _Atomic uint64_t discontinuities;
    _Atomic(float *) capture;
    _Atomic int64_t capture_cap;
    pl_meter meter;                  // уровни выхода для «живой обложки» (план 11), по умолчанию выключен
};
