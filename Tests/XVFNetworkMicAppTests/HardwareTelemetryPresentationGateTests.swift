import Foundation
import Testing
import XVFNetworkBridgeCore

@testable import XVFNetworkMicApp

@Suite("XVF dashboard presentation gate")
struct HardwareTelemetryPresentationGateTests {
    @Test("captured freshness does not expire between one hertz frames")
    func presentationSampleFreezesFreshness() {
        let telemetry = XVFHardwareTelemetrySnapshot(receivedUptime: 10)
        let sample = XVFHardwareTelemetryPresentationSample(
            telemetry: telemetry,
            capturedUptime: 10.125
        )

        #expect(sample.freshness == .fresh)
        #expect(sample.ageMilliseconds == 125)
        #expect(
            sample.telemetry.freshness(nowUptime: 11.125) == .stale
        )
        #expect(sample.freshness == .fresh)
    }

    @Test("hidden dashboard publishes no periodic values")
    func hiddenDashboardPublishesNothing() {
        var gate = XVFDashboardPresentationGate(
            maximumFrequencyHz: 1
        )

        let regular = gate.shouldPresent(nowUptime: 0)
        let urgent = gate.shouldPresent(
            nowUptime: 1,
            bypassRateLimit: true
        )

        #expect(!regular)
        #expect(!urgent)
    }

    @Test("10 Hz input is presented at 1 Hz while visible")
    func limitsTenHertzInput() {
        var gate = XVFDashboardPresentationGate(
            maximumFrequencyHz: 1
        )
        gate.setPresentationEnabled(true)
        var presented = 0

        for index in 0..<20 {
            if gate.shouldPresent(nowUptime: 0.01 + Double(index) * 0.1) {
                presented += 1
            }
        }

        #expect(presented == 2)
    }

    @Test("discrete transitions bypass rate only while visible")
    func discreteTransitionsAreImmediateOnlyWhenVisible() {
        var gate = XVFDashboardPresentationGate(
            maximumFrequencyHz: 1
        )
        gate.setPresentationEnabled(true)

        let first = gate.shouldPresent(nowUptime: 1.01)
        let rateLimited = gate.shouldPresent(nowUptime: 1.11)
        let transition = gate.shouldPresent(
            nowUptime: 1.12,
            bypassRateLimit: true
        )
        let limitedAgain = gate.shouldPresent(nowUptime: 1.13)
        gate.setPresentationEnabled(false)
        let hiddenTransition = gate.shouldPresent(
            nowUptime: 1.14,
            bypassRateLimit: true
        )

        #expect(first)
        #expect(!rateLimited)
        #expect(transition)
        #expect(!limitedAgain)
        #expect(!hiddenTransition)
    }

    @Test("showing again allows an immediate fresh presentation")
    func reopeningAllowsImmediatePresentation() {
        var gate = XVFDashboardPresentationGate(
            maximumFrequencyHz: 1
        )
        gate.setPresentationEnabled(true)

        let first = gate.shouldPresent(nowUptime: 2.01)
        let limited = gate.shouldPresent(nowUptime: 2.02)
        gate.setPresentationEnabled(false)
        gate.setPresentationEnabled(true)
        let afterReopen = gate.shouldPresent(nowUptime: 2.03)

        #expect(first)
        #expect(!limited)
        #expect(afterReopen)
    }
}
