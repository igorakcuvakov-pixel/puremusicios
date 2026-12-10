#include "cspike.h"
#include <Accelerate/Accelerate.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <math.h>
#include <stdatomic.h>
#include <string.h>

// Контексты лежат в статическом пуле и не освобождаются: process после finalize виден, а не падает.
typedef struct {
    uint32_t item;
    cs_mode mode;
    _Atomic int finalized;
    uint32_t seq;
    double fs;
    int channels;
    vDSP_biquadm_Setup setup;
} cs_ctx;

static cs_ctx g_ctx[CS_MAX_ITEMS];
static float g_capture[2][CS_CAPTURE_FRAMES];
static _Atomic int64_t g_capture_max;
static int64_t g_capture_base[CS_MAX_ITEMS];
static cs_log_entry g_log[CS_LOG_CAPACITY];
static _Atomic int64_t g_log_count;
static _Atomic int32_t g_live;
static _Atomic int32_t g_after_finalize;
static cs_item_format g_format[CS_MAX_ITEMS];
static double g_coeffs[5] = {1, 0, 0, 0, 0};
static _Atomic uint64_t g_gain;   // старшие 32 бита — версия, младшие — float в битах
static double g_tick_s;

double cs_now(void) {
    if (g_tick_s == 0) {
        mach_timebase_info_data_t tb;
        mach_timebase_info(&tb);
        g_tick_s = (double)tb.numer / (double)tb.denom * 1e-9;
    }
    return (double)mach_absolute_time() * g_tick_s;
}

void cs_reset(void) {
    (void)cs_now();
    memset(g_capture, 0, sizeof g_capture);
    atomic_store(&g_capture_max, 0);
    for (int i = 0; i < CS_MAX_ITEMS; i++) g_capture_base[i] = -1;
    memset(g_format, 0, sizeof g_format);
    atomic_store(&g_log_count, 0);
    atomic_store(&g_after_finalize, 0);
    cs_set_gain_db(0, 0);
}

void cs_set_capture_base(uint32_t item, int64_t base) { g_capture_base[item % CS_MAX_ITEMS] = base; }
void cs_set_biquad(const double *c) { memcpy(g_coeffs, c, sizeof g_coeffs); }

void cs_set_gain_db(float db, uint32_t version) {
    uint32_t bits;
    memcpy(&bits, &db, sizeof bits);
    atomic_store(&g_gain, ((uint64_t)version << 32) | bits);
}

int64_t cs_capture_frames(void) { return atomic_load(&g_capture_max); }
const float *cs_capture(int channel) { return g_capture[channel ? 1 : 0]; }
int64_t cs_log_count(void) {
    int64_t n = atomic_load(&g_log_count);
    return n < CS_LOG_CAPACITY ? n : CS_LOG_CAPACITY;
}
const cs_log_entry *cs_log(void) { return g_log; }
int32_t cs_live_contexts(void) { return atomic_load(&g_live); }
int32_t cs_process_after_finalize(void) { return atomic_load(&g_after_finalize); }
cs_item_format cs_format(uint32_t item) { return g_format[item % CS_MAX_ITEMS]; }

uint64_t cs_phys_footprint(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return 0;
    return info.phys_footprint;
}

static void cs_init(MTAudioProcessingTapRef tap, void *info, void **storage) {
    uintptr_t v = (uintptr_t)info;
    uint32_t item = (uint32_t)(v >> 1);
    cs_ctx *c = &g_ctx[item % CS_MAX_ITEMS];
    c->item = item;
    c->mode = (cs_mode)(v & 1);
    c->seq = 0;
    c->setup = NULL;
    c->fs = 0;
    c->channels = 0;
    atomic_store(&c->finalized, 0);
    atomic_fetch_add(&g_live, 1);
    *storage = c;
}

static void cs_finalize(MTAudioProcessingTapRef tap) {
    cs_ctx *c = MTAudioProcessingTapGetStorage(tap);
    atomic_store(&c->finalized, 1);
    atomic_fetch_sub(&g_live, 1);
}

