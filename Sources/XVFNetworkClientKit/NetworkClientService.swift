import Foundation
import XVFCanonicalProtocol
import XVFNetworkBridgeCore

enum XVFRecoveryVerification {
    static func isSatisfied(
        action: XVFRecoveryAction,
        reason: XVFHealthReason,
        decision: XVFHealthDecision,
        runtime: XVFRuntimeHealthObservation,
        loopback: XVFLoopbackHealth,
        verificationStartedAt: TimeInterval,
        now: TimeInterval
    ) -> Bool {
        let renderAfterRecovery = runtime.render.engineRunning
            && callbackIsCurrent(
                runtime.render.lastCallbackUptime,
                notBefore: verificationStartedAt,
                now: now
            )
        let loopbackAfterRecovery = loopback.probeRunning
            && callbackIsCurrent(
                loopback.signal.lastCallbackUptime,
                notBefore: verificationStartedAt,
                now: now
            )
        if reason == .loopbackProbeStalled {
            return loopback.deviceAvailable && loopbackAfterRecovery
        }
        guard renderAfterRecovery else { return false }
        if reason == .sourceActiveSinkSilent {
            return loopbackAfterRecovery
                && decision.state == .active
                && decision.reason == .none
                && callbackIsCurrent(
                    loopback.signal.lastActiveUptime,
                    notBefore: verificationStartedAt,
                    now: now
                )
        }
        let dataPlaneHealthy = decision.state == .healthyIdle
            || decision.state == .active
        if action == .rebuildOutputGraph {
            return dataPlaneHealthy
        }
        return dataPlaneHealthy && loopbackAfterRecovery
    }

    static func recoverableReason(
        for decision: XVFHealthDecision,
        allowLoopbackProbeRecovery: Bool = true
    ) -> XVFHealthReason? {
        if decision.state == .degraded {
            switch decision.reason {
            case .rendererStopped,
                 .rendererCallbackStalled,
                 .sourceActiveSinkSilent,
                 .outputRouteChanged,
                 .serviceFailure:
                return decision.reason
            default:
                break
            }
        }
        if allowLoopbackProbeRecovery,
           decision.warnings.contains(.loopbackProbeUnavailable) {
            return .loopbackProbeStalled
        }
        return nil
    }

    static func shouldAttemptRecovery(
        reason: XVFHealthReason?,
        hasPendingVerification: Bool,
        verificationTimedOutThisTick: Bool
    ) -> Bool {
        reason != nil
            && !hasPendingVerification
            && !verificationTimedOutThisTick
    }

    static func publishedState(
        decision: XVFHealthDecision,
        pendingAction: XVFRecoveryAction?
    ) -> XVFHealthState {
        guard let pendingAction,
              pendingAction != .restartLoopbackProbe else {
            return decision.state
        }
        return .recovering
    }

    private static func callbackIsCurrent(
        _ instant: TimeInterval?,
        notBefore: TimeInterval,
        now: TimeInterval,
        freshness: TimeInterval = 2
    ) -> Bool {
        guard let instant else { return false }
        return instant >= notBefore
            && now >= instant
            && now - instant <= freshness
    }
}

protocol XVFBridgeRuntimeServicing: AnyObject, Sendable {
    func start(metricsInterval: TimeInterval)
    func stop()
    func setMuted(_ muted: Bool)
    func healthObservation() -> XVFRuntimeHealthObservation
    func rebuildOutputGraph() throws
    func finalMetrics() -> XVFBridgeMetrics
    func failureDescription() -> String?
}

extension XVFBridgeRuntime: XVFBridgeRuntimeServicing {}

protocol XVFUDPReceiving: AnyObject, Sendable {
    func start()

    @discardableResult
    func stop() -> XVFUDPReceiverStopResult
}

extension XVFUDPReceiver: XVFUDPReceiving {}

enum XVFNetworkClientServiceError: Error, LocalizedError {
    case receiverStillStopping(XVFUDPReceiverStopResult)

    var errorDescription: String? {
        switch self {
        case .receiverStillStopping(.timedOut):
            "UDP 接收器尚未在时限内停止；完整服务重建将在退避后重试"
        case .receiverStillStopping(.deferredFromHandler):
            "UDP 接收器正在回调中延后停止；完整服务重建将在退避后重试"
        case .receiverStillStopping(.quiesced):
            "UDP 接收器停止状态不一致；完整服务重建将在退避后重试"
        }
    }
}

