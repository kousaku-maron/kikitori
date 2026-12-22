#include "echo_cancel.h"

#include <atomic>
#include <memory>
#include <vector>
#include <webrtc/modules/audio_processing/include/audio_processing.h>

struct kk_echo_canceller {
    rtc::scoped_refptr<webrtc::AudioProcessing> apm;
    webrtc::StreamConfig stream;
    std::vector<float> reference_scratch;
};

kk_echo_canceller *kk_echo_canceller_create(int sample_rate) {
    auto apm = webrtc::AudioProcessingBuilder().Create();
    if (!apm) return nullptr;
    webrtc::AudioProcessing::Config config;
    config.echo_canceller.enabled = true;
    config.echo_canceller.mobile_mode = false;
    config.high_pass_filter.enabled = true;
    apm->ApplyConfig(config);
    auto *canceller = new kk_echo_canceller{apm, webrtc::StreamConfig(sample_rate, 1), {}};
    canceller->reference_scratch.resize(canceller->stream.num_frames());
    return canceller;
}

int kk_echo_canceller_frame_size(const kk_echo_canceller *canceller) {
    return static_cast<int>(canceller->stream.num_frames());
}

void kk_echo_canceller_process(kk_echo_canceller *canceller, const float *reference, const float *mic, float *out) {
    const float *reference_in[] = {reference};
    float *reference_out[] = {canceller->reference_scratch.data()};
    canceller->apm->ProcessReverseStream(reference_in, canceller->stream, canceller->stream, reference_out);
    canceller->apm->set_stream_delay_ms(0);
    const float *mic_in[] = {mic};
    float *mic_out[] = {out};
    canceller->apm->ProcessStream(mic_in, canceller->stream, canceller->stream, mic_out);
}

void kk_echo_canceller_destroy(kk_echo_canceller *canceller) { delete canceller; }

struct kk_ring {
    std::unique_ptr<float[]> buffer;
    size_t mask;
    std::atomic<size_t> head{0};  // written by the producer
    std::atomic<size_t> tail{0};  // written by the consumer
    std::atomic<size_t> dropped{0};
    std::atomic<size_t> received{0};
};

kk_ring *kk_ring_create(size_t capacity) {
    size_t size = 1;
    while (size < capacity) size <<= 1;
    auto *ring = new kk_ring;
    ring->buffer.reset(new float[size]);
    ring->mask = size - 1;
    return ring;
}

size_t kk_ring_space(kk_ring *ring) {
    return ring->mask + 1 - (ring->head.load(std::memory_order_relaxed) - ring->tail.load(std::memory_order_acquire));
}

void kk_ring_write(kk_ring *ring, const float *samples, size_t count) {
    const size_t head = ring->head.load(std::memory_order_relaxed);
    for (size_t i = 0; i < count; i++) ring->buffer[(head + i) & ring->mask] = samples[i];
    ring->head.store(head + count, std::memory_order_release);
    ring->received.fetch_add(count, std::memory_order_relaxed);
}

void kk_ring_note_dropped(kk_ring *ring, size_t count) {
    ring->dropped.fetch_add(count, std::memory_order_relaxed);
    ring->received.fetch_add(count, std::memory_order_relaxed);
}

size_t kk_ring_received(const kk_ring *ring) { return ring->received.load(std::memory_order_relaxed); }

size_t kk_ring_take_dropped(kk_ring *ring) {
    return ring->dropped.exchange(0, std::memory_order_relaxed);
}

size_t kk_ring_read(kk_ring *ring, float *samples, size_t count) {
    const size_t tail = ring->tail.load(std::memory_order_relaxed);
    const size_t head = ring->head.load(std::memory_order_acquire);
    const size_t available = head - tail;
    const size_t n = count < available ? count : available;
    for (size_t i = 0; i < n; i++) samples[i] = ring->buffer[(tail + i) & ring->mask];
    ring->tail.store(tail + n, std::memory_order_release);
    return n;
}

size_t kk_ring_available(kk_ring *ring) {
    return ring->head.load(std::memory_order_acquire) - ring->tail.load(std::memory_order_relaxed);
}

void kk_ring_destroy(kk_ring *ring) { delete ring; }