static void cs_prepare(MTAudioProcessingTapRef tap, CMItemCount maxFrames, const AudioStreamBasicDescription *f) {
    (void)maxFrames;
    cs_ctx *c = MTAudioProcessingTapGetStorage(tap);
    c->fs = f->mSampleRate;
    c->channels = (int)f->mChannelsPerFrame;
    cs_item_format *fm = &g_format[c->item % CS_MAX_ITEMS];
    fm->sample_rate = f->mSampleRate;
    fm->channels = f->mChannelsPerFrame;
    fm->format_flags = f->mFormatFlags;
    fm->bits = f->mBitsPerChannel;
    fm->prepare_calls++;
    if (c->mode == CS_BIQUAD && c->channels >= 1 && c->channels <= 2) {
        double co[10];
        for (int ch = 0; ch < c->channels; ch++) memcpy(&co[ch * 5], g_coeffs, sizeof g_coeffs);
        c->setup = vDSP_biquadm_CreateSetup(co, 1, (vDSP_Length)c->channels);
    }
}

static void cs_unprepare(MTAudioProcessingTapRef tap) {
    cs_ctx *c = MTAudioProcessingTapGetStorage(tap);
    if (c->setup) {
        vDSP_biquadm_DestroySetup(c->setup);
        c->setup = NULL;
    }
}

static void cs_process(MTAudioProcessingTapRef tap, CMItemCount n, MTAudioProcessingTapFlags flags,
                       AudioBufferList *abl, CMItemCount *nOut, MTAudioProcessingTapFlags *flagsOut) {
    (void)flags;
    cs_ctx *c = MTAudioProcessingTapGetStorage(tap);
    CMTimeRange r;
    OSStatus st = MTAudioProcessingTapGetSourceAudio(tap, n, abl, flagsOut, &r, nOut);
    if (atomic_load(&c->finalized)) {
        atomic_fetch_add(&g_after_finalize, 1);
        return;
    }
    if (st != noErr) return;
    int frames = (int)*nOut;
    int chs = (int)abl->mNumberBuffers;
    if (chs > 2) chs = 2;
    float *p[2] = {NULL, NULL};
    for (int i = 0; i < chs; i++) p[i] = (float *)abl->mBuffers[i].mData;
    int64_t start = CS_NO_TIME;
    if ((r.start.flags & kCMTimeFlags_Valid) && r.start.timescale > 0 && c->fs > 0)
        start = llround((double)r.start.value * c->fs / (double)r.start.timescale);
    uint64_t packed = atomic_load(&g_gain);
    uint32_t bits = (uint32_t)packed;
    float gdb;
    memcpy(&gdb, &bits, sizeof gdb);
    uint32_t version = (uint32_t)(packed >> 32);
    if (c->mode == CS_BIQUAD && c->setup && chs == c->channels)
        vDSP_biquadm(c->setup, (const float **)p, 1, p, 1, (vDSP_Length)frames);
    if (gdb != 0) {
        float k = powf(10.0f, gdb / 20.0f);
        for (int ch = 0; ch < chs; ch++)
            for (int i = 0; i < frames; i++) p[ch][i] *= k;
    }
    int64_t base = g_capture_base[c->item % CS_MAX_ITEMS];
    if (base >= 0 && start != CS_NO_TIME && chs > 0) {
        for (int i = 0; i < frames; i++) {
            int64_t pos = base + start + i;
            if (pos < 0 || pos >= CS_CAPTURE_FRAMES) continue;
            g_capture[0][pos] = p[0][i];
            g_capture[1][pos] = p[chs > 1 ? 1 : 0][i];
        }
        int64_t end = base + start + frames;
        int64_t cur = atomic_load(&g_capture_max);
        while (end > cur && !atomic_compare_exchange_weak(&g_capture_max, &cur, end)) {}
    }
    int64_t k = atomic_fetch_add(&g_log_count, 1);
    if (k < CS_LOG_CAPACITY)
        g_log[k] = (cs_log_entry){c->item, c->seq, start, (uint32_t)frames, *flagsOut, cs_now(), version};
    c->seq++;
}

OSStatus cs_tap_create(uint32_t item, cs_mode mode, MTAudioProcessingTapRef *out) {
    MTAudioProcessingTapCallbacks cb;
    cb.version = kMTAudioProcessingTapCallbacksVersion_0;
    cb.clientInfo = (void *)(uintptr_t)(((uintptr_t)item << 1) | (uintptr_t)mode);
    cb.init = cs_init;
    cb.finalize = cs_finalize;
    cb.prepare = cs_prepare;
    cb.unprepare = cs_unprepare;
    cb.process = cs_process;
    return MTAudioProcessingTapCreate(kCFAllocatorDefault, &cb, kMTAudioProcessingTapCreationFlag_PreEffects, out);
}
