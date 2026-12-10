#pragma once
// Узел движка локальных треков (план 10b): шкала сегментов во времени плеера и рендер без аллокаций.
// Писатель шкалы — один поток (очередь движка). Рендер (pl_render) — RT: без malloc, free, мьютексов,
// dispatch и Objective-C (проверяет Tools/check-rt-symbols.sh).
#include <AudioToolbox/AudioToolbox.h>
#include <stdbool.h>
#include <stdint.h>
#include "pl_meter.h"   // измеритель уровней узла (план 11)

#ifdef __cplusplus
extern "C" {
#endif

#define PL_MAX_SEGMENTS 8
#define PL_MAX_CHANNELS 2
static const int64_t PL_NO_TIME = INT64_MIN;

/// Обработчик куска сегмента (RT): ctx — то, что фабрика вернула для элемента (у эквалайзера — eq_stream *),
/// ch — каналы на месте, item_frame — кадр элемента первого сэмпла куска.
typedef void (*pl_process_fn)(void *ctx, float *const *ch, int channels, int frames, int64_t item_frame, uint32_t flags);

/// Сегмент: кусок элемента очереди, поставленный в AVAudioPlayerNode.
typedef struct {
    uint64_t token;          // запись очереди (растёт с каждой постановкой), 0 не бывает
    int64_t player_start;    // кадр времени плеера, с которого сегмент звучит
    int64_t frames;          // длина, кадры
    int64_t item_offset;     // кадр элемента в начале сегмента (перемотка)
    float gain;              // линейная громкость трека ≤ 1 — когда обработчика нет
    void *ctx;               // контекст обработчика или NULL
} pl_segment;

/// Шкала: где время плеера 0 в кадрах узла и какие сегменты за ним идут.
typedef struct {
    int64_t anchor_node;     // ts.mSampleTime, где время плеера = 0; PL_NO_TIME — плеер не играет
    uint32_t count;
    pl_segment seg[PL_MAX_SEGMENTS];
} pl_timeline;

/// Позиция после последнего отрисованного буфера (читается из любого потока).
typedef struct {
    uint64_t token;          // 0 — сегмента под буфером не было
    int64_t item_frame;      // кадр элемента после буфера
    int64_t item_frames;     // длина элемента целиком (item_offset + frames сегмента)
    double sample_rate;      // частота узла: секунды = item_frame / sample_rate
    int64_t player_frame;    // кадр плеера после буфера
    double node_time;        // ts.mSampleTime + frames
    uint64_t host_time;      // ts.mHostTime
    uint32_t version;        // версия шкалы, по которой считали
} pl_position;

typedef struct pl_state pl_state;

pl_state *pl_state_create(void);
void pl_state_destroy(pl_state *s);
/// Не RT, рендер стоит (allocateRenderResources): буферы входа на max_frames.
bool pl_state_configure(pl_state *s, double fs, int channels, uint32_t max_frames);
void pl_state_set_process(pl_state *s, pl_process_fn process);
/// Писатель шкалы (один поток). Новый anchor_node — плавный вход 10 мс от нуля. Возвращает версию.
uint32_t pl_publish(pl_state *s, const pl_timeline *t);
/// Плавный уход в тишину за 10 мс (пауза, перемотка, стоп). Снимается следующей pl_publish с новым якорем.
void pl_fade_out(pl_state *s);
/// Версия шкалы, с которой рендер закончил последний буфер: контекст, выпавший из шкалы версии v,
/// свободен, когда pl_acknowledged(s) ≥ v (или рендер остановлен).
uint32_t pl_acknowledged(pl_state *s);
bool pl_position_read(pl_state *s, pl_position *out);
uint64_t pl_render_count(pl_state *s);
/// Буферы, у которых ts.mSampleTime не продолжил предыдущий (пропуск цикла рендера).
uint64_t pl_discontinuities(pl_state *s);

/// Блок «дай вход» AUv3 (AURenderPullInputBlock) в виде C-типа: в C нет ARC — вызов без objc_retain/objc_release.
typedef OSStatus (^pl_pull_block)(AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, uint32_t frames,
                                  long bus, AudioBufferList *data);

/// RT. Забрать вход у плеера в свои буферы, обработать на месте, отдать в out (указатели или копия).
OSStatus pl_render(pl_state *s, const AudioTimeStamp *ts, uint32_t frames, AudioBufferList *out, pl_pull_block pull);

/// Для тестов: копия выхода канала 0 по кадрам плеера [0, capacity). NULL — выключить. Не RT-вызов.
void pl_debug_capture(pl_state *s, float *buffer, int64_t capacity);

#ifdef __cplusplus
}
#endif
