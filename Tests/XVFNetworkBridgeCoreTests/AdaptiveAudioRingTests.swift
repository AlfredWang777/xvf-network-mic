import Foundation
import Testing
import CXVFAudioRing
@testable import XVFNetworkBridgeCore

@Suite("real-time adaptive audio ring")
struct AdaptiveAudioRingTests {
    @Test("AEC capture mixes stereo before 16 kHz resampling")
    func referenceStereoMix() {
        let ring = xvf_audio_ring_create(8, 16_000, 16_000)!
        defer { xvf_audio_ring_destroy(ring) }
        var leftInput: [Float] = [1, 0.5, -1]
        var rightInput: [Float] = [-1, 0.5, 1]
        #expect(
            xvf_audio_ring_write_f32_stereo_mix(
                ring,
                &leftInput,
                &rightInput,
                leftInput.count
            ) == 3
        )
        var left = [Float](repeating: 1, count: 2)
        var right = [Float](repeating: 1, count: 2)
        #expect(xvf_audio_ring_render_stereo(ring, &left, &right, 2) == 2)
        #expect(left == [0, 0.5])
        #expect(left == right)
    }

    @Test("PCM16LE becomes identical stereo float without allocation in renderer")
    func convertsPCM16ToStereo() throws {
        let ring = try XVFAdaptiveAudioRing(
            capacitySamples: 8,
            inputSampleRate: 16_000,
            outputSampleRate: 16_000
        )
        let payload = pcm16le([0, 16_384, -16_384, 32_767])
        #expect(ring.writePCM16LE(payload) == 4)
        var left = [Float](repeating: 0, count: 3)
        var right = [Float](repeating: 0, count: 3)
        let rendered = left.withUnsafeMutableBufferPointer { leftBuffer in
            right.withUnsafeMutableBufferPointer { rightBuffer in
                ring.renderStereo(
                    left: leftBuffer.baseAddress!,
                    right: rightBuffer.baseAddress!,
                    frames: 3
                )
            }
        }

        #expect(rendered == 3)
        #expect(abs(left[0]) < 0.000_001)
        #expect(abs(left[1] - 0.5) < 0.000_001)
        #expect(abs(left[2] + 0.5) < 0.000_001)
        #expect(left == right)
    }

    @Test("underrun fills silence and overrun rejects newest write")
    func reportsUnderrunAndOverrun() throws {
        let ring = try XVFAdaptiveAudioRing(
            capacitySamples: 8,
            inputSampleRate: 16_000,
            outputSampleRate: 16_000
        )
        #expect(ring.writePCM16LE(pcm16le([1, 2])) == 2)
        var left = [Float](repeating: 1, count: 4)
        var right = [Float](repeating: 1, count: 4)
        _ = left.withUnsafeMutableBufferPointer { leftBuffer in
            right.withUnsafeMutableBufferPointer { rightBuffer in
                ring.renderStereo(
                    left: leftBuffer.baseAddress!,
                    right: rightBuffer.baseAddress!,
                    frames: 4
                )
            }
        }
        #expect(left[1...] == [0, 0, 0])
        #expect(right[1...] == [0, 0, 0])
        #expect(ring.snapshot().underrunFrames == 3)
        #expect(ring.snapshot().underrunCallbacks == 1)

        #expect(ring.writeSilence(samples: 8) == 0)
        #expect(ring.snapshot().overrunSamples == 8)
    }

    @Test("adaptive rate is bounded to one thousand ppm")
    func clampsRateAdjustment() throws {
        let ring = try XVFAdaptiveAudioRing(
            capacitySamples: 8,
            outputSampleRate: 48_000
        )
        ring.setRateAdjustment(2)
        #expect(abs(ring.snapshot().rateAdjustment - 1.001) < 0.000_000_1)
        ring.setRateAdjustment(0)
        #expect(abs(ring.snapshot().rateAdjustment - 0.999) < 0.000_000_1)

        for invalid in [Double.nan, .infinity, -.infinity] {
            ring.setRateAdjustment(invalid)
            #expect(
                abs(ring.snapshot().rateAdjustment - 0.999) < 0.000_000_1
            )
        }
    }

    @Test("non-finite rates are rejected and extreme finite rates do not spin")
    func validatesSampleRates() throws {
        for invalid in [0.0, -1.0, .nan, .infinity, -.infinity] {
            #expect(throws: XVFAudioRingError.self) {
                _ = try XVFAdaptiveAudioRing(
                    capacitySamples: 8,
                    inputSampleRate: invalid,
                    outputSampleRate: 48_000
                )
            }
            #expect(throws: XVFAudioRingError.self) {
                _ = try XVFAdaptiveAudioRing(
                    capacitySamples: 8,
                    inputSampleRate: 16_000,
                    outputSampleRate: invalid
                )
            }
        }

        let downsampling = try XVFAdaptiveAudioRing(
            capacitySamples: 8,
            inputSampleRate: .greatestFiniteMagnitude,
            outputSampleRate: .leastNonzeroMagnitude
        )
        #expect(downsampling.writePCM16LE(pcm16le([1_000, 2_000])) == 2)
        let downsampled = render(downsampling, frames: 2)
        #expect(downsampled.count == 1)
        #expect(downsampling.snapshot().levelSamples <= 8)

        let upsampling = try XVFAdaptiveAudioRing(
            capacitySamples: 8,
            inputSampleRate: .leastNonzeroMagnitude,
            outputSampleRate: .greatestFiniteMagnitude
        )
        #expect(upsampling.writePCM16LE(pcm16le([1_000, 2_000])) == 2)
        #expect(render(upsampling, frames: 2).count == 2)
        #expect(upsampling.snapshot().levelSamples <= 8)
    }

    @Test("16 kHz to 48 kHz preserves duration, pitch, and sample order")
    func upsamplesWithExpectedTiming() throws {
        let ring = try XVFAdaptiveAudioRing(
            capacitySamples: 16,
            inputSampleRate: 16_000,
            outputSampleRate: 48_000
        )
        #expect(
            ring.writePCM16LE(pcm16le([0, 12_000, 0, -12_000, 0])) == 5
        )

        let result = render(ring, frames: 16)
        let expected: [Int] = [
            0, 4_000, 8_000,
            12_000, 8_000, 4_000,
            0, -4_000, -8_000,
            -12_000, -8_000, -4_000,
        ]

        #expect(result.count == 12)
        #expect(result.left == result.right)
        for (actual, sample) in zip(result.left.prefix(12), expected) {
            #expect(abs(actual - Float(sample) / 32_768) < 0.000_002)
        }
        #expect(result.left.suffix(4).allSatisfy { $0 == 0 })
        #expect(ring.snapshot().levelSamples == 1)
    }

    @Test("44.1 and 48 kHz conversion preserves one-second timing")
    func fractionalSampleRateTiming() throws {
        let conversions: [(input: Int, output: Int)] = [
            (44_100, 48_000),
            (48_000, 44_100),
        ]

        for conversion in conversions {
            let ring = try XVFAdaptiveAudioRing(
                capacitySamples: 65_536,
                inputSampleRate: Double(conversion.input),
                outputSampleRate: Double(conversion.output)
            )
            #expect(
                ring.writeSilence(samples: conversion.input + 1)
                    == conversion.input + 1
            )

            let rendered = renderUntilUnderrun(ring, chunkFrames: 257)
            #expect(rendered == UInt64(conversion.output))
            #expect(ring.snapshot().levelSamples == 1)
        }
    }

    @Test("rate adjustment changes one-second sample timing by bounded ppm")
    func rateAdjustmentTiming() throws {
        let cases: [(adjustment: Double, frames: UInt32)] = [
            (0.999, 48_049),
            (1.000, 48_000),
            (1.001, 47_953),
        ]

        for value in cases {
            let ring = try XVFAdaptiveAudioRing(
                capacitySamples: 65_536,
                inputSampleRate: 48_000,
                outputSampleRate: 48_000
            )
            ring.setRateAdjustment(value.adjustment)
            #expect(ring.writeSilence(samples: 48_001) == 48_001)

            let rendered = renderUntilUnderrun(ring, chunkFrames: 257)
            #expect(rendered == UInt64(value.frames))
            #expect(ring.snapshot().levelSamples == 1)
        }
    }

    @Test("downsampling carries skipped input across short producer writes")
    func downsamplesWithoutAdvancingPastWriter() throws {
        let ring = try XVFAdaptiveAudioRing(
            capacitySamples: 8,
            inputSampleRate: 48_000,
            outputSampleRate: 16_000
        )
        var output: [Float] = []

        #expect(ring.writePCM16LE(pcm16le([1_000, 2_000])) == 2)
        output.append(render(ring, frames: 1).left[0])
        #expect(ring.snapshot().levelSamples == 0)

        #expect(
            ring.writePCM16LE(pcm16le([3_000, 4_000, 5_000, 6_000])) == 4
        )
        output.append(render(ring, frames: 1).left[0])
        #expect(ring.snapshot().levelSamples == 0)

        #expect(
            ring.writePCM16LE(pcm16le([7_000, 8_000, 9_000, 10_000])) == 4
        )
        output.append(render(ring, frames: 1).left[0])

        for (actual, sample) in zip(output, [1_000, 4_000, 7_000]) {
            #expect(abs(actual - Float(sample) / 32_768) < 0.000_001)
        }
        let snapshot = ring.snapshot()
        #expect(snapshot.levelSamples == 1)
        #expect(snapshot.levelSamples <= snapshot.capacitySamples)
    }

    @Test("after underrun it waits for the configured live prebuffer")
    func rebufferThreshold() throws {
        let ring = try XVFAdaptiveAudioRing(
            capacitySamples: 8,
            inputSampleRate: 16_000,
            outputSampleRate: 16_000
        )
        ring.setResumeThreshold(samples: 4)
        #expect(ring.writePCM16LE(pcm16le([1_000, 2_000])) == 2)
        var left = [Float](repeating: 1, count: 2)
        var right = [Float](repeating: 1, count: 2)
        let first = left.withUnsafeMutableBufferPointer { leftBuffer in
            right.withUnsafeMutableBufferPointer { rightBuffer in
                ring.renderStereo(
                    left: leftBuffer.baseAddress!,
                    right: rightBuffer.baseAddress!,
                    frames: 2
                )
            }
        }
        #expect(first == 0)
        #expect(left == [0, 0])

        #expect(ring.writePCM16LE(pcm16le([3_000, 4_000])) == 2)
        let second = left.withUnsafeMutableBufferPointer { leftBuffer in
            right.withUnsafeMutableBufferPointer { rightBuffer in
                ring.renderStereo(
                    left: leftBuffer.baseAddress!,
                    right: rightBuffer.baseAddress!,
                    frames: 2
                )
            }
        }
        #expect(second == 2)
        #expect(left == right)
        #expect(left[0] > 0)
    }

    @Test("producer requests a real-time-safe trim to the newest latency")
    func trimsOldestSamplesAtRenderBoundary() throws {
        let ring = try XVFAdaptiveAudioRing(
            capacitySamples: 16,
            inputSampleRate: 16_000,
            outputSampleRate: 16_000
        )
        let stale: [Int16] = [
            -8_000, -7_000, -6_000, -5_000,
            -4_000, -3_000, -2_000, -1_000,
        ]
        let live: [Int16] = [1_000, 3_000, 5_000]
        #expect(ring.writePCM16LE(pcm16le(stale)) == stale.count)
        ring.requestTrim(toLevel: 3)
        #expect(ring.writePCM16LE(pcm16le(live)) == live.count)
        #expect(ring.snapshot().levelSamples == 11)

        let result = render(ring, frames: 5)
        let expected: [Int16] = [-3_000, -2_000, -1_000, 1_000, 3_000]
        #expect(result.count == 5)
        #expect(result.left == result.right)
        for (actual, sample) in zip(result.left, expected) {
            #expect(abs(actual - Float(sample) / 32_768) < 0.000_001)
        }
        let snapshot = ring.snapshot()
        #expect(snapshot.discardedSamples == 5)
        #expect(snapshot.levelSamples == 1)
    }

    @Test("reset discards existing samples but preserves later writes")
    func resetsAtRequestBoundary() throws {
        let ring = try XVFAdaptiveAudioRing(
            capacitySamples: 16,
            inputSampleRate: 16_000,
            outputSampleRate: 16_000
        )
        let stale: [Int16] = [-9_000, -7_000, -5_000, -3_000]
        let live: [Int16] = [1_000, 4_000, 7_000, 10_000]
        #expect(ring.writePCM16LE(pcm16le(stale)) == stale.count)
        ring.reset()
        #expect(ring.writePCM16LE(pcm16le(live)) == live.count)
        #expect(ring.snapshot().levelSamples == 8)

        let result = render(ring, frames: 3)
        #expect(result.count == 3)
        #expect(result.left == result.right)
        for (actual, sample) in zip(result.left, live.prefix(3)) {
            #expect(abs(actual - Float(sample) / 32_768) < 0.000_001)
        }
        let snapshot = ring.snapshot()
        #expect(snapshot.discardedSamples == 4)
        #expect(snapshot.levelSamples == 1)
    }

    @Test("concurrent reset and trim expose a bounded level or invalid sentinel")
    func concurrentDiscardStress() async throws {
        let ring = try XVFAdaptiveAudioRing(
            capacitySamples: 64,
            inputSampleRate: 16_000,
            outputSampleRate: 16_000
        )
        let payload = pcm16le(Array(1...16).map(Int16.init))

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for iteration in 0..<20_000 {
                    _ = ring.writePCM16LE(payload)
                    if iteration.isMultiple(of: 2) {
                        ring.reset()
                    } else {
                        ring.requestTrim(toLevel: 8)
                    }
                    if iteration.isMultiple(of: 64) {
                        await Task.yield()
                    }
                }
            }
            group.addTask {
                var left = [Float](repeating: 0, count: 8)
                var right = [Float](repeating: 0, count: 8)
                for iteration in 0..<20_000 {
                    _ = left.withUnsafeMutableBufferPointer { leftBuffer in
                        right.withUnsafeMutableBufferPointer { rightBuffer in
                            ring.renderStereo(
                                left: leftBuffer.baseAddress!,
                                right: rightBuffer.baseAddress!,
                                frames: 8
                            )
                        }
                    }
                    let snapshot = ring.snapshot()
                    #expect(
                        snapshot.levelSamples <= snapshot.capacitySamples ||
                            snapshot.levelSamples == UInt64.max
                    )
                    #expect(left.allSatisfy { $0.isFinite })
                    #expect(left == right)
                    if iteration.isMultiple(of: 64) {
                        await Task.yield()
                    }
                }
            }
            await group.waitForAll()
        }

        let snapshot = ring.snapshot()
        #expect(
            snapshot.levelSamples <= snapshot.capacitySamples ||
                snapshot.levelSamples == UInt64.max
        )
    }

    @Test("mute drains live audio while rendering digital silence")
    func mutePreservesTimingWithoutLeakingAudio() throws {
        let ring = try XVFAdaptiveAudioRing(
            capacitySamples: 16,
            inputSampleRate: 16_000,
            outputSampleRate: 16_000
        )
        ring.setMuted(true)
        #expect(
            ring.writePCM16LE(
                pcm16le([1_000, 2_000, 3_000, 4_000, 5_000])
            ) == 5
        )
        var left = [Float](repeating: 1, count: 2)
        var right = [Float](repeating: 1, count: 2)
        let mutedRendered = left.withUnsafeMutableBufferPointer { leftBuffer in
            right.withUnsafeMutableBufferPointer { rightBuffer in
                ring.renderStereo(
                    left: leftBuffer.baseAddress!,
                    right: rightBuffer.baseAddress!,
                    frames: 2
                )
            }
        }
        #expect(mutedRendered == 2)
        #expect(left == [0, 0])
        #expect(right == [0, 0])
        #expect(ring.snapshot().muted)
        #expect(ring.snapshot().levelSamples < 5)

        ring.setMuted(false)
        let liveRendered = left.withUnsafeMutableBufferPointer { leftBuffer in
            right.withUnsafeMutableBufferPointer { rightBuffer in
                ring.renderStereo(
                    left: leftBuffer.baseAddress!,
                    right: rightBuffer.baseAddress!,
                    frames: 2
                )
            }
        }
        #expect(liveRendered > 0)
        #expect(left.contains { abs($0) > 0.000_001 })
        #expect(left == right)
        #expect(!ring.snapshot().muted)
    }
}

