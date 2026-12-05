import Foundation
import XVFCanonicalProtocol
import XVFNetworkBridgeCore

protocol XVFAudioRenderer: AnyObject {
    func start() throws
    func stop()
    func rebuild() throws
    var isRunning: Bool { get }
    var isBoundToExpectedDevice: Bool { get }
}

extension XVFCoreAudioOutput: XVFAudioRenderer {}

enum XVFBridgeRuntimeError: Error, LocalizedError {
    case stopped

    var errorDescription: String? {
        "音频运行时已经停止"
    }
}

struct XVFRuntimeHealthObservation: Sendable {
    let packet: XVFPacketHealth
    let sourceSignal: XVFSignalLevel
    let render: XVFRenderHealth
    let rendererRestarts: Int
    let rendererRestartFailures: Int
    let failure: String?
    let pendingRingFrames: Int
    let ringWriteFailures: Int

    init(
        packet: XVFPacketHealth,
        sourceSignal: XVFSignalLevel,
        render: XVFRenderHealth,
        rendererRestarts: Int,
        rendererRestartFailures: Int,
        failure: String?,
        pendingRingFrames: Int = 0,
        ringWriteFailures: Int = 0
    ) {
        self.packet = packet
        self.sourceSignal = sourceSignal
        self.render = render
        self.rendererRestarts = rendererRestarts
        self.rendererRestartFailures = rendererRestartFailures
        self.failure = failure
        self.pendingRingFrames = pendingRingFrames
        self.ringWriteFailures = ringWriteFailures
    }
}

final class XVFBridgeRuntime: @unchecked Sendable {
    private struct PendingRingFrame {
        let frame: XVFResolvedFrame
        var writtenSamples = 0

        var totalSamples: Int {
            switch frame.kind {
            case .audio:
                frame.payload.count / 2
            case .silence:
                XVFUDPv1.samplesPerPacket
            }
        }

        var remainingSamples: Int {
            max(0, totalSamples - writtenSamples)
        }

        mutating func write(to ring: XVFAdaptiveAudioRing) -> Int {
            let remaining = remainingSamples
            guard remaining > 0 else { return 0 }
            let written: Int
            switch frame.kind {
            case .audio:
                let byteOffset = writtenSamples * 2
                let payload = byteOffset == 0
                    ? frame.payload
                    : frame.payload.subdata(in: byteOffset..<frame.payload.count)
                written = ring.writePCM16LE(payload)
            case .silence:
                written = ring.writeSilence(samples: remaining)
            }
            let accepted = min(max(0, written), remaining)
            writtenSamples += accepted
            return accepted
        }
    }

    private let queue = DispatchQueue(
        label: "com.voicemem0.xvf-network-bridge.process",
        qos: .userInteractive
    )
    private let jitter: XVFJitterBuffer
    private let ring: XVFAdaptiveAudioRing
    private let renderer: (any XVFAudioRenderer)?
    private let expectedSender: String?
    private let targetSamples: UInt64
    private let dryRun: Bool
    /// 消费端暂停（render 停滞）期间 trim 放宽到的水位：半环 ≈ 2s @16 kHz
    /// （环容量 65 536 采样 = 4s）。停滞期只兜底到该线，恢复读取后先吐完
    /// 残留——尾音延迟到达但完整；超过该线才丢弃，防恢复后无界积压。
    private let stallBacklogSamples: UInt64 = 32_768
    /// render callback 正常节奏 10ms；超过该秒数视为停滞（消费者停读）。
    private let renderStallSeconds: TimeInterval = 0.5
    private let encoder: JSONEncoder
    private var tickTimer: DispatchSourceTimer?
    private var metricsTimer: DispatchSourceTimer?
    private var controlTimer: DispatchSourceTimer?
    private var outputSafetyTimer: DispatchSourceTimer?
    private var invalidDatagrams = 0
    private var unexpectedSenders = 0
    private var senderAddress: String?
    private var activeBootID: String?
    private var outputStarted = false
    private var outputFailure: String?
    private var dryLeft = [Float](repeating: 0, count: 480)
    private var dryRight = [Float](repeating: 0, count: 480)
    private var smoothedAdjustment = 1.0
    private var rendererRestarts = 0
    private var rendererRestartFailures = 0
    private var lastPacketUptime: TimeInterval?
    private var packetArrivalUptimes: [TimeInterval] = []
    private var sourceSignal = XVFSignalLevel()
    private var pendingRingFrames: [PendingRingFrame] = []
    private var pendingRingFrameIndex = 0
    private var ringWriteFailures = 0
    private var lifecycleGeneration: UInt64 = 0
    private var running = false
    private var stopped = false

