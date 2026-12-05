import Foundation
import Testing
@testable import XVFNetworkBridgeCore

@Suite("XVF end-to-end health reducer")
struct HealthReducerTests {
    @Test("fresh silent callbacks are healthy idle")
    func silentIsHealthy() {
        let decision = XVFHealthReducer.reduce(evidence(now: 10))
        #expect(decision.state == .healthyIdle)
        #expect(decision.reason == .none)
    }

    @Test("source and loopback activity are active")
    func active() {
        var value = evidence(now: 10)
        value.sourceSignal.lastActiveUptime = 9.95
        value.loopback.signal.lastActiveUptime = 9.98
        let decision = XVFHealthReducer.reduce(value)
        #expect(decision.state == .active)
    }

    @Test("UDP timeout is source offline and does not request Core Audio recovery")
    func sourceOffline() {
        var value = evidence(now: 10)
        value.packet.lastPacketUptime = 8
        let decision = XVFHealthReducer.reduce(value)
        #expect(decision.reason == .sourceOffline)
        let recovery = XVFRecoveryPolicy.evaluate(
            reason: decision.reason,
            nowUptime: 10,
            history: .init()
        )
        #expect(recovery.action == .none)
    }

    @Test("source activity without loopback activity degrades the sink")
    func sinkSilent() {
        var value = evidence(now: 10)
        value.sourceSignal.lastActiveUptime = 8.9
        value.loopback.signal.lastActiveUptime = nil
        let decision = XVFHealthReducer.reduce(value)
        #expect(decision.state == .degraded)
        #expect(decision.reason == .sourceActiveSinkSilent)
    }

    @Test("matched speech stays healthy after the room becomes quiet")
    func matchedSpeechThenQuiet() {
        var value = evidence(now: 15)
        value.sourceSignal.lastActiveUptime = 12.5
        value.loopback.signal.lastActiveUptime = 12.52
        let decision = XVFHealthReducer.reduce(value)
        #expect(decision.state == .healthyIdle)
        #expect(decision.reason == .none)
    }

    @Test("loopback older than the latest source does not hide sink silence")
    func staleLoopbackDoesNotCoverSource() {
        var value = evidence(now: 10)
        value.sourceSignal.lastActiveUptime = 8.9
        value.loopback.signal.lastActiveUptime = 8.8
        let decision = XVFHealthReducer.reduce(value)
        #expect(decision.state == .degraded)
        #expect(decision.reason == .sourceActiveSinkSilent)
    }

    @Test("intentional output mute is healthy and does not trigger sink recovery")
    func intentionalMuteIsHealthy() {
        var value = evidence(now: 10)
        value.sourceSignal.lastActiveUptime = 8.9
        value.loopback.probeRunning = false
        value.loopback.signal.lastCallbackUptime = nil
        value.loopback.signal.lastActiveUptime = nil
        value.render = XVFRenderHealth(
            engineRunning: true,
            lastCallbackUptime: 9.98,
            ring: XVFAudioRingSnapshot(
                levelSamples: 100,
                capacitySamples: 1_000,
                writtenSamples: 1_000,
                renderedFrames: 900,
                underrunFrames: 0,
                underrunCallbacks: 0,
                overrunSamples: 0,
                discardedSamples: 0,
                rateAdjustment: 1,
                muted: true
            )
        )
        let decision = XVFHealthReducer.reduce(value)
        #expect(decision.state == .healthyIdle)
        #expect(decision.reason == .none)
        #expect(decision.warnings.contains(.loopbackProbeUnavailable))
    }

    @Test("render stall remains a data-plane failure")
    func stalledLayers() {
        var render = evidence(now: 10)
        render.render.lastCallbackUptime = 8
        #expect(
            XVFHealthReducer.reduce(render).reason
                == .rendererCallbackStalled
        )

