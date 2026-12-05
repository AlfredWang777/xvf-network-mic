import Foundation
import XVFCanonicalProtocol
import XVFNetworkBridgeCore

/// Freezes freshness at the same moment as a low-rate dashboard snapshot.
/// Re-rendering that snapshot later must not reinterpret a healthy 10 Hz
/// stream as stale merely because the UI intentionally updates at 1 Hz.
struct XVFHardwareTelemetryPresentationSample: Sendable, Equatable {
    let telemetry: XVFHardwareTelemetrySnapshot
    let freshness: XVFHardwareTelemetryFreshness
    let ageMilliseconds: Int?

    init(
        telemetry: XVFHardwareTelemetrySnapshot,
        capturedUptime: TimeInterval
    ) {
        self.telemetry = telemetry
        freshness = telemetry.freshness(nowUptime: capturedUptime)
        ageMilliseconds = telemetry.ageMilliseconds(
            nowUptime: capturedUptime
        )
    }
}

/// Keeps the continuously running audio service independent from the optional
/// dashboard presentation layer.
///
/// When the dashboard is closed or miniaturized, periodic SwiftUI publication
/// is completely disabled. When it is visible, values are presented at a low
/// fixed rate. Important discrete state changes may bypass the rate limit, but
/// never the visibility gate.
struct XVFDashboardPresentationGate: Sendable {
    static let defaultMaximumFrequencyHz = 1.0

    private let minimumInterval: TimeInterval
    private var presentationEnabled = false
    private var lastPresentedUptime: TimeInterval?

    init(
        maximumFrequencyHz: Double = Self.defaultMaximumFrequencyHz
    ) {
        precondition(
            maximumFrequencyHz.isFinite && maximumFrequencyHz > 0,
            "maximumFrequencyHz must be finite and positive"
        )
        minimumInterval = 1 / maximumFrequencyHz
    }

    mutating func setPresentationEnabled(_ enabled: Bool) {
        guard presentationEnabled != enabled else { return }
        presentationEnabled = enabled
        reset()
    }

    mutating func shouldPresent(
        nowUptime: TimeInterval,
        bypassRateLimit: Bool = false
    ) -> Bool {
        guard presentationEnabled else { return false }
        guard nowUptime.isFinite, nowUptime >= 0 else {
            reset()
            return true
        }

        if bypassRateLimit {
            lastPresentedUptime = nowUptime
            return true
        }
        if let lastPresentedUptime,
            nowUptime >= lastPresentedUptime,
            nowUptime - lastPresentedUptime < minimumInterval
        {
            return false
        }
        lastPresentedUptime = nowUptime
        return true
    }

    mutating func reset() {
        lastPresentedUptime = nil
    }
}
