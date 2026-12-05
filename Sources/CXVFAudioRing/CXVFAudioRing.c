#include "CXVFAudioRing.h"

#include <stdatomic.h>
#include <float.h>
#include <math.h>
#include <mach/mach_time.h>
#include <stdlib.h>
#include <string.h>

typedef unsigned __int128 XVFFixedPhase;

struct XVFAudioRing {
    float *samples;
    uint64_t capacity;
    uint64_t mask;
    double base_step;
    XVFFixedPhase phase;
    bool rebuffering;
    _Atomic uint64_t resume_threshold;
    _Atomic uint64_t write_index;
    _Atomic uint64_t read_index;
    _Atomic uint64_t written_samples;
    _Atomic uint64_t rendered_frames;
    _Atomic uint64_t last_render_host_time;
    _Atomic uint64_t underrun_frames;
    _Atomic uint64_t underrun_callbacks;
    _Atomic uint64_t overrun_samples;
    _Atomic uint64_t discarded_samples;
    _Atomic uint64_t discard_before_index;
    _Atomic uint64_t rate_adjustment_bits;
    _Atomic bool muted;
};

struct XVFRTSignalMeter {
    double active_rms_threshold;
    _Atomic uint64_t callback_count;
    _Atomic uint64_t last_callback_host_time;
    _Atomic uint64_t last_active_host_time;
    _Atomic int32_t queue_error_status;
    _Atomic uint64_t rms_bits;
    _Atomic uint64_t peak_bits;
    _Atomic uint64_t zero_fraction_bits;
};

static bool is_power_of_two(uint64_t value) {
    return value >= 2 && (value & (value - 1)) == 0;
}

static uint64_t double_to_bits(double value) {
    uint64_t bits = 0;
    memcpy(&bits, &value, sizeof(bits));
    return bits;
}

static double bits_to_double(uint64_t bits) {
    double value = 0;
    memcpy(&value, &bits, sizeof(value));
    return value;
}

uint64_t xvf_monotonic_host_time(void) {
    return mach_continuous_time();
}

double xvf_host_time_to_seconds(uint64_t host_time) {
    mach_timebase_info_data_t timebase = {0};
    mach_timebase_info(&timebase);
    return (double)host_time * (double)timebase.numer
        / (double)timebase.denom / 1000000000.0;
}

static float pcm16le_to_float(const uint8_t *bytes) {
    uint16_t raw = (uint16_t)bytes[0] | ((uint16_t)bytes[1] << 8);
    int16_t sample = (int16_t)raw;
    return (float)sample / 32768.0f;
}

static void atomic_store_max(_Atomic uint64_t *value, uint64_t candidate) {
    uint64_t current = atomic_load_explicit(value, memory_order_relaxed);
    while (candidate > current &&
           !atomic_compare_exchange_weak_explicit(
               value,
               &current,
               candidate,
               memory_order_release,
               memory_order_relaxed
           )) {
    }
}

XVFAudioRing *xvf_audio_ring_create(
    uint32_t capacity_samples,
    double input_sample_rate,
    double output_sample_rate
) {
    if (!is_power_of_two(capacity_samples) ||
        !isfinite(input_sample_rate) ||
        !isfinite(output_sample_rate) ||
        input_sample_rate <= 0 ||
        output_sample_rate <= 0) {
        return NULL;
    }
    XVFAudioRing *ring = calloc(1, sizeof(XVFAudioRing));
    if (ring == NULL) {
        return NULL;
    }
    ring->samples = calloc(capacity_samples, sizeof(float));
    if (ring->samples == NULL) {
        free(ring);
        return NULL;
    }
    ring->capacity = capacity_samples;
    ring->mask = capacity_samples - 1;
    ring->base_step = input_sample_rate / output_sample_rate;
    if (!isfinite(ring->base_step)) {
        ring->base_step = DBL_MAX;
    } else if (ring->base_step <= 0) {
        ring->base_step = nextafter(0.0, 1.0);
    }
    ring->rebuffering = true;
    atomic_init(&ring->write_index, 0);
    atomic_init(&ring->read_index, 0);
    atomic_init(&ring->written_samples, 0);
    atomic_init(&ring->rendered_frames, 0);
    atomic_init(&ring->last_render_host_time, 0);
    atomic_init(&ring->underrun_frames, 0);
    atomic_init(&ring->underrun_callbacks, 0);
    atomic_init(&ring->overrun_samples, 0);
    atomic_init(&ring->discarded_samples, 0);
    atomic_init(&ring->discard_before_index, 0);
    atomic_init(&ring->resume_threshold, 1);
    atomic_init(&ring->rate_adjustment_bits, double_to_bits(1.0));
    atomic_init(&ring->muted, false);
    return ring;
}