protocol XVFLoopbackMonitoring: AnyObject, Sendable {
    func start() throws
    func restart() throws
    func stop()
    func snapshot() -> XVFLoopbackHealth
}

extension XVFVirtualMicrophoneMonitor: XVFLoopbackMonitoring {}

struct XVFNetworkClientDataPlane: Sendable {
    let runtime: any XVFBridgeRuntimeServicing
    let receiver: any XVFUDPReceiving
    let loopback: (any XVFLoopbackMonitoring)?
    let invalidate: @Sendable () -> Void
}

struct XVFNetworkClientServiceDependencies: Sendable {
    typealias DataPlaneFactory = @Sendable (
        XVFNetworkClientConfiguration,
        Bool
    ) throws -> XVFNetworkClientDataPlane

    let now: @Sendable () -> TimeInterval
    let defaultOutputUIDs: @Sendable () throws -> (
        output: String,
        system: String
    )
    let defaultInputUID: @Sendable () throws -> String
    let dataPlaneFactory: DataPlaneFactory?
    let healthTimerInterval: TimeInterval?
    let recoveryConfiguration: XVFRecoveryConfiguration
    let probeRecoveryConfiguration: XVFRecoveryConfiguration
    let verificationTimeout: TimeInterval
    let probeStartupGrace: TimeInterval
    let healthObservationsToCommit: Int
    let metadataReceiverEnabled: Bool

    init(
        now: @escaping @Sendable () -> TimeInterval =
            XVFContinuousClock.now,
        defaultOutputUIDs: @escaping @Sendable () throws -> (
            output: String,
            system: String
        ) = XVFAudioDevices.defaultOutputUIDs,
        defaultInputUID: @escaping @Sendable () throws -> String =
            XVFAudioDevices.defaultInputUID,
        dataPlaneFactory: DataPlaneFactory? = nil,
        healthTimerInterval: TimeInterval? = 0.5,
        recoveryConfiguration: XVFRecoveryConfiguration = .init(),
        probeRecoveryConfiguration: XVFRecoveryConfiguration = .init(
            backoffSeconds: [1, 2, 4, 8, 30],
            maximumAttemptsPerWindow: 5,
            attemptWindowSeconds: 60,
            circuitOpenSeconds: 30
        ),
        verificationTimeout: TimeInterval = 3,
        probeStartupGrace: TimeInterval = 2,
        healthObservationsToCommit: Int = 2,
        metadataReceiverEnabled: Bool = true
    ) {
        self.now = now
        self.defaultOutputUIDs = defaultOutputUIDs
        self.defaultInputUID = defaultInputUID
        self.dataPlaneFactory = dataPlaneFactory
        self.healthTimerInterval = healthTimerInterval
        self.recoveryConfiguration = recoveryConfiguration
        self.probeRecoveryConfiguration = probeRecoveryConfiguration
        self.verificationTimeout = verificationTimeout
        self.probeStartupGrace = probeStartupGrace
        self.healthObservationsToCommit = healthObservationsToCommit
        self.metadataReceiverEnabled = metadataReceiverEnabled
    }
}

public struct XVFNetworkClientConfiguration: Sendable, Equatable {
    public var bindAddress: String
    public var port: UInt16
    public var metadataPort: UInt16
    public var senderAddress: String?
    public var deviceID: UInt64?
    public var outputDeviceUID: String
    public var loopbackInputDeviceUID: String
    public var jitterMilliseconds: Int
    public var metricsInterval: TimeInterval
    public var dryRun: Bool
    public var loopbackMonitorEnabled: Bool
    public var aecReferenceTargetAddress: String?
    public var aecReferencePort: UInt16
    public var aecReferenceEnabled: Bool

    public init(
        bindAddress: String = "0.0.0.0",
        port: UInt16 = 12_345,
        metadataPort: UInt16 = XVFHardwareTelemetryV1.defaultPort,
        senderAddress: String? = nil,
        deviceID: UInt64? = nil,
        outputDeviceUID: String = XVFAudioDevices.loopbackDeviceUID,
        loopbackInputDeviceUID: String = XVFAudioDevices.loopbackDeviceUID,
        jitterMilliseconds: Int = 160,
        metricsInterval: TimeInterval = 5,
        dryRun: Bool = false,
        loopbackMonitorEnabled: Bool = true,
        aecReferenceTargetAddress: String? = nil,
        aecReferencePort: UInt16 = XVFAECReferenceV1.defaultPort,
        aecReferenceEnabled: Bool = false
    ) {
        self.bindAddress = bindAddress
        self.port = port
        self.metadataPort = metadataPort
        self.senderAddress = senderAddress
        self.deviceID = deviceID
        self.outputDeviceUID = outputDeviceUID
        self.loopbackInputDeviceUID = loopbackInputDeviceUID
        self.jitterMilliseconds = jitterMilliseconds
        self.metricsInterval = metricsInterval
        self.dryRun = dryRun
        self.loopbackMonitorEnabled = loopbackMonitorEnabled
        self.aecReferenceTargetAddress = aecReferenceTargetAddress
        self.aecReferencePort = aecReferencePort
        self.aecReferenceEnabled = aecReferenceEnabled
    }
}

