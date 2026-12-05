import Foundation
import Testing
import XVFCanonicalProtocol
import XVFNetworkBridgeCore
@testable import XVFNetworkClientKit

@Suite("XVF bridge runtime lifecycle")
struct BridgeRuntimeLifecycleTests {
    @Test("failed renderer start waits for policy-driven rebuild")
    func failedStartIsLatched() throws {
        let renderer = RendererSpy(failStart: true)
        let runtime = try makeRuntime(renderer: renderer)
        runtime.start(metricsInterval: 60)
        defer { runtime.stop() }

        for sequence in 0..<50 {
            runtime.ingest(
                datagram: try packet(sequence: UInt32(sequence)),
                sender: "before-stop"
            )
        }
        let failed = runtime.healthObservation()

        #expect(renderer.startCount == 1)
        #expect(failed.failure != nil)
        #expect(!failed.render.engineRunning)

        try runtime.rebuildOutputGraph()
        let recovered = runtime.healthObservation()
        #expect(renderer.startCount == 1)
        #expect(renderer.rebuildCount == 1)
        #expect(recovered.failure == nil)
        #expect(recovered.render.engineRunning)
    }

    @Test("route loss stops output and a successful graph rebuild recovers it")
    func routeLossStopsAndRecoversOutput() throws {
        let renderer = RendererSpy()
        let runtime = try makeRuntime(renderer: renderer)
        runtime.start(metricsInterval: 60)
        defer { runtime.stop() }

        runtime.ingest(
            datagram: try packet(sequence: 0),
            sender: "route-test"
        )
        let started = runtime.healthObservation()
        #expect(started.render.engineRunning)
        #expect(renderer.startCount == 1)

        renderer.setBoundToExpectedDevice(false)
        runtime.enforceOutputRouteSafetyNow()
        let stoppedForSafety = runtime.healthObservation()
        #expect(!stoppedForSafety.render.engineRunning)
        #expect(renderer.stopCount == 1)
        #expect(stoppedForSafety.failure?.contains("安全停止音频") == true)

        renderer.setBoundToExpectedDevice(true)
        try runtime.rebuildOutputGraph()
        let recovered = runtime.healthObservation()
        #expect(renderer.rebuildCount == 1)
        #expect(recovered.rendererRestarts == 1)
        #expect(recovered.rendererRestartFailures == 0)
        #expect(recovered.failure == nil)
        #expect(recovered.render.engineRunning)
    }

    @Test("a frame rejected by a saturated reset is retried without overwrite")
    func retriesFrameAfterSaturatedReset() throws {
        let ring = try XVFAdaptiveAudioRing(
            capacitySamples: 1_024,
            inputSampleRate: 16_000,
            outputSampleRate: 16_000
        )
        #expect(ring.writeSilence(samples: 1_024) == 1_024)
        let runtime = XVFBridgeRuntime(
            jitter: XVFJitterBuffer(
                configuration: .init(
                    prebufferPackets: 1,
                    reorderWindowPackets: 1
                )
            ),
            ring: ring,
            renderer: RendererSpy(),
            expectedSender: nil,
            targetSamples: 320,
            dryRun: false
        )
        runtime.start(metricsInterval: 60)
        defer { runtime.stop() }

        runtime.ingest(
            datagram: try packet(sequence: 0, sample: 1_000),
            sender: "reset-test"
        )
        let saturated = runtime.healthObservation()
        #expect(saturated.pendingRingFrames == 1)
        #expect(saturated.ringWriteFailures >= 1)
        #expect(runtime.finalMetrics().audio.overrunSamples >= 320)
        #expect(ring.snapshot().writtenSamples == 1_024)

        var resetLeft = [Float](repeating: 1, count: 1)
        var resetRight = [Float](repeating: 1, count: 1)
        let resetRendered = resetLeft.withUnsafeMutableBufferPointer { left in
            resetRight.withUnsafeMutableBufferPointer { right in
                ring.renderStereo(
                    left: left.baseAddress!,
                    right: right.baseAddress!,
                    frames: 1
                )
            }
        }
        #expect(resetRendered == 0)
        #expect(ring.snapshot().discardedSamples == 1_024)

        runtime.ingest(
            datagram: try packet(sequence: 1, sample: 2_000),
            sender: "reset-test"
        )
        let retried = runtime.healthObservation()
        #expect(retried.pendingRingFrames == 0)
        #expect(ring.snapshot().writtenSamples == 1_664)

        var left = [Float](repeating: 0, count: 639)
        var right = [Float](repeating: 0, count: 639)
        let rendered = left.withUnsafeMutableBufferPointer { leftBuffer in
            right.withUnsafeMutableBufferPointer { rightBuffer in
                ring.renderStereo(
                    left: leftBuffer.baseAddress!,
                    right: rightBuffer.baseAddress!,
                    frames: 639
                )
            }
        }
        #expect(rendered == 639)
        #expect(left == right)
        let firstValue = Float(1_000) / 32_768
        let secondValue = Float(2_000) / 32_768
        #expect(left.prefix(320).allSatisfy { abs($0 - firstValue) < 0.000_001 })
        #expect(left.suffix(319).allSatisfy { abs($0 - secondValue) < 0.000_001 })
    }