    init(
        jitter: XVFJitterBuffer,
        ring: XVFAdaptiveAudioRing,
        renderer: (any XVFAudioRenderer)?,
        expectedSender: String?,
        targetSamples: UInt64,
        dryRun: Bool
    ) {
        self.jitter = jitter
        self.ring = ring
        self.renderer = renderer
        self.expectedSender = expectedSender
        self.targetSamples = targetSamples
        self.dryRun = dryRun
        encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
    }

    func start(metricsInterval: TimeInterval) {
        queue.async { [self] in
            guard !running, !stopped else { return }
            running = true
            lifecycleGeneration &+= 1
            let generation = lifecycleGeneration

            let tick = DispatchSource.makeTimerSource(queue: queue)
            tick.schedule(
                deadline: .now() + .milliseconds(10),
                repeating: .milliseconds(10),
                leeway: .milliseconds(1)
            )
            tick.setEventHandler { [weak self] in
                self?.tick(generation: generation)
            }
            tickTimer = tick
            tick.resume()

            let control = DispatchSource.makeTimerSource(queue: queue)
            control.schedule(
                deadline: .now() + .seconds(1),
                repeating: .seconds(1),
                leeway: .milliseconds(50)
            )
            control.setEventHandler { [weak self] in
                self?.updateDriftController(generation: generation)
            }
            controlTimer = control
            control.resume()

            let safety = DispatchSource.makeTimerSource(queue: queue)
            safety.schedule(
                deadline: .now() + .milliseconds(100),
                repeating: .milliseconds(100),
                leeway: .milliseconds(10)
            )
            safety.setEventHandler { [weak self] in
                self?.enforceOutputRouteSafety(generation: generation)
            }
            outputSafetyTimer = safety
            safety.resume()

            let metrics = DispatchSource.makeTimerSource(queue: queue)
            metrics.schedule(
                deadline: .now() + metricsInterval,
                repeating: metricsInterval,
                leeway: .milliseconds(100)
            )
            metrics.setEventHandler { [weak self] in
                guard let self,
                      self.isActive(generation: generation) else {
                    return
                }
                self.emitMetrics()
            }
            metricsTimer = metrics
            metrics.resume()
        }
    }

    func ingest(datagram: Data, sender: String) {
        queue.async { [self] in
            guard running, !stopped else { return }
            if let expectedSender, sender != expectedSender {
                unexpectedSenders += 1
                return
            }
            do {
                let packet = try XVFUDPCodec.parse(datagram)
                let now = XVFContinuousClock.now()
                senderAddress = sender
                lastPacketUptime = now
                packetArrivalUptimes.append(now)
                packetArrivalUptimes.removeAll { now - $0 > 1 }
                sourceSignal = XVFSignalMeter.pcm16LE(
                    packet.payload,
                    activeRMSThreshold: 0.000_5,
                    nowUptime: now,
                    previousLastActiveUptime: sourceSignal.lastActiveUptime
                )
                let frames = jitter.receive(
                    packet,
                    arrival: now
                )
                let bootID = jitter.snapshot().currentBootID
                if let bootID, activeBootID != bootID {
                    ring.reset()
                    // Pending media belongs to the retired boot and must not
                    // cross the same discontinuity as samples already in ring.
                    pendingRingFrames.removeAll(keepingCapacity: true)
                    pendingRingFrameIndex = 0
                    activeBootID = bootID
                    outputStarted = false
                }
                enqueue(frames)
                startOutputIfReady()
            } catch {
                invalidDatagrams += 1
            }
        }
    }