public final class XVFNetworkClientService: @unchecked Sendable {
    public typealias SnapshotHandler = @Sendable (XVFHealthSnapshot) -> Void
    public typealias HardwareTelemetryHandler =
        @Sendable (XVFHardwareTelemetrySnapshot) -> Void

    private let configuration: XVFNetworkClientConfiguration
    private let dependencies: XVFNetworkClientServiceDependencies
    private let hardwareTelemetryTracker: XVFHardwareTelemetryTracker
    private let snapshotDelivery = XVFSnapshotDelivery()
    private let queue = DispatchQueue(
        label: "com.voicemem0.xvf-network-client.health",
        qos: .userInitiated
    )
    private let snapshotLock = NSLock()
    private var runtime: (any XVFBridgeRuntimeServicing)?
    private var receiver: (any XVFUDPReceiving)?
    private var invalidateDataPlane: (@Sendable () -> Void)?
    private var metadataReceiver: XVFUDPReceiver?
    private var loopback: (any XVFLoopbackMonitoring)?
    private var healthTimer: DispatchSourceTimer?
    private var running = false
    private var starting = false
    private var recoveryHistory = XVFRecoveryHistory()
    private var probeRecoveryHistory = XVFRecoveryHistory()
    private var recoveryHealth = XVFRecoveryHealth()
    private var pendingVerificationAction: XVFRecoveryAction?
    private var pendingVerificationReason: XVFHealthReason?
    private var pendingVerificationStartedAt: TimeInterval?
    private var pendingVerificationDeadline: TimeInterval?
    private var lastSnapshot: XVFHealthSnapshot?
    private var defaultsAtStart: (output: String, system: String)?
    private var healthStabilizer: XVFHealthStabilizer
    private var outputMuted = false
    private var probeRecoveryNotBeforeUptime: TimeInterval?
    private var serviceFailureDescription: String?
    private var aecReferenceSender: XVFAECReferenceSender?
    private var aecReferenceHealth = XVFAECReferenceHealth()
    private var aecRetryNotBeforeUptime: TimeInterval?

    public convenience init(
        configuration: XVFNetworkClientConfiguration = .init()
    ) {
        self.init(configuration: configuration, dependencies: .init())
    }

    init(
        configuration: XVFNetworkClientConfiguration,
        dependencies: XVFNetworkClientServiceDependencies
    ) {
        self.configuration = configuration
        self.dependencies = dependencies
        hardwareTelemetryTracker = XVFHardwareTelemetryTracker(
            expectedSender: configuration.senderAddress
        )
        healthStabilizer = XVFHealthStabilizer(
            observationsToCommit: dependencies.healthObservationsToCommit
        )
    }

    public func setSnapshotHandler(_ handler: SnapshotHandler?) {
        snapshotDelivery.setHandler(handler)
    }

    public func setHardwareTelemetryHandler(
        _ handler: HardwareTelemetryHandler?
    ) {
        hardwareTelemetryTracker.setHandler(handler)
    }

