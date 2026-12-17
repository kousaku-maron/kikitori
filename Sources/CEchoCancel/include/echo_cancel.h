#ifndef KIKITORI_ECHO_CANCEL_H
#define KIKITORI_ECHO_CANCEL_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// WebRTC AEC3 on mono Float32 frames of 10 ms. `reference` is what the speakers play
/// (the system-audio track); `mic` is the captured microphone; `out` receives the mic
/// with the echo of `reference` removed. Not thread-safe; use one thread per handle.
typedef struct kk_echo_canceller kk_echo_canceller;

kk_echo_canceller *kk_echo_canceller_create(int sample_rate);
int kk_echo_canceller_frame_size(const kk_echo_canceller *canceller);
void kk_echo_canceller_process(kk_echo_canceller *canceller, const float *reference, const float *mic, float *out);
void kk_echo_canceller_destroy(kk_echo_canceller *canceller);

/// Single-producer single-consumer ring of float samples. The producer (the audio IO
/// thread) never blocks or allocates. Capacity is rounded up to a power of two.
typedef struct kk_ring kk_ring;

kk_ring *kk_ring_create(size_t capacity);
/// Writes all `count` samples, or none if they do not fit; returns whether it wrote.
int kk_ring_write_all(kk_ring *ring, const float *samples, size_t count);
size_t kk_ring_space(kk_ring *ring);
/// Reads up to `count` samples; returns how many were available.
size_t kk_ring_read(kk_ring *ring, float *samples, size_t count);
size_t kk_ring_available(kk_ring *ring);
void kk_ring_destroy(kk_ring *ring);

#ifdef __cplusplus
}
#endif

#endif