    func stop() {
        queue.sync {
            guard !stopped else { return }
            running = false
            stopped = true
            lifecycleGeneration &+= 1
            tickTimer?.cancel()
            metricsTimer?.cancel()
            controlTimer?.cancel()
            outputSafetyTimer?.cancel()
            tickTimer = nil
            metricsTimer = nil
            controlTimer = nil
            outputSafetyTimer = nil
            renderer?.stop()
            outputStarted = false
            emitMetrics()
        }
    }

    func finalMetrics() -> XVFBridgeMetrics {
        queue.sync { metricsSnapshot() }
    }

    func failureDescription() -> String? {
        queue.sync { outputFailure }
    }

    func setMuted(_ muted: Bool) {
        queue.sync {
            ring.setMuted(muted)
        }
    }

    func healthObservation() -> XVFRuntimeHealthObservation {
        queue.sync {
            let jitterSnapshot = jitter.snapshot()
            let ringSnapshot = ring.snapshot()
            return XVFRuntimeHealthObservation(
                packet: XVFPacketHealth(
                    senderAddress: senderAddress,
                    deviceID: jitterSnapshot.currentDeviceID,
                    bootID: jitterSnapshot.currentBootID,
                    lastPacketUptime: lastPacketUptime,
                    packetsPerSecond: Double(packetArrivalUptimes.count),
                    invalidDatagrams: invalidDatagrams,
                    lostPackets: jitterSnapshot.lostPackets,
                    reorderedPackets: jitterSnapshot.reorderedPackets,
                    latePackets: jitterSnapshot.latePackets
                ),
                sourceSignal: sourceSignal,
                render: XVFRenderHealth(
                    engineRunning: running
                        && (dryRun || renderer?.isRunning == true),
                    lastCallbackUptime: dryRun
                        ? XVFContinuousClock.now()
                        : ringSnapshot.lastRenderUptime,
                    ring: ringSnapshot
                ),
                rendererRestarts: rendererRestarts,
                rendererRestartFailures: rendererRestartFailures,
                failure: outputFailure,
                pendingRingFrames:
                    pendingRingFrames.count - pendingRingFrameIndex,
                ringWriteFailures: ringWriteFailures
            )
        }
    }

    func rebuildOutputGraph() throws {
        try queue.sync {
            guard running, !stopped else {
                throw XVFBridgeRuntimeError.stopped
            }
            try recoverRenderer()
        }
    }

    func enforceOutputRouteSafetyNow() {
        queue.sync {
            enforceOutputRouteSafety(generation: lifecycleGeneration)
        }
    }

    private func tick(generation: UInt64) {
        guard isActive(generation: generation) else { return }
        let frames = jitter.advance(now: XVFContinuousClock.now())
        enqueue(frames)
        startOutputIfReady()
        if dryRun, outputStarted {
            dryLeft.withUnsafeMutableBufferPointer { left in
                dryRight.withUnsafeMutableBufferPointer { right in
                    guard let leftAddress = left.baseAddress,
                          let rightAddress = right.baseAddress else {
                        return
                    }
                    _ = ring.renderStereo(
                        left: leftAddress,
                        right: rightAddress,
                        frames: UInt32(left.count)
                    )
                }
            }
        }
    }

    private func enqueue(_ frames: [XVFResolvedFrame]) {
        if !frames.isEmpty {
            pendingRingFrames.append(
                contentsOf: frames.map { PendingRingFrame(frame: $0) }
            )
        }
        flushPendingRingFrames()
        trimRingForRealtimePlayback()
    }

    /// 实时水位 trim。消费端暂停（render 停滞）时若仍收紧到 target
    /// 水位，会把消费者尚未读取的尾音当积压丢弃——2026-10-28「按暂停
    /// 丢尾字」的根因：环稳态水位 ~160ms 恰为一个汉语音节，暂停 >160ms
    /// 即触发。停滞期放宽到 stallBacklogSamples（半环），恢复后先吐完。
    private func trimRingForRealtimePlayback() {
        let snapshot = ring.snapshot()
        guard snapshot.levelSamples > targetSamples * 2 else { return }
        let renderStalled: Bool
        if let lastRender = snapshot.lastRenderUptime {
            renderStalled =
                XVFContinuousClock.now() - lastRender > renderStallSeconds
        } else {
            renderStalled = false  // 从未渲染（启动预缓冲期）：维持原收紧语义
        }
        let floor = renderStalled ? stallBacklogSamples : targetSamples
        ring.requestTrim(toLevel: UInt32(floor))
    }