    public func start() throws {
        do {
            try queue.sync {
                guard !running else { return }
                starting = true
                serviceFailureDescription = nil
                hardwareTelemetryTracker.start()
                recoveryHistory = .init()
                probeRecoveryHistory = .init()
                recoveryHealth = .init()
                clearPendingVerification()
                probeRecoveryNotBeforeUptime = nil
                defaultsAtStart = try dependencies.defaultOutputUIDs()
                let components = try makeDataPlane()
                runtime = components.runtime
                receiver = components.receiver
                invalidateDataPlane = components.invalidate
                loopback = components.loopback
                components.runtime.start(
                    metricsInterval: configuration.metricsInterval
                )
                components.receiver.start()
                refreshAECReferenceIfNeeded(force: true)
                if dependencies.metadataReceiverEnabled {
                    startMetadataReceiverBestEffort()
                }
                if !configuration.dryRun {
                    do {
                        try components.loopback?.start()
                        deferProbeRecoveryAfterSuccessfulStart()
                    } catch {
                        recoveryHealth = XVFRecoveryHealth(
                            action: .restartLoopbackProbe,
                            result: .failed
                        )
                    }
                }
                running = true
                starting = false
                startHealthTimer()
                evaluateHealth()
            }
        } catch {
            queue.sync {
                metadataReceiver?.stop()
                metadataReceiver = nil
                hardwareTelemetryTracker.stop()
                starting = false
                running = false
                serviceFailureDescription = error.localizedDescription
                let reason: XVFHealthReason
                if let audioError = error as? XVFAudioDeviceError,
                   case .outputNotFound = audioError {
                    reason = .virtualMicrophoneMissing
                } else {
                    reason = .serviceFailure
                }
                publish(
                    XVFHealthSnapshot(
                        observedUptime: dependencies.now(),
                        state: .unavailable,
                        reason: reason,
                        packet: .init(),
                        sourceSignal: .init(),
                        render: .init(),
                        loopback: .init(
                            deviceUID: configuration.loopbackInputDeviceUID
                        ),
                        routing: routingSnapshot()
                    )
                )
            }
            throw error
        }
    }

    public func stop() {
        queue.sync {
            running = false
            starting = false
            // This gate is synchronous and makes a receiver timeout harmless
            // to the retired runtime: stale UDP handlers cannot enqueue work.
            invalidateDataPlane?()
            healthTimer?.cancel()
            healthTimer = nil
            stopAECReference()
            _ = metadataReceiver?.stop()
            runtime?.stop()
            _ = receiver?.stop()
            loopback?.stop()
            metadataReceiver = nil
            receiver = nil
            invalidateDataPlane = nil
            runtime = nil
            loopback = nil
            probeRecoveryNotBeforeUptime = nil
            serviceFailureDescription = nil
            hardwareTelemetryTracker.setAudioIdentity(nil)
            hardwareTelemetryTracker.stop()
            recoveryHistory = .init()
            probeRecoveryHistory = .init()
            recoveryHealth = .init()
            clearPendingVerification()
            healthStabilizer.reset()
            evaluateHealth()
        }
    }

    public func repair() {
        queue.async { [self] in
            guard running else { return }
            let now = dependencies.now()
            let policy = XVFRecoveryPolicy.evaluate(
                reason: lastSnapshot?.reason ?? .serviceFailure,
                nowUptime: now,
                history: recoveryHistory,
                manual: true,
                configuration: dependencies.recoveryConfiguration
            )
            recoveryHistory = policy.history
            execute(
                .manualRepair,
                reason: lastSnapshot?.reason ?? .serviceFailure
            )
        }
    }

    public func setOutputMuted(_ muted: Bool) {
        queue.async { [self] in
            outputMuted = muted
            runtime?.setMuted(muted)
            evaluateHealth()
        }
    }

    public func snapshot() -> XVFHealthSnapshot? {
        snapshotLock.withLock { lastSnapshot }
    }

    public func hardwareTelemetrySnapshot() -> XVFHardwareTelemetrySnapshot {
        hardwareTelemetryTracker.snapshot()
    }

    public func aecReferenceSnapshot() -> XVFAECReferenceHealth {
        queue.sync {
            aecReferenceSender?.snapshot() ?? aecReferenceHealth
        }
    }

    public func finalBridgeMetrics() -> XVFBridgeMetrics? {
        queue.sync { runtime?.finalMetrics() }
    }

    public func failureDescription() -> String? {
        queue.sync {
            serviceFailureDescription ?? runtime?.failureDescription()
        }
    }

