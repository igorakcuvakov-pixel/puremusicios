// Аудиопоток узла движка: шкала сегментов → обработчик элемента по кускам, плавный вход/уход, позиция.
// Здесь нет malloc, free, мьютексов, dispatch и Objective-C — это проверяет Tools/check-rt-symbols.sh.
#include "pl_internal.h"
#include <math.h>
#include <string.h>

static AudioBufferList *input(pl_state *s, uint32_t frames) {
    if (frames > s->max_frames || s->channels == 0) return NULL;
    s->in.mNumberBuffers = (UInt32)s->channels;
    for (int c = 0; c < s->channels; c++) {
        s->in.mBuffers[c].mNumberChannels = 1;
        s->in.mBuffers[c].mDataByteSize = frames * (UInt32)sizeof(float);
        s->in.mBuffers[c].mData = s->in_data[c];
    }
    return (AudioBufferList *)&s->in;
}

/// Новая шкала, если писатель опубликовал. Новый якорь — плавный вход от нуля.
static void pull_timeline(pl_state *s) {
    uint32_t published = atomic_load_explicit(&s->published, memory_order_acquire);
    if (published == s->tl_version) return;
    for (int attempt = 0; attempt < 3; attempt++) {
        uint32_t idx = atomic_load_explicit(&s->latest, memory_order_acquire);
        pl_slot *slot = &s->ring[idx];
        uint32_t s1 = atomic_load_explicit(&slot->seq, memory_order_acquire);
        if (s1 & 1u) continue;
        int64_t old_anchor = s->tl.anchor_node;
        pl_timeline copy;
        memcpy(&copy, &slot->t, sizeof copy);
        uint32_t version = slot->version;
        atomic_thread_fence(memory_order_acquire);
        if (atomic_load_explicit(&slot->seq, memory_order_relaxed) != s1) continue;
        s->tl = copy;
        s->tl_version = version;
        if (copy.anchor_node != PL_NO_TIME && copy.anchor_node != old_anchor) s->level = 0;
        return;
    }
}

/// Уровень к цели (линейно 10 мс) на кадрах [from, to).
static void apply_level(pl_state *s, float *const *ch, int channels, int from, int to, int target) {
    float goal = target ? 1.0f : 0.0f;
    if (s->level == goal) {
        if (goal == 0.0f)
            for (int c = 0; c < channels; c++) memset(ch[c] + from, 0, sizeof(float) * (size_t)(to - from));
        return;
    }
    for (int i = from; i < to; i++) {
        if (s->level < goal) {
            s->level += s->level_step;
            if (s->level > goal) s->level = goal;
        } else if (s->level > goal) {
            s->level -= s->level_step;
            if (s->level < goal) s->level = goal;
        }
        for (int c = 0; c < channels; c++) ch[c][i] *= s->level;
    }
}

static const pl_segment *find(const pl_timeline *t, int64_t p, int64_t *next_start) {
    *next_start = INT64_MAX;
    for (uint32_t k = 0; k < t->count; k++) {
        const pl_segment *g = &t->seg[k];
        if (p >= g->player_start && p < g->player_start + g->frames) return g;
        if (g->player_start > p && g->player_start < *next_start) *next_start = g->player_start;
    }
    return NULL;
}

