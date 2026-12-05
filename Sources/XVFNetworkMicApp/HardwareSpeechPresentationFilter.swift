import Foundation
import XVFCanonicalProtocol
import XVFNetworkBridgeCore

/// Adds UI-only confirmation windows to the raw 10 Hz hardware speech state.
///
/// This filter must never be used to gate audio delivery or recovery. Unknown
/// or non-fresh telemetry is cleared immediately so the UI never presents an
/// old "speech active" claim after the metadata path is interrupted.
struct XVFHardwareSpeechPresentationFilter: Sendable {
    static let activeConfirmationSeconds: TimeInterval = 0.300
    static let inactiveConfirmationSeconds: TimeInterval = 0.500

    private(set) var presentedState: XVFHardwareSpeechState = .unknown

    private var candidateState: XVFHardwareSpeechState?
    private var candidateSinceUptime: TimeInterval?
    private var lastUpdateUptime: TimeInterval?

    mutating func update(
        rawState: XVFHardwareSpeechState,
        freshness: XVFHardwareTelemetryFreshness,
        nowUptime: TimeInterval
    ) -> XVFHardwareSpeechState {
        guard nowUptime.isFinite else {
            reset()
            return presentedState
        }

        if let lastUpdateUptime, nowUptime < lastUpdateUptime {
            // A monotonic clock should not move backwards. If a test clock or
            // future clock source does, discard all prior timing evidence.
            reset()
        }
        lastUpdateUptime = nowUptime

        guard freshness == .fresh, rawState != .unknown else {
            reset(nowUptime: nowUptime)
            return presentedState
        }

        guard rawState != presentedState else {
            candidateState = nil
            candidateSinceUptime = nil
            return presentedState
        }

        guard candidateState == rawState,
            let candidateSinceUptime
        else {
            candidateState = rawState
            self.candidateSinceUptime = nowUptime
            return presentedState
        }

        let requiredDuration: TimeInterval
        switch rawState {
        case .active:
            requiredDuration = Self.activeConfirmationSeconds
        case .inactive:
            requiredDuration = Self.inactiveConfirmationSeconds
        case .unknown:
            requiredDuration = 0
        }
        guard nowUptime - candidateSinceUptime >= requiredDuration else {
            return presentedState
        }

        presentedState = rawState
        candidateState = nil
        self.candidateSinceUptime = nil
        return presentedState
    }

    mutating func reset() {
        reset(nowUptime: nil)
    }

    private mutating func reset(nowUptime: TimeInterval?) {
        presentedState = .unknown
        candidateState = nil
        candidateSinceUptime = nil
        lastUpdateUptime = nowUptime
    }
}