    @Test("stopped runtime rejects old-generation ingestion and rebuild")
    func stoppedRuntimeCannotRestart() throws {
        let renderer = RendererSpy()
        let runtime = try makeRuntime(renderer: renderer)
        runtime.start(metricsInterval: 60)
        runtime.ingest(
            datagram: try packet(sequence: 0),
            sender: "before-stop"
        )
        _ = runtime.healthObservation()
        #expect(renderer.startCount == 1)

        runtime.stop()
        for sequence in 1...50 {
            runtime.ingest(
                datagram: try packet(sequence: UInt32(sequence)),
                sender: "after-stop"
            )
        }

        let stopped = runtime.healthObservation()
        #expect(stopped.packet.senderAddress == "before-stop")
        #expect(!stopped.render.engineRunning)
        #expect(renderer.startCount == 1)
        #expect(throws: XVFBridgeRuntimeError.self) {
            try runtime.rebuildOutputGraph()
        }
    }

    private func makeRuntime(
        renderer: RendererSpy
    ) throws -> XVFBridgeRuntime {
        XVFBridgeRuntime(
            jitter: XVFJitterBuffer(
                configuration: XVFJitterBufferConfiguration(
                    prebufferPackets: 1,
                    reorderWindowPackets: 1
                )
            ),
            ring: try XVFAdaptiveAudioRing(outputSampleRate: 48_000),
            renderer: renderer,
            expectedSender: nil,
            targetSamples: 0,
            dryRun: false
        )
    }

    private func packet(
        sequence: UInt32,
        bootID: UInt32 = 0x1122_3344,
        sample: Int16 = 0
    ) throws -> Data {
        try XVFUDPCodec.encodeFixture(
            XVFUDPPacket(
                flags: sequence == 0 ? [.streamStart] : [],
                deviceID: 0x0000_5e00_5301,
                bootID: bootID,
                sequence: sequence,
                firstSampleIndex:
                    UInt64(sequence) * UInt64(XVFUDPv1.samplesPerPacket),
                payload: payload(sample: sample)
            )
        )
    }

    private func payload(sample: Int16) -> Data {
        let raw = UInt16(bitPattern: sample)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(XVFUDPv1.payloadBytes)
        for _ in 0..<XVFUDPv1.samplesPerPacket {
            bytes.append(UInt8(truncatingIfNeeded: raw))
            bytes.append(UInt8(truncatingIfNeeded: raw >> 8))
        }
        return Data(bytes)
    }
}

private final class RendererSpy: XVFAudioRenderer, @unchecked Sendable {
    private enum Failure: Error {
        case start
    }

    private let lock = NSLock()
    private let failStart: Bool
    private var starts = 0
    private var stops = 0
    private var rebuilds = 0
    private var running = false
    private var boundToExpectedDevice = true

    init(failStart: Bool = false) {
        self.failStart = failStart
    }

    var startCount: Int {
        lock.withLock { starts }
    }

    var rebuildCount: Int {
        lock.withLock { rebuilds }
    }

    var stopCount: Int {
        lock.withLock { stops }
    }

    var isRunning: Bool {
        lock.withLock { running }
    }

    var isBoundToExpectedDevice: Bool {
        lock.withLock { boundToExpectedDevice }
    }

    func setBoundToExpectedDevice(_ bound: Bool) {
        lock.withLock {
            boundToExpectedDevice = bound
        }
    }

    func start() throws {
        lock.lock()
        starts += 1
        if failStart {
            lock.unlock()
            throw Failure.start
        }
        running = true
        lock.unlock()
    }

    func stop() {
        lock.withLock {
            stops += 1
            running = false
        }
    }

    func rebuild() throws {
        lock.withLock {
            rebuilds += 1
            running = true
        }
    }
}

private extension NSLock {
    func withLock<T>(_ operation: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try operation()
    }
}
