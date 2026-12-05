import Testing
@testable import XVFNetworkBridgeCore

@Suite("XVF recovery policy")
struct RecoveryPolicyTests {
    @Test("recovery action matches the failing layer")
    func actions() {
        #expect(
            evaluate(.loopbackProbeStalled).action == .restartLoopbackProbe
        )
        #expect(
            evaluate(.rendererCallbackStalled).action == .rebuildOutputGraph
        )
        #expect(evaluate(.sourceOffline).action == .none)
    }

    @Test("fake monotonic time verifies backoff")
    func backoff() {
        let config = XVFRecoveryConfiguration(
            backoffSeconds: [1, 2],
            maximumAttemptsPerWindow: 5
        )
        let first = XVFRecoveryPolicy.evaluate(
            reason: .rendererStopped,
            nowUptime: 10,
            history: .init(),
            configuration: config
        )
        #expect(first.action == .rebuildOutputGraph)
        let blocked = XVFRecoveryPolicy.evaluate(
            reason: .rendererStopped,
            nowUptime: 10.5,
            history: first.history,
            configuration: config
        )
        #expect(blocked.result == .suppressedByBackoff)
        let second = XVFRecoveryPolicy.evaluate(
            reason: .rendererStopped,
            nowUptime: 11,
            history: first.history,
            configuration: config
        )
        #expect(second.action == .rebuildOutputGraph)
        #expect(second.history.retryAfterUptime == 13)
    }

    @Test("circuit breaker prevents restart storms and manual repair remains available")
    func circuitBreaker() {
        let config = XVFRecoveryConfiguration(
            backoffSeconds: [0],
            maximumAttemptsPerWindow: 2,
            attemptWindowSeconds: 600,
            circuitOpenSeconds: 300
        )
        let first = XVFRecoveryPolicy.evaluate(
            reason: .rendererStopped,
            nowUptime: 1,
            history: .init(),
            configuration: config
        )
        let second = XVFRecoveryPolicy.evaluate(
            reason: .rendererStopped,
            nowUptime: 2,
            history: first.history,
            configuration: config
        )
        let open = XVFRecoveryPolicy.evaluate(
            reason: .rendererStopped,
            nowUptime: 3,
            history: second.history,
            configuration: config
        )
        #expect(open.result == .circuitOpen)
        let manual = XVFRecoveryPolicy.evaluate(
            reason: .rendererStopped,
            nowUptime: 4,
            history: open.history,
            manual: true,
            configuration: config
        )
        #expect(manual.action == .manualRepair)
    }

    @Test("circuit breaker permits one half-open attempt after cooldown")
    func circuitBreakerHalfOpenAttempt() {
        let config = XVFRecoveryConfiguration(
            backoffSeconds: [0],
            maximumAttemptsPerWindow: 1,
            attemptWindowSeconds: 600,
            circuitOpenSeconds: 30
        )
        let first = XVFRecoveryPolicy.evaluate(
            reason: .loopbackProbeStalled,
            nowUptime: 1,
            history: .init(),
            configuration: config
        )
        let open = XVFRecoveryPolicy.evaluate(
            reason: .loopbackProbeStalled,
            nowUptime: 2,
            history: first.history,
            configuration: config
        )
        let halfOpen = XVFRecoveryPolicy.evaluate(
            reason: .loopbackProbeStalled,
            nowUptime: 32,
            history: open.history,
            configuration: config
        )

        #expect(open.result == .circuitOpen)
        #expect(halfOpen.action == .restartLoopbackProbe)
        #expect(halfOpen.result == .inProgress)
        #expect(halfOpen.history.attemptUptimes == [32])
    }

    private func evaluate(_ reason: XVFHealthReason) -> XVFRecoveryDecision {
        XVFRecoveryPolicy.evaluate(
            reason: reason,
            nowUptime: 1,
            history: .init()
        )
    }
}