    private func makeDataPlane() throws -> XVFNetworkClientDataPlane {
        if let dataPlaneFactory = dependencies.dataPlaneFactory {
            return try dataPlaneFactory(configuration, outputMuted)
        }
        let outputDevice: XVFOutputDevice?
        let outputSampleRate: Double
        if configuration.dryRun {
            outputDevice = nil
            outputSampleRate = 48_000
        } else {
            let resolved = try XVFAudioDevices.resolveOutput(
                query: configuration.outputDeviceUID
            )
            outputDevice = resolved
            outputSampleRate = resolved.sampleRate
        }
        let ring = try XVFAdaptiveAudioRing(
            outputSampleRate: outputSampleRate
        )
        ring.setMuted(outputMuted)
        let renderer = try outputDevice.map {
            try XVFCoreAudioOutput(device: $0, ring: ring)
        }
        let prebufferPackets = max(
            3,
            configuration.jitterMilliseconds / 20
        )
        ring.setResumeThreshold(
            samples: UInt32(prebufferPackets * XVFUDPv1.samplesPerPacket)
        )
        let jitter = XVFJitterBuffer(
            configuration: XVFJitterBufferConfiguration(
                prebufferPackets: prebufferPackets,
                reorderWindowPackets: prebufferPackets,
                missingPacketWait: 0.060,
                maximumFillGapPackets: 25,
                expectedDeviceID: configuration.deviceID
            )
        )
        let runtime = XVFBridgeRuntime(
            jitter: jitter,
            ring: ring,
            renderer: renderer,
            expectedSender: configuration.senderAddress,
            targetSamples: UInt64(
                prebufferPackets * XVFUDPv1.samplesPerPacket
            ),
            dryRun: configuration.dryRun
        )
        let generation = XVFDataPlaneGeneration()
        let receiver = try XVFUDPReceiver(
            bindAddress: configuration.bindAddress,
            port: configuration.port
        ) { datagram, sender in
            generation.performIfActive {
                runtime.ingest(datagram: datagram, sender: sender)
            }
        }
        let loopback = configuration.dryRun
            || !configuration.loopbackMonitorEnabled
            ? nil
            : try XVFVirtualMicrophoneMonitor(
                deviceUID: configuration.loopbackInputDeviceUID
            )
        return XVFNetworkClientDataPlane(
            runtime: runtime,
            receiver: receiver,
            loopback: loopback,
            invalidate: {
                generation.invalidate()
            }
        )
    }

    private func startMetadataReceiverBestEffort() {
        guard configuration.metadataPort != configuration.port else {
            hardwareTelemetryTracker.markReceiverFailure(
                "硬件遥测端口不能与音频端口相同"
            )
            return
        }
        do {
            let metadataReceiver = try XVFUDPReceiver(
                bindAddress: configuration.bindAddress,
                port: configuration.metadataPort
            ) { [hardwareTelemetryTracker] datagram, sender in
                hardwareTelemetryTracker.ingest(
                    datagram: datagram,
                    sender: sender
                )
            }
            self.metadataReceiver = metadataReceiver
            hardwareTelemetryTracker.markReceiverStarted()
            metadataReceiver.start()
        } catch {
            metadataReceiver = nil
            hardwareTelemetryTracker.markReceiverFailure(
                error.localizedDescription
            )
        }
    }

    private func refreshAECReferenceIfNeeded(force: Bool = false) {
        guard configuration.aecReferenceEnabled,
              !configuration.dryRun,
              let target = configuration.aecReferenceTargetAddress else {
            stopAECReference()
            return
        }
        let now = dependencies.now()
        guard force || aecRetryNotBeforeUptime.map({ now >= $0 }) ?? true else {
            return
        }
        guard let outputUID = try? dependencies.defaultOutputUIDs().output else {
            aecReferenceHealth = .init(failure: "无法读取当前 Mac 输出设备")
            aecRetryNotBeforeUptime = now + 5
            return
        }
        if !force,
           aecReferenceSender?.snapshot().outputDeviceUID == outputUID {
            return
        }
        stopAECReference()
        do {
            let sender = try XVFAECReferenceSender(
                targetAddress: target,
                targetPort: configuration.aecReferencePort,
                outputDeviceUID: outputUID
            )
            try sender.start()
            aecReferenceSender = sender
            aecReferenceHealth = sender.snapshot()
            aecRetryNotBeforeUptime = nil
        } catch {
            aecReferenceHealth = .init(
                outputDeviceUID: outputUID,
                failure: error.localizedDescription
            )
            aecRetryNotBeforeUptime = now + 5
        }
    }

    private func stopAECReference() {
        aecReferenceSender?.stop()
        aecReferenceSender = nil
        aecRetryNotBeforeUptime = nil
    }