        var probe = evidence(now: 10)
        probe.loopback.signal.lastCallbackUptime = 8
        let probeDecision = XVFHealthReducer.reduce(probe)
        #expect(probeDecision.state == .healthyIdle)
        #expect(probeDecision.reason == .none)
        #expect(
            probeDecision.warnings.contains(.loopbackProbeUnavailable)
        )
    }

    @Test("stale loopback probe preserves live source activity as a warning")
    func staleProbeWithActiveSource() {
        var value = evidence(now: 10)
        value.sourceSignal.lastActiveUptime = 9.95
        value.loopback.signal.lastCallbackUptime = 8
        value.loopback.signal.lastActiveUptime = nil
        let decision = XVFHealthReducer.reduce(value)
        #expect(decision.state == .active)
        #expect(decision.reason == .none)
        #expect(decision.warnings.contains(.loopbackProbeUnavailable))
    }

    @Test("renderer failure takes priority over a stale monitor")
    func rendererFailureWithStaleProbe() {
        var value = evidence(now: 10)
        value.render.lastCallbackUptime = 8
        value.loopback.signal.lastCallbackUptime = 8
        let decision = XVFHealthReducer.reduce(value)
        #expect(decision.state == .degraded)
        #expect(decision.reason == .rendererCallbackStalled)
        #expect(decision.warnings.contains(.loopbackProbeUnavailable))
    }

    @Test("missing virtual microphone remains unavailable")
    func virtualMicrophoneMissing() {
        var value = evidence(now: 10)
        value.loopback.deviceAvailable = false
        let decision = XVFHealthReducer.reduce(value)
        #expect(decision.state == .unavailable)
        #expect(decision.reason == .virtualMicrophoneMissing)
    }

    @Test("disabled loopback probe does not override renderer health")
    func optionalLoopbackProbe() {
        var value = evidence(now: 10)
        value.loopback = .init()
        let decision = XVFHealthReducer.reduce(
            value,
            configuration: .init(loopbackProbeRequired: false)
        )
        #expect(decision.state == .healthyIdle)
        #expect(decision.reason == .none)
        #expect(!decision.warnings.contains(.loopbackProbeUnavailable))
    }

    @Test("monitor warnings update without state hysteresis")
    func monitorWarningBypassesStateHysteresis() {
        var stabilizer = XVFHealthStabilizer(observationsToCommit: 2)
        let healthy = XVFHealthDecision(state: .healthyIdle, reason: .none)
        let limited = XVFHealthDecision(
            state: .healthyIdle,
            reason: .none,
            warnings: [.loopbackProbeUnavailable]
        )
        _ = stabilizer.observe(healthy)
        let observed = stabilizer.observe(limited)
        #expect(observed.state == .healthyIdle)
        #expect(observed.warnings == [.loopbackProbeUnavailable])
    }

    @Test("per-app input selection does not warn about the system default")
    func ignoresSystemDefaultInput() {
        var value = evidence(now: 10)
        value.routing.defaultInputUID = "BuiltInMicrophoneDevice"
        let decision = XVFHealthReducer.reduce(value)
        #expect(decision.state == .healthyIdle)
        #expect(!decision.warnings.contains(.legacyDefaultInputMismatch))
    }

    @Test("state changes require consecutive observations")
    func hysteresis() {
        var stabilizer = XVFHealthStabilizer(observationsToCommit: 2)
        let healthy = XVFHealthDecision(state: .healthyIdle, reason: .none)
        let degraded = XVFHealthDecision(
            state: .degraded,
            reason: .rendererCallbackStalled
        )
        #expect(stabilizer.observe(healthy).state == .healthyIdle)
        #expect(stabilizer.observe(degraded).state == .healthyIdle)
        #expect(stabilizer.observe(healthy).state == .healthyIdle)
        #expect(stabilizer.observe(degraded).state == .healthyIdle)
        #expect(stabilizer.observe(degraded).state == .degraded)
    }

    @Test("snapshot JSON exposes ages and dB fields instead of raw counters only")
    func snapshotContract() throws {
        let value = evidence(now: 10)
        let snapshot = XVFHealthSnapshot(
            observedUptime: 10,
            state: .healthyIdle,
            reason: .none,
            packet: value.packet,
            sourceSignal: value.sourceSignal,
            render: value.render,
            loopback: value.loopback,
            routing: value.routing
        )
        let object = try #require(
            JSONSerialization.jsonObject(
                with: JSONEncoder().encode(snapshot)
            ) as? [String: Any]
        )
        #expect(object["lastPacketAgeMilliseconds"] != nil)
        #expect(object["sourceRMSDBFS"] != nil)
        #expect(object["renderCallbackAgeMilliseconds"] != nil)
        #expect(object["loopbackRMSDBFS"] != nil)
        #expect(object["outputMuted"] as? Bool == false)
    }

    private func evidence(now: TimeInterval) -> XVFHealthEvidence {
        XVFHealthEvidence(
            runningRequested: true,
            nowUptime: now,
            packet: XVFPacketHealth(
                lastPacketUptime: now - 0.02,
                packetsPerSecond: 50
            ),
            sourceSignal: XVFSignalLevel(
                lastCallbackUptime: now - 0.02
            ),
            render: XVFRenderHealth(
                engineRunning: true,
                lastCallbackUptime: now - 0.02
            ),
            loopback: XVFLoopbackHealth(
                deviceAvailable: true,
                deviceUID: "virtual.microphone.test",
                probeRunning: true,
                signal: XVFSignalLevel(
                    lastCallbackUptime: now - 0.02
                )
            ),
            routing: XVFRoutingHealth(
                defaultInputUID: "virtual.microphone.test"
            )
        )
    }
}
