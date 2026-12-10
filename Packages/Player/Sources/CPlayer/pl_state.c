// pl_state вне аудиопотока: создание, настройка буферов, писатель шкалы, чтение позиции.
#include "pl_internal.h"
#include <stdlib.h>
#include <string.h>

pl_state *pl_state_create(void) {
    pl_state *s = calloc(1, sizeof *s);
    if (!s) return NULL;
    s->last_anchor = PL_NO_TIME;
    s->tl.anchor_node = PL_NO_TIME;
    for (int i = 0; i < PL_RING; i++) s->ring[i].t.anchor_node = PL_NO_TIME;
    atomic_store(&s->fade_target, 1);
    return s;
}

static void free_input(pl_state *s) {
    for (int c = 0; c < PL_MAX_CHANNELS; c++) {
        free(s->in_data[c]);
        s->in_data[c] = NULL;
    }
}

void pl_state_destroy(pl_state *s) {
    if (!s) return;
    free_input(s);
    free(s);
}

bool pl_state_configure(pl_state *s, double fs, int channels, uint32_t max_frames) {
    if (channels < 1 || channels > PL_MAX_CHANNELS || !(fs > 0) || max_frames == 0) return false;
    free_input(s);
    for (int c = 0; c < channels; c++) {
        s->in_data[c] = calloc(max_frames, sizeof(float));
        if (!s->in_data[c]) {
            free_input(s);
            return false;
        }
    }
    s->fs = fs;
    s->channels = channels;
    s->max_frames = max_frames;
    s->level_step = (float)(1.0 / (0.010 * fs));
    s->has_expected = false;
    return true;
}

void pl_state_set_process(pl_state *s, pl_process_fn process) { s->process = process; }

uint32_t pl_publish(pl_state *s, const pl_timeline *t) {
    uint32_t idx = (atomic_load_explicit(&s->latest, memory_order_relaxed) + 1) % PL_RING;
    pl_slot *slot = &s->ring[idx];
    uint32_t seq = atomic_load_explicit(&slot->seq, memory_order_relaxed);
    atomic_store_explicit(&slot->seq, seq + 1, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    slot->t = *t;
    if (slot->t.count > PL_MAX_SEGMENTS) slot->t.count = PL_MAX_SEGMENTS;
    slot->version = ++s->version;
    atomic_store_explicit(&slot->seq, seq + 2, memory_order_release);
    atomic_store_explicit(&s->latest, idx, memory_order_release);
    if (t->anchor_node != PL_NO_TIME && t->anchor_node != s->last_anchor) atomic_store(&s->fade_target, 1);
    s->last_anchor = t->anchor_node;
    atomic_store_explicit(&s->published, s->version, memory_order_release);
    return s->version;
}

void pl_fade_out(pl_state *s) { atomic_store(&s->fade_target, 0); }

uint32_t pl_acknowledged(pl_state *s) { return atomic_load_explicit(&s->ack, memory_order_acquire); }

bool pl_position_read(pl_state *s, pl_position *out) {
    for (int attempt = 0; attempt < 4; attempt++) {
        uint32_t s1 = atomic_load_explicit(&s->pos_seq, memory_order_acquire);
        if (s1 & 1u) continue;
        *out = s->pos;
        atomic_thread_fence(memory_order_acquire);
        if (atomic_load_explicit(&s->pos_seq, memory_order_relaxed) == s1) return s1 != 0;
    }
    return false;
}

uint64_t pl_render_count(pl_state *s) { return atomic_load(&s->renders); }
uint64_t pl_discontinuities(pl_state *s) { return atomic_load(&s->discontinuities); }

void pl_debug_capture(pl_state *s, float *buffer, int64_t capacity) {
    atomic_store(&s->capture_cap, buffer ? capacity : 0);
    atomic_store(&s->capture, buffer);
}