    private func startHealthTimer() {
        guard let interval = dependencies.healthTimerInterval else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + interval,
            repeating: interval,
            leeway: .milliseconds(50)
        )
        timer.setEventHandler { [weak self] in
            self?.evaluateHealth()
        }
        healthTimer = timer
        timer.resume()
    }

    func evaluateHealthNow() {
        queue.sync {
            evaluateHealth()
        }
    }

    private func evaluateHealth() {
        var now = dependencies.now()
        guard running else {
            publish(
                XVFHealthSnapshot(
                    observedUptime: now,
                    state: .stopped,
                    reason: .none,
                    packet: .init(),
                    sourceSignal: .init(),
                    render: .init(),
                    loopback: .init(),
                    routing: routingSnapshot()
                )
            )
            return
        }
        refreshAECReferenceIfNeeded()
        guard let runtime else {
            hardwareTelemetryTracker.setAudioIdentity(nil)
            let policy = XVFRecoveryPolicy.evaluate(
                reason: .serviceFailure,
                nowUptime: now,
                history: recoveryHistory,
                configuration: dependencies.recoveryConfiguration
            )
            recoveryHistory = policy.history
            if policy.action != .none {
                execute(policy.action, reason: .serviceFailure)
            } else if policy.result == .suppressedByBackoff
                        || policy.result == .circuitOpen {
                recoveryHealth.result = policy.result
                recoveryHealth.retryAfterUptime =
                    policy.history.retryAfterUptime
            }
            publish(
                XVFHealthSnapshot(
                    observedUptime: now,
                    state: pendingVerificationAction == nil
                        ? .unavailable
                        : .recovering,
                    reason: .serviceFailure,
                    packet: .init(),
                    sourceSignal: .init(),
                    render: .init(),
                    loopback: virtualMicrophoneHealth(),
                    routing: routingSnapshot(),
                    recovery: recoveryHealth
                )
            )
            return
        }
        let runtimeHealth = runtime.healthObservation()
        hardwareTelemetryTracker.setAudioIdentity(
            XVFAudioTelemetryIdentity(packetHealth: runtimeHealth.packet)
        )
        now = dependencies.now()
        let loopbackHealth = configuration.dryRun
            ? XVFLoopbackHealth(
                deviceAvailable: true,
                deviceUID: "dry-run",
                probeRunning: true,
                signal: XVFSignalLevel(
                    lastCallbackUptime: now,
                    lastActiveUptime: runtimeHealth.sourceSignal.lastActiveUptime
                )
            )
            : virtualMicrophoneHealth()
        var decision = healthStabilizer.observe(XVFHealthReducer.reduce(
            XVFHealthEvidence(
                runningRequested: true,
                starting: starting,
                nowUptime: now,
                packet: runtimeHealth.packet,
                sourceSignal: runtimeHealth.sourceSignal,
                render: runtimeHealth.render,
                loopback: loopbackHealth,
                routing: routingSnapshot()
            ),
            configuration: XVFHealthConfiguration(
                callbackFreshSeconds: 2.0,
                loopbackProbeRequired: configuration.loopbackMonitorEnabled
            )
        ))
        if runtimeHealth.failure != nil,
           decision.reason == .rendererStopped {
            decision = XVFHealthDecision(
                state: .degraded,
                reason: .rendererStopped,
                warnings: decision.warnings
            )
        }

        let allowProbeRecovery = probeRecoveryNotBeforeUptime.map {
            now >= $0
        } ?? true
        let immediateRecoveryReason =
            XVFRecoveryVerification.recoverableReason(
                for: decision,
                allowLoopbackProbeRecovery: allowProbeRecovery
            )
        if pendingVerificationAction == .restartLoopbackProbe,
           let immediateRecoveryReason,
           immediateRecoveryReason != .loopbackProbeStalled {
            // A real data-plane failure always takes priority over maintenance
            // of the optional end-to-end monitor.
            clearPendingVerification()
        }

        var verificationTimedOut = false
        if pendingVerificationAction != nil,
           verificationSatisfied(
               decision: decision,
               runtime: runtimeHealth,
               loopback: loopbackHealth,
               now: now
           ) {
            let verifiedAction = pendingVerificationAction
            recoveryHealth.result = .verified
            recoveryHealth.retryAfterUptime = nil
            clearPendingVerification()
            if verifiedAction == .restartLoopbackProbe {
                probeRecoveryHistory = .init()
            }
        } else if let deadline = pendingVerificationDeadline,
                  now >= deadline {
            let timedOutAction = pendingVerificationAction
            recoveryHealth.result = .failed
            clearPendingVerification()
            verificationTimedOut = true
            if timedOutAction == .restartLoopbackProbe {
                probeRecoveryHistory.retryAfterUptime = max(
                    probeRecoveryHistory.retryAfterUptime ?? 0,
                    now + 1
                )
            } else {
                recoveryHistory.retryAfterUptime = max(
                    recoveryHistory.retryAfterUptime ?? 0,
                    now + 1
                )
            }
        }

        let recoveryReason =
            XVFRecoveryVerification.recoverableReason(
                for: decision,
                allowLoopbackProbeRecovery: allowProbeRecovery
            )
        if XVFRecoveryVerification.shouldAttemptRecovery(
            reason: recoveryReason,
            hasPendingVerification: pendingVerificationAction != nil,
            verificationTimedOutThisTick: verificationTimedOut
        ), let recoveryReason {
            let isProbeMaintenance =
                recoveryReason == .loopbackProbeStalled
            let policy = XVFRecoveryPolicy.evaluate(
                reason: recoveryReason,
                nowUptime: now,
                history: isProbeMaintenance
                    ? probeRecoveryHistory
                    : recoveryHistory,
                configuration: isProbeMaintenance
                    ? dependencies.probeRecoveryConfiguration
                    : dependencies.recoveryConfiguration
            )
            if isProbeMaintenance {
                probeRecoveryHistory = policy.history
            } else {
                recoveryHistory = policy.history
            }
            if policy.action != .none {
                recoveryHealth.retryAfterUptime =
                    policy.history.retryAfterUptime
                execute(policy.action, reason: recoveryReason)
            } else if policy.result == .suppressedByBackoff
                        || policy.result == .circuitOpen {
                recoveryHealth.result = policy.result
                recoveryHealth.retryAfterUptime =
                    policy.history.retryAfterUptime
            }
        }

        let state = XVFRecoveryVerification.publishedState(
            decision: decision,
            pendingAction: pendingVerificationAction
        )
        publish(
            XVFHealthSnapshot(
                observedUptime: now,
                state: state,
                reason: decision.reason,
                warnings: decision.warnings,
                packet: runtimeHealth.packet,
                sourceSignal: runtimeHealth.sourceSignal,
                render: runtimeHealth.render,
                loopback: loopbackHealth,
                routing: routingSnapshot(),
                recovery: recoveryHealth
            )
        )
    }

    private func execute(
        _ action: XVFRecoveryAction,
        reason: XVFHealthReason
    ) {
        let startedAt = dependencies.now()
        var executedAction = action
        recoveryHealth.action = action
        recoveryHealth.result = .inProgress
        recoveryHealth.attempts += 1
        var failure: String?
        do {
            switch action {
            case .restartLoopbackProbe:
                try loopback?.restart()
            case .rebuildOutputGraph:
                do {
                    try runtime?.rebuildOutputGraph()
                } catch XVFAudioDeviceError.outputSampleRateChanged {
                    executedAction = .rebuildClientService
                    recoveryHealth.action = executedAction
                    try rebuildEntireService()
                }
            case .rebuildClientService, .manualRepair:
                try rebuildEntireService()
            case .none:
                return
            }
        } catch {
            failure = error.localizedDescription
        }
        recoveryHealth.lastDurationMilliseconds = Int(
            (dependencies.now() - startedAt) * 1_000
        )
        if failure == nil {
            serviceFailureDescription = nil
            let completedAt = dependencies.now()
            recoveryHealth.action = executedAction
            pendingVerificationAction = executedAction
            pendingVerificationReason = reason
            pendingVerificationStartedAt = completedAt
            pendingVerificationDeadline = completedAt
                + dependencies.verificationTimeout
        } else {
            serviceFailureDescription = failure
            recoveryHealth.result = .failed
            clearPendingVerification()
        }
    }

    private func clearPendingVerification() {
        pendingVerificationAction = nil
        pendingVerificationReason = nil
        pendingVerificationStartedAt = nil
        pendingVerificationDeadline = nil
    }

    private func verificationSatisfied(
        decision: XVFHealthDecision,
        runtime: XVFRuntimeHealthObservation,
        loopback: XVFLoopbackHealth,
        now: TimeInterval
    ) -> Bool {
        guard let reason = pendingVerificationReason,
              let verificationStartedAt = pendingVerificationStartedAt else {
            return false
        }
        return XVFRecoveryVerification.isSatisfied(
            action: pendingVerificationAction ?? .none,
            reason: reason,
            decision: decision,
            runtime: runtime,
            loopback: loopback,
            verificationStartedAt: verificationStartedAt,
            now: now
        )
    }

    private func rebuildEntireService() throws {
        stopAECReference()
        hardwareTelemetryTracker.setAudioIdentity(nil)
        invalidateDataPlane?()
        invalidateDataPlane = nil
        runtime?.stop()
        let receiverStopResult = receiver?.stop() ?? .quiesced
        loopback?.stop()
        runtime = nil
        loopback = nil
        probeRecoveryNotBeforeUptime = nil

        guard receiverStopResult == .quiesced else {
            // Keep the cancelled receiver alive so a later policy retry can
            // observe cancellation completion. Binding while its descriptor
            // may still be open can admit two readers on the same UDP port.
            throw XVFNetworkClientServiceError.receiverStillStopping(
                receiverStopResult
            )
        }
        receiver = nil

        let components = try makeDataPlane()
        runtime = components.runtime
        receiver = components.receiver
        invalidateDataPlane = components.invalidate
        loopback = components.loopback
        components.runtime.start(
            metricsInterval: configuration.metricsInterval
        )
        components.receiver.start()
        try components.loopback?.start()
        refreshAECReferenceIfNeeded(force: true)
        if components.loopback != nil {
            deferProbeRecoveryAfterSuccessfulStart()
        }
    }

    private func deferProbeRecoveryAfterSuccessfulStart() {
        probeRecoveryNotBeforeUptime = dependencies.now()
            + dependencies.probeStartupGrace
    }

    private func virtualMicrophoneHealth() -> XVFLoopbackHealth {
        if let loopback { return loopback.snapshot() }
        let deviceID = try? XVFAudioDevices.resolveInputID(
            uid: configuration.loopbackInputDeviceUID
        )
        return XVFLoopbackHealth(
            deviceAvailable: deviceID != nil,
            deviceUID: configuration.loopbackInputDeviceUID,
            deviceID: deviceID
        )
    }

    private func routingSnapshot() -> XVFRoutingHealth {
        let currentDefaults = try? dependencies.defaultOutputUIDs()
        return XVFRoutingHealth(
            defaultInputUID: try? dependencies.defaultInputUID(),
            defaultOutputUID: currentDefaults?.output,
            defaultSystemOutputUID: currentDefaults?.system,
            expectedVirtualMicrophoneUID:
                configuration.loopbackInputDeviceUID,
            expectedDefaultOutputUID: defaultsAtStart?.output,
            expectedDefaultSystemOutputUID: defaultsAtStart?.system
        )
    }

    private func publish(_ snapshot: XVFHealthSnapshot) {
        snapshotLock.withLock {
            lastSnapshot = snapshot
        }
        snapshotDelivery.submit(snapshot)
    }
}

