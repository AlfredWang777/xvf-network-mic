import CXVFAudioRing
import Foundation

public struct XVFAudioRingSnapshot: Sendable, Codable, Equatable {
    public let levelSamples: UInt64
    public let capacitySamples: UInt64
    public let writtenSamples: UInt64
    public let renderedFrames: UInt64
    public let lastRenderUptime: TimeInterval?
    public let underrunFrames: UInt64
    public let underrunCallbacks: UInt64
    public let overrunSamples: UInt64
    public let discardedSamples: UInt64
    public let rateAdjustment: Double
    public let muted: Bool

    public init(
        levelSamples: UInt64,
        capacitySamples: UInt64,
        writtenSamples: UInt64,
        renderedFrames: UInt64,
        lastRenderUptime: TimeInterval? = nil,
        underrunFrames: UInt64,
        underrunCallbacks: UInt64,
        overrunSamples: UInt64,
        discardedSamples: UInt64,
        rateAdjustment: Double,
        muted: Bool = false
    ) {
        self.levelSamples = levelSamples
        self.capacitySamples = capacitySamples
        self.writtenSamples = writtenSamples
        self.renderedFrames = renderedFrames
        self.lastRenderUptime = lastRenderUptime
        self.underrunFrames = underrunFrames
        self.underrunCallbacks = underrunCallbacks
        self.overrunSamples = overrunSamples
        self.discardedSamples = discardedSamples
        self.rateAdjustment = rateAdjustment
        self.muted = muted
    }
}

public enum XVFAudioRingError: Error, LocalizedError {
    case cannotAllocate

    public var errorDescription: String? {
        "无法分配实时音频环形缓冲"
    }
}

public final class XVFAdaptiveAudioRing: @unchecked Sendable {
    private let pointer: OpaquePointer

    public init(
        capacitySamples: UInt32 = 65_536,
        inputSampleRate: Double = 16_000,
        outputSampleRate: Double
    ) throws {
        guard let pointer = xvf_audio_ring_create(
            capacitySamples,
            inputSampleRate,
            outputSampleRate
        ) else {
            throw XVFAudioRingError.cannotAllocate
        }
        self.pointer = pointer
    }

    deinit {
        xvf_audio_ring_destroy(pointer)
    }

    @discardableResult
    public func writePCM16LE(_ payload: Data) -> Int {
        guard payload.count.isMultiple(of: 2) else { return 0 }
        return payload.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.bindMemory(to: UInt8.self).baseAddress else {
                return 0
            }
            return Int(
                xvf_audio_ring_write_pcm16le(
                    pointer,
                    baseAddress,
                    payload.count / 2
                )
            )
        }
    }

    @discardableResult
    public func writeSilence(samples: Int) -> Int {
        Int(xvf_audio_ring_write_silence(pointer, samples))
    }

    @discardableResult
    public func renderStereo(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frames: UInt32
    ) -> UInt32 {
        xvf_audio_ring_render_stereo(pointer, left, right, frames)
    }

    public func setRateAdjustment(_ adjustment: Double) {
        xvf_audio_ring_set_rate_adjustment(pointer, adjustment)
    }

    public func setMuted(_ muted: Bool) {
        xvf_audio_ring_set_muted(pointer, muted)
    }

    public func setResumeThreshold(samples: UInt32) {
        xvf_audio_ring_set_resume_threshold(pointer, samples)
    }

    public func requestTrim(toLevel samples: UInt32) {
        xvf_audio_ring_request_trim_to_level(pointer, samples)
    }

    public func reset() {
        xvf_audio_ring_reset(pointer)
    }

    public func snapshot() -> XVFAudioRingSnapshot {
        let stats = xvf_audio_ring_get_stats(pointer)
        return XVFAudioRingSnapshot(
            levelSamples: stats.level_samples,
            capacitySamples: stats.capacity_samples,
            writtenSamples: stats.written_samples,
            renderedFrames: stats.rendered_frames,
            lastRenderUptime: stats.last_render_host_time == 0
                ? nil
                : xvf_host_time_to_seconds(stats.last_render_host_time),
            underrunFrames: stats.underrun_frames,
            underrunCallbacks: stats.underrun_callbacks,
            overrunSamples: stats.overrun_samples,
            discardedSamples: stats.discarded_samples,
            rateAdjustment: stats.rate_adjustment,
            muted: stats.muted
        )
    }
}
