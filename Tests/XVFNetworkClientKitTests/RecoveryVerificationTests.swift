import Foundation
import Testing
import XVFNetworkBridgeCore
@testable import XVFNetworkClientKit

@Suite("XVF recovery verification")
struct RecoveryVerificationTests {
    @Test("callbacks from before recovery cannot verify a rebuild")
    func rejectsStaleCallbacks() {
        #expect(
            !XVFRecoveryVerification.isSatisfied(
                action: .rebuildOutputGraph,
                reason: .rendererCallbackStalled,
                decision: .init(state: .healthyIdle, reason: .none),
                runtime: runtime(callback: 99),
                loopback: loopback(callback: 99),
                verificationStartedAt: 100,
                now: 100.5
            )
        )
    }

    @Test("new render and loopback callbacks verify an idle rebuild")
    func acceptsPostRecoveryCallbacks() {
        #expect(
            XVFRecoveryVerification.isSatisfied(
                action: .rebuildOutputGraph,
                reason: .rendererCallbackStalled,
                decision: .init(state: .healthyIdle, reason: .none),
                runtime: runtime(callback: 100.1),
                loopback: loopback(callback: 100.2),
                verificationStartedAt: 100,
                now: 100.5
            )
        )
    }

    @Test("sink silence needs post-recovery downstream speech")
    func sinkSilenceNeedsNewDownstreamActivity() {
        let active = XVFHealthDecision(state: .active, reason: .none)
        #expect(
            !XVFRecoveryVerification.isSatisfied(
                action: .rebuildOutputGraph,
                reason: .sourceActiveSinkSilent,
                decision: active,
                runtime: runtime(callback: 100.1),
                loopback: loopback(callback: 100.2, active: 99.9),
                verificationStartedAt: 100,
                now: 100.5
            )
        )
        #expect(
            XVFRecoveryVerification.isSatisfied(
                action: .rebuildOutputGraph,
                reason: .sourceActiveSinkSilent,
                decision: active,
                runtime: runtime(callback: 100.1),
                loopback: loopback(callback: 100.2, active: 100.15),
                verificationStartedAt: 100,
                now: 100.5
            )
        )
    }

    @Test("optional probe does not block output rebuild verification")
    func outputRebuildDoesNotWaitForProbe() {
        let healthyWithProbeWarning = XVFHealthDecision(
            state: .healthyIdle,
            reason: .none,
            warnings: [.loopbackProbeUnavailable]
        )
        #expect(
            XVFRecoveryVerification.isSatisfied(
                action: .rebuildOutputGraph,
                reason: .rendererCallbackStalled,
                decision: healthyWithProbeWarning,
                runtime: runtime(callback: 100.1),
                loopback: .init(
                    deviceAvailable: true,
                    deviceUID: "virtual.microphone.test",
                    probeRunning: false
                ),
                verificationStartedAt: 100,
                now: 100.5
            )
        )
    }

    @Test("full service rebuild still verifies the end-to-end probe")
    func serviceRebuildWaitsForProbe() {
        #expect(
            !XVFRecoveryVerification.isSatisfied(
                action: .rebuildClientService,
                reason: .serviceFailure,
                decision: .init(state: .healthyIdle, reason: .none),
                runtime: runtime(callback: 100.1),
                loopback: .init(
                    deviceAvailable: true,
                    deviceUID: "virtual.microphone.test",
                    probeRunning: false
                ),
                verificationStartedAt: 100,
                now: 100.5
            )
        )
    }

    @Test("a verification timeout cannot retry in the same health tick")
    func timeoutSuppressesSameTickRetry() {
        #expect(
            !XVFRecoveryVerification.shouldAttemptRecovery(
                reason: .rendererCallbackStalled,
                hasPendingVerification: false,
                verificationTimedOutThisTick: true
            )
        )
        #expect(
            XVFRecoveryVerification.shouldAttemptRecovery(
                reason: .rendererCallbackStalled,
                hasPendingVerification: false,
                verificationTimedOutThisTick: false
            )
        )
    }

    @Test("monitor warning requests probe maintenance while the data plane is healthy")
    func monitorWarningRequestsMaintenance() {
        let decision = XVFHealthDecision(
            state: .healthyIdle,
            reason: .none,
            warnings: [.loopbackProbeUnavailable]
        )
        #expect(
            XVFRecoveryVerification.recoverableReason(for: decision)
                == .loopbackProbeStalled
        )
        #expect(
            XVFRecoveryVerification.shouldAttemptRecovery(
                reason: XVFRecoveryVerification.recoverableReason(
                    for: decision
                ),
                hasPendingVerification: false,
                verificationTimedOutThisTick: false
            )
        )
    }

    @Test("startup grace suppresses probe maintenance only")
    func startupGraceSuppressesProbeMaintenance() {
        let probeWarning = XVFHealthDecision(
            state: .healthyIdle,
            reason: .none,
            warnings: [.loopbackProbeUnavailable]
        )
        #expect(
            XVFRecoveryVerification.recoverableReason(
                for: probeWarning,
                allowLoopbackProbeRecovery: false
            ) == nil
        )

        let rendererFailure = XVFHealthDecision(
            state: .degraded,
            reason: .rendererStopped,
            warnings: [.loopbackProbeUnavailable]
        )
        #expect(
            XVFRecoveryVerification.recoverableReason(
                for: rendererFailure,
                allowLoopbackProbeRecovery: false
            ) == .rendererStopped
        )
    }

    @Test("data-plane recovery takes priority over monitor maintenance")
    func dataPlaneRecoveryTakesPriority() {
        let decision = XVFHealthDecision(
            state: .degraded,
            reason: .rendererCallbackStalled,
            warnings: [.loopbackProbeUnavailable]
        )
        #expect(
            XVFRecoveryVerification.recoverableReason(for: decision)
                == .rendererCallbackStalled
        )
    }

    @Test("probe maintenance does not publish whole-chain recovering")
    func probeMaintenanceKeepsDataPlaneState() {
        let decision = XVFHealthDecision(
            state: .active,
            reason: .none,
            warnings: [.loopbackProbeUnavailable]
        )
        #expect(
            XVFRecoveryVerification.publishedState(
                decision: decision,
                pendingAction: .restartLoopbackProbe
            ) == .active
        )
        #expect(
            XVFRecoveryVerification.publishedState(
                decision: decision,
                pendingAction: .rebuildOutputGraph
            ) == .recovering
        )
    }

    @Test("probe restart verifies from a new callback even while source is offline")
    func probeRestartVerifiesIndependently() {
        let sourceOffline = XVFHealthDecision(
            state: .unavailable,
            reason: .sourceOffline,
            warnings: [.loopbackProbeUnavailable]
        )
        #expect(
            XVFRecoveryVerification.isSatisfied(
                action: .restartLoopbackProbe,
                reason: .loopbackProbeStalled,
                decision: sourceOffline,
                runtime: runtime(callback: 99),
                loopback: loopback(callback: 100.2),
                verificationStartedAt: 100,
                now: 100.5
            )
        )
    }

    private func runtime(
        callback: TimeInterval
    ) -> XVFRuntimeHealthObservation {
        XVFRuntimeHealthObservation(
            packet: .init(),
            sourceSignal: .init(),
            render: .init(
                engineRunning: true,
                lastCallbackUptime: callback
            ),
            rendererRestarts: 0,
            rendererRestartFailures: 0,
            failure: nil
        )
    }

    private func loopback(
        callback: TimeInterval,
        active: TimeInterval? = nil
    ) -> XVFLoopbackHealth {
        XVFLoopbackHealth(
            deviceAvailable: true,
            deviceUID: "virtual.microphone.test",
            probeRunning: true,
            signal: XVFSignalLevel(
                lastCallbackUptime: callback,
                lastActiveUptime: active
            )
        )
    }
}