void xvf_audio_ring_destroy(XVFAudioRing *ring) {
    if (ring == NULL) {
        return;
    }
    free(ring->samples);
    free(ring);
}

static size_t writable_samples(XVFAudioRing *ring, size_t requested) {
    uint64_t write_index = atomic_load_explicit(
        &ring->write_index,
        memory_order_relaxed
    );
    uint64_t read_index = atomic_load_explicit(
        &ring->read_index,
        memory_order_acquire
    );
    if (read_index > write_index) {
        atomic_fetch_add_explicit(
            &ring->overrun_samples,
            requested,
            memory_order_relaxed
        );
        return 0;
    }
    uint64_t used = write_index - read_index;
    if (used > ring->capacity || requested > ring->capacity - used) {
        atomic_fetch_add_explicit(
            &ring->overrun_samples,
            requested,
            memory_order_relaxed
        );
        return 0;
    }
    return requested;
}

size_t xvf_audio_ring_write_pcm16le(
    XVFAudioRing *ring,
    const uint8_t *bytes,
    size_t sample_count
) {
    if (ring == NULL || bytes == NULL || sample_count == 0) {
        return 0;
    }
    if (writable_samples(ring, sample_count) == 0) {
        return 0;
    }
    uint64_t write_index = atomic_load_explicit(
        &ring->write_index,
        memory_order_relaxed
    );
    for (size_t index = 0; index < sample_count; index++) {
        ring->samples[(write_index + index) & ring->mask] =
            pcm16le_to_float(bytes + index * 2);
    }
    atomic_store_explicit(
        &ring->write_index,
        write_index + sample_count,
        memory_order_release
    );
    atomic_fetch_add_explicit(
        &ring->written_samples,
        sample_count,
        memory_order_relaxed
    );
    return sample_count;
}

size_t xvf_audio_ring_write_silence(
    XVFAudioRing *ring,
    size_t sample_count
) {
    if (ring == NULL || sample_count == 0) {
        return 0;
    }
    if (writable_samples(ring, sample_count) == 0) {
        return 0;
    }
    uint64_t write_index = atomic_load_explicit(
        &ring->write_index,
        memory_order_relaxed
    );
    for (size_t index = 0; index < sample_count; index++) {
        ring->samples[(write_index + index) & ring->mask] = 0.0f;
    }
    atomic_store_explicit(
        &ring->write_index,
        write_index + sample_count,
        memory_order_release
    );
    atomic_fetch_add_explicit(
        &ring->written_samples,
        sample_count,
        memory_order_relaxed
    );
    return sample_count;
}

size_t xvf_audio_ring_write_f32_stereo_mix(
    XVFAudioRing *ring,
    const float *left,
    const float *right,
    size_t sample_count
) {
    if (ring == NULL || left == NULL || sample_count == 0 ||
        writable_samples(ring, sample_count) == 0) {
        return 0;
    }
    uint64_t write_index = atomic_load_explicit(
        &ring->write_index,
        memory_order_relaxed
    );
    for (size_t index = 0; index < sample_count; index++) {
        ring->samples[(write_index + index) & ring->mask] = right == NULL
            ? left[index]
            : (left[index] + right[index]) * 0.5f;
    }
    atomic_store_explicit(
        &ring->write_index,
        write_index + sample_count,
        memory_order_release
    );
    atomic_fetch_add_explicit(
        &ring->written_samples,
        sample_count,
        memory_order_relaxed
    );
    return sample_count;
}

