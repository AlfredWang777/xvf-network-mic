#ifndef CXVFAudioRing_h
#define CXVFAudioRing_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct XVFAudioRing XVFAudioRing;
typedef struct XVFRTSignalMeter XVFRTSignalMeter;

typedef struct {
    uint64_t level_samples;
    uint64_t capacity_samples;
    uint64_t written_samples;
    uint64_t rendered_frames;
    uint64_t last_render_host_time;
    uint64_t underrun_frames;
    uint64_t underrun_callbacks;
    uint64_t overrun_samples;
    uint64_t discarded_samples;
    double rate_adjustment;
    bool muted;
} XVFAudioRingStats;

typedef struct {
    uint64_t callback_count;
    uint64_t last_callback_host_time;
    uint64_t last_active_host_time;
    int32_t queue_error_status;
    double rms;
    double peak;
    double zero_fraction;
} XVFRTSignalMeterStats;

XVFAudioRing *xvf_audio_ring_create(
    uint32_t capacity_samples,
    double input_sample_rate,
    double output_sample_rate
);

void xvf_audio_ring_destroy(XVFAudioRing *ring);

size_t xvf_audio_ring_write_pcm16le(
    XVFAudioRing *ring,
    const uint8_t *bytes,
    size_t sample_count
);

size_t xvf_audio_ring_write_silence(
    XVFAudioRing *ring,
    size_t sample_count
);

size_t xvf_audio_ring_write_f32_stereo_mix(
    XVFAudioRing *ring,
    const float *left,
    const float *right,
    size_t sample_count
);

size_t xvf_audio_ring_write_f32_interleaved_mix(
    XVFAudioRing *ring,
    const float *samples,
    uint32_t channels,
    size_t frame_count
);

uint32_t xvf_audio_ring_render_stereo(
    XVFAudioRing *ring,
    float *left,
    float *right,
    uint32_t output_frames
);

void xvf_audio_ring_set_rate_adjustment(
    XVFAudioRing *ring,
    double adjustment
);

void xvf_audio_ring_set_muted(XVFAudioRing *ring, bool muted);

void xvf_audio_ring_set_resume_threshold(
    XVFAudioRing *ring,
    uint32_t samples
);

void xvf_audio_ring_request_trim_to_level(
    XVFAudioRing *ring,
    uint32_t target_samples
);

void xvf_audio_ring_reset(XVFAudioRing *ring);

XVFAudioRingStats xvf_audio_ring_get_stats(const XVFAudioRing *ring);

XVFRTSignalMeter *xvf_rt_signal_meter_create(double active_rms_threshold);

void xvf_rt_signal_meter_destroy(XVFRTSignalMeter *meter);

void xvf_rt_signal_meter_process_f32(
    XVFRTSignalMeter *meter,
    const float *samples,
    size_t sample_count
);

void xvf_rt_signal_meter_record_queue_error(
    XVFRTSignalMeter *meter,
    int32_t status
);

XVFRTSignalMeterStats xvf_rt_signal_meter_get_stats(
    const XVFRTSignalMeter *meter
);

void xvf_rt_signal_meter_reset(XVFRTSignalMeter *meter);

uint64_t xvf_monotonic_host_time(void);

double xvf_host_time_to_seconds(uint64_t host_time);

#ifdef __cplusplus
}
#endif

#endif