static void publish_position(pl_state *s) {
    uint32_t seq = atomic_load_explicit(&s->pos_seq, memory_order_relaxed);
    atomic_store_explicit(&s->pos_seq, seq + 1, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    s->pos = s->pos_local;
    atomic_store_explicit(&s->pos_seq, seq + 2, memory_order_release);
}

OSStatus pl_render(pl_state *s, const AudioTimeStamp *ts, uint32_t frames, AudioBufferList *out, pl_pull_block pull) {
    AudioBufferList *in = input(s, frames);
    if (!in) return kAudioUnitErr_TooManyFramesToProcess;
    if (!pull) return kAudioUnitErr_NoConnection;
    AudioUnitRenderActionFlags pull_flags = 0;
    OSStatus status = pull(&pull_flags, ts, frames, 0, in);
    if (status != noErr) return status;
    int channels = (int)in->mNumberBuffers;
    if (channels > s->channels) channels = s->channels;
    float *ch[PL_MAX_CHANNELS] = {NULL, NULL};
    for (int c = 0; c < channels; c++) ch[c] = in->mBuffers[c].mData;
    pull_timeline(s);
    bool timed = (ts->mFlags & kAudioTimeStampSampleTimeValid) != 0;
    if (timed) {
        if (s->has_expected && ts->mSampleTime != s->expected_ts)
            atomic_fetch_add_explicit(&s->discontinuities, 1, memory_order_relaxed);
        s->expected_ts = ts->mSampleTime + frames;
        s->has_expected = true;
    }
    int target = atomic_load_explicit(&s->fade_target, memory_order_relaxed);
    int n_frames = (int)frames;
    if (timed && s->tl.anchor_node != PL_NO_TIME) {
        int64_t p0 = llround(ts->mSampleTime) - s->tl.anchor_node;
        int first = p0 >= 0 ? 0 : (-p0 >= n_frames ? n_frames : (int)-p0);
        for (int c = 0; c < channels; c++) memset(ch[c], 0, sizeof(float) * (size_t)first);   // до якоря — тишина
        int i = first;
        while (i < n_frames) {
            int64_t p = p0 + i, next_start;
            const pl_segment *g = find(&s->tl, p, &next_start);
            int n = n_frames - i;
            if (g) {
                int64_t left = g->player_start + g->frames - p;
                if (left < n) n = (int)left;
                int64_t item_frame = g->item_offset + (p - g->player_start);
                float *part[PL_MAX_CHANNELS] = {NULL, NULL};
                for (int c = 0; c < channels; c++) part[c] = ch[c] + i;
                if (s->process && g->ctx) {
                    s->process(g->ctx, part, channels, n, item_frame, 0);
                } else if (g->gain != 1.0f) {
                    for (int c = 0; c < channels; c++)
                        for (int k = 0; k < n; k++) part[c][k] *= g->gain;
                }
                s->pos_local.token = g->token;
                s->pos_local.item_frame = item_frame + n;
                s->pos_local.item_frames = g->item_offset + g->frames;
            } else if (next_start != INT64_MAX && next_start - p < n) {
                n = (int)(next_start - p);
            }
            i += n;
        }
        apply_level(s, ch, channels, first, n_frames, target);
        float *cap = atomic_load_explicit(&s->capture, memory_order_acquire);
        if (cap) {
            int64_t capacity = atomic_load_explicit(&s->capture_cap, memory_order_relaxed);
            for (int k = first; k < n_frames; k++) {
                int64_t p = p0 + k;
                if (p >= 0 && p < capacity && channels > 0) cap[p] = ch[0][k];
            }
        }
        s->pos_local.player_frame = p0 + n_frames;
    } else {
        apply_level(s, ch, channels, 0, n_frames, target);
    }
    if (timed) {
        s->pos_local.node_time = ts->mSampleTime + frames;
        s->pos_local.host_time = ts->mHostTime;
    }
    s->pos_local.version = s->tl_version;
    s->pos_local.sample_rate = s->fs;
    publish_position(s);
    pl_meter_feed(&s->meter, ch, channels, n_frames, s->fs, (ts->mFlags & kAudioTimeStampHostTimeValid) ? ts->mHostTime : 0);
    for (UInt32 c = 0; c < out->mNumberBuffers && (int)c < channels; c++) {
        if (out->mBuffers[c].mData == NULL) {
            out->mBuffers[c].mData = ch[c];
        } else if (out->mBuffers[c].mData != ch[c]) {
            memcpy(out->mBuffers[c].mData, ch[c], sizeof(float) * frames);
        }
        out->mBuffers[c].mDataByteSize = frames * (UInt32)sizeof(float);
    }
    atomic_fetch_add_explicit(&s->renders, 1, memory_order_relaxed);
    atomic_store_explicit(&s->ack, s->tl_version, memory_order_release);
    return noErr;
}