size_t xvf_audio_ring_write_f32_interleaved_mix(
    XVFAudioRing *ring,
    const float *samples,
    uint32_t channels,
    size_t frame_count
) {
    if (ring == NULL || samples == NULL || channels == 0 || frame_count == 0 ||
        writable_samples(ring, frame_count) == 0) {
        return 0;
    }
    uint64_t write_index = atomic_load_explicit(
        &ring->write_index,
        memory_order_relaxed
    );
    for (size_t frame = 0; frame < frame_count; frame++) {
        const float left = samples[frame * channels];
        ring->samples[(write_index + frame) & ring->mask] = channels == 1
            ? left
            : (left + samples[frame * channels + 1]) * 0.5f;
    }
    atomic_store_explicit(
        &ring->write_index,
        write_index + frame_count,
        memory_order_release
    );
    atomic_fetch_add_explicit(
        &ring->written_samples,
        frame_count,
        memory_order_relaxed
    );
    return frame_count;
}

static double resampling_step(XVFAudioRing *ring) {
    double adjustment = bits_to_double(atomic_load_explicit(
        &ring->rate_adjustment_bits,
        memory_order_relaxed
    ));
    if (!isfinite(adjustment) || adjustment <= 0) {
        adjustment = 1.0;
    }
    if (ring->base_step > DBL_MAX / adjustment) {
        return DBL_MAX;
    }
    double step = ring->base_step * adjustment;
    if (!isfinite(step)) {
        return DBL_MAX;
    }
    return step > 0 ? step : nextafter(0.0, 1.0);
}

static XVFFixedPhase fixed_resampling_step(double step) {
    XVFFixedPhase maximum = ~(XVFFixedPhase)0;
    if (step >= 0x1p64) {
        return maximum;
    }
    double whole = floor(step);
    uint64_t whole_samples = (uint64_t)whole;
    uint64_t fraction = (uint64_t)((step - whole) * 0x1p64);
    XVFFixedPhase fixed = ((XVFFixedPhase)whole_samples << 64) | fraction;
    return fixed == 0 ? 1 : fixed;
}

static XVFFixedPhase add_phase_saturating(
    XVFFixedPhase phase,
    XVFFixedPhase step
) {
    XVFFixedPhase next = phase + step;
    return next < phase ? ~(XVFFixedPhase)0 : next;
}

static XVFFixedPhase normalize_fractional_boundary(XVFFixedPhase phase) {
    const uint64_t tolerance = UINT64_C(1) << 32;
    uint64_t fraction = (uint64_t)phase;
    if (fraction == 0) {
        return phase;
    }
    uint64_t distance_to_next = 0 - fraction;
    if (distance_to_next <= tolerance) {
        return add_phase_saturating(phase, distance_to_next);
    }
    if (fraction <= tolerance) {
        return phase - fraction;
    }
    return phase;
}

static bool phase_has_whole_sample(XVFFixedPhase phase) {
    return (phase >> 64) != 0;
}

static void consume_whole_phase(
    uint64_t write_index,
    uint64_t *read_index,
    XVFFixedPhase *phase
) {
    if (!phase_has_whole_sample(*phase) || *read_index >= write_index) {
        return;
    }
    uint64_t available = write_index - *read_index;
    uint64_t whole_phase = (uint64_t)(*phase >> 64);
    uint64_t advance = whole_phase < available ? whole_phase : available;
    *read_index += advance;
    *phase -= (XVFFixedPhase)advance << 64;
}

static uint32_t render_full_underrun(
    XVFAudioRing *ring,
    float *left,
    float *right,
    uint32_t output_frames
) {
    memset(left, 0, output_frames * sizeof(float));
    memset(right, 0, output_frames * sizeof(float));
    atomic_fetch_add_explicit(
        &ring->underrun_frames,
        output_frames,
        memory_order_relaxed
    );
    atomic_fetch_add_explicit(
        &ring->underrun_callbacks,
        1,
        memory_order_relaxed
    );
    atomic_fetch_add_explicit(
        &ring->rendered_frames,
        output_frames,
        memory_order_relaxed
    );
    return 0;
}

