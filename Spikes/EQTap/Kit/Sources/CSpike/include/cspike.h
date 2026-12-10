#pragma once
#include <MediaToolbox/MediaToolbox.h>
#include <stdbool.h>
#include <stdint.h>

#define CS_CAPTURE_FRAMES (20 * 48000)
#define CS_LOG_CAPACITY 100000
#define CS_MAX_ITEMS 1024
static const int64_t CS_NO_TIME = INT64_MIN;   // макрос INT64_MIN Swift не импортирует

typedef enum { CS_PASSTHROUGH = 0, CS_BIQUAD = 1 } cs_mode;

/// Один вызов process.
typedef struct {
    uint32_t item;          // номер элемента (serial)
    uint32_t seq;           // номер вызова внутри элемента
    int64_t start_frame;    // timeRange.start в кадрах; CS_NO_TIME — время не пришло
    uint32_t frames;        // numberFramesOut
    uint32_t flags;         // флаги из GetSourceAudio
    double host_s;          // cs_now() в момент вызова
    uint32_t version;       // версия усиления, применённая в буфере
} cs_log_entry;

/// Что пришло в prepare.
typedef struct {
    double sample_rate;
    uint32_t channels;
    uint32_t format_flags;
    uint32_t bits;
    uint32_t prepare_calls;
} cs_item_format;

void cs_reset(void);                                  // не RT: журнал, захват, форматы, усиление 0 dB
double cs_now(void);                                  // секунды по mach_absolute_time
OSStatus cs_tap_create(uint32_t item, cs_mode mode, MTAudioProcessingTapRef *out);
void cs_set_capture_base(uint32_t item, int64_t base_frame);   // −1 — не захватывать
void cs_set_biquad(const double *coeffs5);            // [b0 b1 b2 a1 a2] для CS_BIQUAD, берётся в prepare
void cs_set_gain_db(float db, uint32_t version);      // атомарно, читается каждым process
int64_t cs_capture_frames(void);
const float *cs_capture(int channel);
int64_t cs_log_count(void);
const cs_log_entry *cs_log(void);
int32_t cs_live_contexts(void);                       // init++ / finalize--
int32_t cs_process_after_finalize(void);
cs_item_format cs_format(uint32_t item);
uint64_t cs_phys_footprint(void);                     // task_vm_info.phys_footprint, байты
