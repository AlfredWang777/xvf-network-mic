import Foundation
import Testing
import XVFNetworkBridgeCore

@testable import XVFNetworkMicApp

@Suite("XVF hardware speech presentation filter")
struct HardwareSpeechPresentationFilterTests {
    @Test("active needs 300 milliseconds of continuous fresh evidence")
    func activeConfirmation() {
        var filter = XVFHardwareSpeechPresentationFilter()

        #expect(update(&filter, .inactive, at: 0) == .unknown)
        #expect(update(&filter, .inactive, at: 0.5) == .inactive)
        #expect(update(&filter, .active, at: 1.0) == .inactive)
        #expect(update(&filter, .active, at: 1.299) == .inactive)
        #expect(update(&filter, .active, at: 1.3) == .active)
    }

    @Test("a short active cluster never lights the speech indicator")
    func rejectsShortActiveCluster() {
        var filter = XVFHardwareSpeechPresentationFilter()

        #expect(update(&filter, .inactive, at: 0) == .unknown)
        #expect(update(&filter, .inactive, at: 0.5) == .inactive)
        #expect(update(&filter, .active, at: 1.0) == .inactive)
        #expect(update(&filter, .active, at: 1.2) == .inactive)
        #expect(update(&filter, .inactive, at: 1.21) == .inactive)
        #expect(update(&filter, .active, at: 2.0) == .inactive)
    }

    @Test("inactive needs 500 milliseconds after confirmed speech")
    func inactiveConfirmation() {
        var filter = XVFHardwareSpeechPresentationFilter()

        #expect(update(&filter, .active, at: 0) == .unknown)
        #expect(update(&filter, .active, at: 0.3) == .active)
        #expect(update(&filter, .inactive, at: 0.4) == .active)
        #expect(update(&filter, .inactive, at: 0.899) == .active)
        #expect(update(&filter, .inactive, at: 0.9) == .inactive)
    }

    @Test("unknown or non-fresh telemetry clears stale presentation immediately")
    func unknownAndFreshnessAreFailSafe() {
        var filter = XVFHardwareSpeechPresentationFilter()

        #expect(update(&filter, .active, at: 0) == .unknown)
        #expect(update(&filter, .active, at: 0.3) == .active)
        #expect(
            update(&filter, .active, freshness: .stale, at: 0.31)
                == .unknown
        )

        #expect(update(&filter, .active, at: 1.0) == .unknown)
        #expect(update(&filter, .active, at: 1.299) == .unknown)
        #expect(update(&filter, .active, at: 1.3) == .active)
        #expect(update(&filter, .unknown, at: 1.31) == .unknown)
    }

    @Test("clock regression discards prior timing evidence")
    func clockRegressionResetsCandidate() {
        var filter = XVFHardwareSpeechPresentationFilter()

        #expect(update(&filter, .active, at: 10) == .unknown)
        #expect(update(&filter, .active, at: 10.2) == .unknown)
        #expect(update(&filter, .active, at: 1) == .unknown)
        #expect(update(&filter, .active, at: 1.299) == .unknown)
        #expect(update(&filter, .active, at: 1.3) == .active)
    }

    private func update(
        _ filter: inout XVFHardwareSpeechPresentationFilter,
        _ state: XVFHardwareSpeechState,
        freshness: XVFHardwareTelemetryFreshness = .fresh,
        at uptime: TimeInterval
    ) -> XVFHardwareSpeechState {
        filter.update(
            rawState: state,
            freshness: freshness,
            nowUptime: uptime
        )
    }
}