uint32_t xvf_audio_ring_render_stereo(
    XVFAudioRing *ring,
    float *left,
    float *right,
    uint32_t output_frames
) {
    if (ring == NULL || left == NULL || right == NULL) {
        return 0;
    }
    atomic_store_explicit(
        &ring->last_render_host_time,
        mach_continuous_time(),
        memory_order_relaxed
    );
    uint64_t read_index = atomic_load_explicit(
        &ring->read_index,
        memory_order_relaxed
    );
    uint64_t discard_before = atomic_load_explicit(
        &ring->discard_before_index,
        memory_order_acquire
    );
    // A discard boundary is published after its write-index snapshot. Loading
    // the boundary first guarantees this write snapshot is at least as new.
    uint64_t write_index = atomic_load_explicit(
        &ring->write_index,
        memory_order_acquire
    );
    bool invalid_snapshot = read_index > write_index ||
        discard_before > write_index;
    if (!invalid_snapshot &&
        write_index - read_index > ring->capacity) {
        invalid_snapshot = true;
    }
    if (invalid_snapshot) {
        ring->phase = 0;
        ring->rebuffering = true;
        atomic_store_explicit(
            &ring->read_index,
            write_index,
            memory_order_release
        );
        return render_full_underrun(
            ring,
            left,
            right,
            output_frames
        );
    }
    if (discard_before > read_index) {
        uint64_t discarded = discard_before - read_index;
        read_index = discard_before;
        ring->phase = 0;
        ring->rebuffering = true;
        atomic_fetch_add_explicit(
            &ring->discarded_samples,
            discarded,
            memory_order_relaxed
        );
        atomic_store_explicit(
            &ring->read_index,
            read_index,
            memory_order_release
        );
    }
    XVFFixedPhase phase = ring->phase;
    consume_whole_phase(write_index, &read_index, &phase);
    uint64_t available = write_index - read_index;
    uint64_t resume_threshold = atomic_load_explicit(
        &ring->resume_threshold,
        memory_order_relaxed
    );
    if (phase_has_whole_sample(phase) ||
        (ring->rebuffering && available < resume_threshold)) {
        ring->phase = phase;
        ring->rebuffering = true;
        atomic_store_explicit(
            &ring->read_index,
            read_index,
            memory_order_release
        );
        return render_full_underrun(
            ring,
            left,
            right,
            output_frames
        );
    }
    ring->rebuffering = false;
    XVFFixedPhase step = fixed_resampling_step(resampling_step(ring));
    uint32_t rendered = 0;

    for (; rendered < output_frames; rendered++) {
        available = write_index - read_index;
        if (available < 2) {
            break;
        }
        float first = ring->samples[read_index & ring->mask];
        float second = ring->samples[(read_index + 1) & ring->mask];
        double fraction = (double)(uint64_t)phase / 0x1p64;
        float value = first + (second - first) * (float)fraction;
        left[rendered] = value;
        right[rendered] = value;
        phase = normalize_fractional_boundary(
            add_phase_saturating(phase, step)
        );
        consume_whole_phase(write_index, &read_index, &phase);
    }

    if (rendered < output_frames) {
        uint32_t missing = output_frames - rendered;
        memset(left + rendered, 0, missing * sizeof(float));
        memset(right + rendered, 0, missing * sizeof(float));
        atomic_fetch_add_explicit(
            &ring->underrun_frames,
            missing,
            memory_order_relaxed
        );
        atomic_fetch_add_explicit(
            &ring->underrun_callbacks,
            1,
            memory_order_relaxed
        );
        ring->rebuffering = true;
    } else if (phase_has_whole_sample(phase)) {
        ring->rebuffering = true;
    }

    ring->phase = phase;
    atomic_store_explicit(&ring->read_index, read_index, memory_order_release);
    atomic_fetch_add_explicit(
        &ring->rendered_frames,
        output_frames,
        memory_order_relaxed
    );
    if (atomic_load_explicit(&ring->muted, memory_order_relaxed)) {
        memset(left, 0, output_frames * sizeof(float));
        memset(right, 0, output_frames * sizeof(float));
    }
    return rendered;
}

void xvf_audio_ring_set_rate_adjustment(
    XVFAudioRing *ring,
    double adjustment
) {
    if (ring == NULL) {
        return;
    }
    if (!isfinite(adjustment)) {
        return;
    }
    if (adjustment < 0.999) {
        adjustment = 0.999;
    } else if (adjustment > 1.001) {
        adjustment = 1.001;
    }
    atomic_store_explicit(
        &ring->rate_adjustment_bits,
        double_to_bits(adjustment),
        memory_order_relaxed
    );
}