final class XVFSnapshotDelivery: @unchecked Sendable {
    typealias Handler = @Sendable (XVFHealthSnapshot) -> Void

    private let queue = DispatchQueue(
        label: "com.voicemem0.xvf-network-client.snapshot-callback",
        qos: .userInitiated
    )
    private let lock = NSLock()
    private var handler: Handler?
    private var pendingSnapshot: XVFHealthSnapshot?
    private var drainScheduled = false

    func setHandler(_ handler: Handler?) {
        let shouldSchedule = lock.withLock {
            self.handler = handler
            guard handler != nil else {
                pendingSnapshot = nil
                return false
            }
            guard pendingSnapshot != nil, !drainScheduled else {
                return false
            }
            drainScheduled = true
            return true
        }
        if shouldSchedule {
            scheduleDrain()
        }
    }

    func submit(_ snapshot: XVFHealthSnapshot) {
        let shouldSchedule = lock.withLock {
            guard handler != nil else { return false }
            // Health snapshots are current-state values. Keep one pending
            // value so a slow callback cannot create an unbounded work queue.
            pendingSnapshot = snapshot
            guard !drainScheduled else { return false }
            drainScheduled = true
            return true
        }
        if shouldSchedule {
            scheduleDrain()
        }
    }

    private func scheduleDrain() {
        queue.async { [self] in
            while let delivery = nextDelivery() {
                delivery.handler(delivery.snapshot)
            }
        }
    }

    private func nextDelivery() -> (
        handler: Handler,
        snapshot: XVFHealthSnapshot
    )? {
        lock.withLock {
            guard let handler, let snapshot = pendingSnapshot else {
                drainScheduled = false
                return nil
            }
            pendingSnapshot = nil
            return (handler, snapshot)
        }
    }
}

private final class XVFDataPlaneGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true

    func performIfActive(_ operation: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard active else { return }
        operation()
    }

    func invalidate() {
        lock.lock()
        active = false
        lock.unlock()
    }
}

private extension NSLock {
    func withLock<T>(_ operation: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try operation()
    }
}