private func render(
    _ ring: XVFAdaptiveAudioRing,
    frames: Int
) -> (count: UInt32, left: [Float], right: [Float]) {
    var left = [Float](repeating: 1, count: frames)
    var right = [Float](repeating: 1, count: frames)
    let count = left.withUnsafeMutableBufferPointer { leftBuffer in
        right.withUnsafeMutableBufferPointer { rightBuffer in
            ring.renderStereo(
                left: leftBuffer.baseAddress!,
                right: rightBuffer.baseAddress!,
                frames: UInt32(frames)
            )
        }
    }
    return (count, left, right)
}

private func renderUntilUnderrun(
    _ ring: XVFAdaptiveAudioRing,
    chunkFrames: Int
) -> UInt64 {
    var renderedFrames: UInt64 = 0
    while true {
        let rendered = render(ring, frames: chunkFrames).count
        renderedFrames += UInt64(rendered)
        if rendered < UInt32(chunkFrames) {
            return renderedFrames
        }
    }
}

private func pcm16le(_ samples: [Int16]) -> Data {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(samples.count * 2)
    for sample in samples {
        let raw = UInt16(bitPattern: sample)
        bytes.append(UInt8(truncatingIfNeeded: raw))
        bytes.append(UInt8(truncatingIfNeeded: raw >> 8))
    }
    return Data(bytes)
}