void xvf_audio_ring_set_muted(XVFAudioRing *ring, bool muted) {
    if (ring == NULL) {
        return;
    }
    atomic_store_explicit(&ring->muted, muted, memory_order_release);
}

void xvf_audio_ring_set_resume_threshold(
    XVFAudioRing *ring,
    uint32_t samples
) {
    if (ring == NULL) {
        return;
    }
    uint64_t threshold = samples;
    if (threshold < 1) {
        threshold = 1;
    } else if (threshold > ring->capacity - 1) {
        threshold = ring->capacity - 1;
    }
    atomic_store_explicit(
        &ring->resume_threshold,
        threshold,
        memory_order_relaxed
    );
}

void xvf_audio_ring_request_trim_to_level(
    XVFAudioRing *ring,
    uint32_t target_samples
) {
    if (ring == NULL) {
        return;
    }
    uint64_t target = target_samples;
    if (target >= ring->capacity) {
        target = ring->capacity - 1;
    }
    uint64_t read_index = atomic_load_explicit(
        &ring->read_index,
        memory_order_acquire
    );
    uint64_t write_index = atomic_load_explicit(
        &ring->write_index,
        memory_order_acquire
    );
    if (read_index > write_index) {
        return;
    }
    uint64_t level = write_index - read_index;
    if (level > ring->capacity) {
        return;
    }
    if (level <= target) {
        return;
    }
    atomic_store_max(&ring->discard_before_index, write_index - target);
}

void xvf_audio_ring_reset(XVFAudioRing *ring) {
    if (ring == NULL) {
        return;
    }
    uint64_t write_index = atomic_load_explicit(
        &ring->write_index,
        memory_order_acquire
    );
    atomic_store_max(&ring->discard_before_index, write_index);
}

XVFAudioRingStats xvf_audio_ring_get_stats(const XVFAudioRing *ring) {
    XVFAudioRingStats stats = {0};
    if (ring == NULL) {
        return stats;
    }
    uint64_t read_index = atomic_load_explicit(
        &ring->read_index,
        memory_order_acquire
    );
    uint64_t write_index = atomic_load_explicit(
        &ring->write_index,
        memory_order_acquire
    );
    if (read_index > write_index ||
        write_index - read_index > ring->capacity) {
        // Preserve the impossible state for observers instead of presenting a
        // corrupt snapshot as an ordinary empty or full ring.
        stats.level_samples = UINT64_MAX;
    } else {
        stats.level_samples = write_index - read_index;
    }
    stats.capacity_samples = ring->capacity;
    stats.written_samples = atomic_load_explicit(
        &ring->written_samples,
        memory_order_relaxed
    );
    stats.rendered_frames = atomic_load_explicit(
        &ring->rendered_frames,
        memory_order_relaxed
    );
    stats.last_render_host_time = atomic_load_explicit(
        &ring->last_render_host_time,
        memory_order_relaxed
    );
    stats.underrun_frames = atomic_load_explicit(
        &ring->underrun_frames,
        memory_order_relaxed
    );
    stats.underrun_callbacks = atomic_load_explicit(
        &ring->underrun_callbacks,
        memory_order_relaxed
    );
    stats.overrun_samples = atomic_load_explicit(
        &ring->overrun_samples,
        memory_order_relaxed
    );
    stats.discarded_samples = atomic_load_explicit(
        &ring->discarded_samples,
        memory_order_relaxed
    );
    stats.rate_adjustment = bits_to_double(atomic_load_explicit(
        &ring->rate_adjustment_bits,
        memory_order_relaxed
    ));
    if (!isfinite(stats.rate_adjustment)) {
        stats.rate_adjustment = 1.0;
    }
    stats.muted = atomic_load_explicit(&ring->muted, memory_order_acquire);
    return stats;
}

XVFRTSignalMeter *xvf_rt_signal_meter_create(double active_rms_threshold) {
    if (active_rms_threshold < 0) {
        return NULL;
    }
    XVFRTSignalMeter *meter = calloc(1, sizeof(XVFRTSignalMeter));
    if (meter == NULL) {
        return NULL;
    }
    meter->active_rms_threshold = active_rms_threshold;
    atomic_init(&meter->callback_count, 0);
    atomic_init(&meter->last_callback_host_time, 0);
    atomic_init(&meter->last_active_host_time, 0);
    atomic_init(&meter->queue_error_status, 0);
    atomic_init(&meter->rms_bits, double_to_bits(0));
    atomic_init(&meter->peak_bits, double_to_bits(0));
    atomic_init(&meter->zero_fraction_bits, double_to_bits(1));
    return meter;
}

