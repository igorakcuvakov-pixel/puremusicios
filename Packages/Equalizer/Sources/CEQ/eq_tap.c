// Колбэки MTAudioProcessingTap целиком на C. Хранилище tap — eq_stream; process — RT (eq_stream_process).
#include "eq_internal.h"
#include <math.h>

static _Atomic int32_t g_live_taps;

int32_t eq_live_taps(void) { return atomic_load(&g_live_taps); }

static void tap_init(MTAudioProcessingTapRef tap, void *info, void **storage) {
    (void)tap;
    eq_stream *s = info;
    *storage = s;
    atomic_fetch_add(&s->engine->live_taps, 1);
    atomic_fetch_add(&g_live_taps, 1);
}

static void tap_finalize(MTAudioProcessingTapRef tap) {
    eq_stream *s = MTAudioProcessingTapGetStorage(tap);
    eq_engine *e = s->engine;
    eq_stream_destroy(s);
    atomic_fetch_sub(&e->live_taps, 1);
    atomic_fetch_sub(&g_live_taps, 1);
}

static void tap_prepare(MTAudioProcessingTapRef tap, CMItemCount max_frames, const AudioStreamBasicDescription *f) {
    (void)max_frames;
    eq_stream_prepare_format(MTAudioProcessingTapGetStorage(tap), f);
}

static void tap_unprepare(MTAudioProcessingTapRef tap) {
    eq_stream_unprepare(MTAudioProcessingTapGetStorage(tap));
}

static void tap_process(MTAudioProcessingTapRef tap, CMItemCount frames, MTAudioProcessingTapFlags flags,
                        AudioBufferList *abl, CMItemCount *frames_out, MTAudioProcessingTapFlags *flags_out) {
    (void)flags;
    eq_stream *s = MTAudioProcessingTapGetStorage(tap);
    CMTimeRange range;
    if (MTAudioProcessingTapGetSourceAudio(tap, frames, abl, flags_out, &range, frames_out) != noErr) return;
    int64_t start = EQ_NO_TIME;
    if ((range.start.flags & kCMTimeFlags_Valid) && range.start.timescale > 0 && s->fs > 0)
        start = llround((double)range.start.value * s->fs / (double)range.start.timescale);
    eq_stream_process_abl(s, abl, (int)*frames_out, start, (uint32_t)*flags_out);
}

OSStatus eq_tap_create(eq_engine *e, float item_gain_db, float headroom_db, MTAudioProcessingTapRef *out) {
    eq_stream *s = eq_stream_create(e, item_gain_db);
    if (!s) return kAudio_MemFullError;
    eq_stream_set_headroom(s, headroom_db);
    MTAudioProcessingTapCallbacks cb = {
        .version = kMTAudioProcessingTapCallbacksVersion_0,
        .clientInfo = s,
        .init = tap_init,
        .finalize = tap_finalize,
        .prepare = tap_prepare,
        .unprepare = tap_unprepare,
        .process = tap_process,
    };
    OSStatus status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &cb, kMTAudioProcessingTapCreationFlag_PreEffects, out);
    if (status != noErr) eq_stream_destroy(s);
    return status;
}