    private func flushPendingRingFrames() {
        while pendingRingFrameIndex < pendingRingFrames.count {
            let remaining = pendingRingFrames[pendingRingFrameIndex]
                .remainingSamples
            if remaining == 0 {
                pendingRingFrameIndex += 1
                continue
            }
            let written = pendingRingFrames[pendingRingFrameIndex]
                .write(to: ring)
            guard written == remaining else {
                if ringWriteFailures < Int.max {
                    ringWriteFailures += 1
                }
                // `audio.overrunSamples` records each rejected write attempt,
                // not unique lost media. The frame remains pending and is
                // retried after reset/trim is acknowledged by the callback.
                compactConsumedPendingRingFrames()
                return
            }
            pendingRingFrameIndex += 1
        }

        pendingRingFrames.removeAll(keepingCapacity: true)
        pendingRingFrameIndex = 0
    }

    private func compactConsumedPendingRingFrames() {
        guard pendingRingFrameIndex >= 64,
              pendingRingFrameIndex * 2 >= pendingRingFrames.count else {
            return
        }
        pendingRingFrames.removeFirst(pendingRingFrameIndex)
        pendingRingFrameIndex = 0
    }

    private func startOutputIfReady() {
        // Failed starts are retried only through the service recovery policy.
        guard running,
              !stopped,
              !outputStarted,
              outputFailure == nil,
              ring.snapshot().levelSamples >= targetSamples else {
            return
        }
        do {
            try renderer?.start()
            outputStarted = true
            outputFailure = nil
        } catch {
            outputFailure = error.localizedDescription
        }
    }

    private func updateDriftController(generation: UInt64) {
        guard isActive(generation: generation), outputStarted else { return }
        let snapshot = ring.snapshot()
        let level = Double(snapshot.levelSamples)
        let target = max(1, Double(targetSamples))
        let normalizedError = max(-1, min(1, (level - target) / target))
        let desired = 1.0 + normalizedError * 0.0005
        smoothedAdjustment = smoothedAdjustment * 0.9 + desired * 0.1
        ring.setRateAdjustment(smoothedAdjustment)
    }

    private func enforceOutputRouteSafety(generation: UInt64) {
        guard isActive(generation: generation),
              outputStarted,
              !dryRun,
              let renderer else {
            return
        }
        guard !renderer.isBoundToExpectedDevice else { return }
        renderer.stop()
        outputStarted = false
        outputFailure = "安全停止音频：输出设备不再是配置的虚拟麦克风"
    }

    private func recoverRenderer() throws {
        guard running, !stopped else {
            throw XVFBridgeRuntimeError.stopped
        }
        guard let renderer else { return }
        // 恢复路径同样不吃尾音：停滞期兜底到半环水位（而非 target），
        // rebuild 后先把暂停期间的残留吐完再回到实时水位。
        ring.requestTrim(toLevel: UInt32(stallBacklogSamples))
        do {
            try renderer.rebuild()
            rendererRestarts += 1
            outputFailure = nil
            outputStarted = true
        } catch {
            rendererRestartFailures += 1
            outputFailure = "Core Audio 自动恢复失败：\(error.localizedDescription)"
            outputStarted = false
            throw error
        }
    }

    private func emitMetrics() {
        let metrics = metricsSnapshot()
        if let data = try? encoder.encode(metrics),
           let line = String(data: data, encoding: .utf8) {
            print(line)
            fflush(stdout)
        }
    }

    private func isActive(generation: UInt64) -> Bool {
        running && !stopped && lifecycleGeneration == generation
    }

    private func metricsSnapshot() -> XVFBridgeMetrics {
        XVFBridgeMetrics(
            senderAddress: senderAddress,
            invalidDatagrams: invalidDatagrams,
            unexpectedSenders: unexpectedSenders,
            rendererRestarts: rendererRestarts,
            rendererRestartFailures: rendererRestartFailures,
            jitter: jitter.snapshot(),
            audio: ring.snapshot()
        )
    }
}