void xvf_rt_signal_meter_destroy(XVFRTSignalMeter *meter) {
    free(meter);
}

void xvf_rt_signal_meter_process_f32(
    XVFRTSignalMeter *meter,
    const float *samples,
    size_t sample_count
) {
    if (meter == NULL || samples == NULL || sample_count == 0) {
        return;
    }
    double sum_squares = 0;
    double peak = 0;
    size_t zero_count = 0;
    for (size_t index = 0; index < sample_count; index++) {
        double value = samples[index];
        double absolute = fabs(value);
        sum_squares += value * value;
        if (absolute > peak) {
            peak = absolute;
        }
        if (value == 0) {
            zero_count++;
        }
    }
    double rms = sqrt(sum_squares / (double)sample_count);
    uint64_t now = mach_continuous_time();
    atomic_store_explicit(
        &meter->rms_bits,
        double_to_bits(rms),
        memory_order_relaxed
    );
    atomic_store_explicit(
        &meter->peak_bits,
        double_to_bits(peak),
        memory_order_relaxed
    );
    atomic_store_explicit(
        &meter->zero_fraction_bits,
        double_to_bits((double)zero_count / (double)sample_count),
        memory_order_relaxed
    );
    atomic_store_explicit(
        &meter->last_callback_host_time,
        now,
        memory_order_release
    );
    if (rms >= meter->active_rms_threshold) {
        atomic_store_explicit(
            &meter->last_active_host_time,
            now,
            memory_order_release
        );
    }
    atomic_fetch_add_explicit(
        &meter->callback_count,
        1,
        memory_order_relaxed
    );
}

void xvf_rt_signal_meter_record_queue_error(
    XVFRTSignalMeter *meter,
    int32_t status
) {
    if (meter == NULL || status == 0) {
        return;
    }
    atomic_store_explicit(
        &meter->queue_error_status,
        status,
        memory_order_release
    );
}

XVFRTSignalMeterStats xvf_rt_signal_meter_get_stats(
    const XVFRTSignalMeter *meter
) {
    XVFRTSignalMeterStats stats = {0};
    if (meter == NULL) {
        return stats;
    }
    stats.callback_count = atomic_load_explicit(
        &meter->callback_count,
        memory_order_relaxed
    );
    stats.last_callback_host_time = atomic_load_explicit(
        &meter->last_callback_host_time,
        memory_order_acquire
    );
    stats.last_active_host_time = atomic_load_explicit(
        &meter->last_active_host_time,
        memory_order_acquire
    );
    stats.queue_error_status = atomic_load_explicit(
        &meter->queue_error_status,
        memory_order_acquire
    );
    stats.rms = bits_to_double(atomic_load_explicit(
        &meter->rms_bits,
        memory_order_relaxed
    ));
    stats.peak = bits_to_double(atomic_load_explicit(
        &meter->peak_bits,
        memory_order_relaxed
    ));
    stats.zero_fraction = bits_to_double(atomic_load_explicit(
        &meter->zero_fraction_bits,
        memory_order_relaxed
    ));
    return stats;
}

void xvf_rt_signal_meter_reset(XVFRTSignalMeter *meter) {
    if (meter == NULL) {
        return;
    }
    atomic_store_explicit(&meter->callback_count, 0, memory_order_relaxed);
    atomic_store_explicit(
        &meter->last_callback_host_time,
        0,
        memory_order_relaxed
    );
    atomic_store_explicit(
        &meter->last_active_host_time,
        0,
        memory_order_relaxed
    );
    atomic_store_explicit(
        &meter->queue_error_status,
        0,
        memory_order_relaxed
    );
    atomic_store_explicit(
        &meter->rms_bits,
        double_to_bits(0),
        memory_order_relaxed
    );
    atomic_store_explicit(
        &meter->peak_bits,
        double_to_bits(0),
        memory_order_relaxed
    );
    atomic_store_explicit(
        &meter->zero_fraction_bits,
        double_to_bits(1),
        memory_order_relaxed
    );
}
