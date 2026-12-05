import Foundation
import XVFCanonicalProtocol
import XVFNetworkBridgeCore

/// Rejects callbacks that were queued by a stopped or superseded client.
struct XVFServiceCallbackGeneration: Sendable {
    private var current: UInt64 = 0

    mutating func begin() -> UInt64 {
        current &+= 1
        return current
    }

    mutating func invalidate() {
        current &+= 1
    }

    func accepts(_ candidate: UInt64) -> Bool {
        candidate == current
    }
}

/// The compact portion of a health snapshot that can change the menu-bar
/// presentation, a notification, or the mute state.
///
/// Signal levels and continuously changing ages are intentionally excluded.
/// They belong to the on-demand dashboard frame, not the always-on status UI.
struct XVFHealthStatusSignature: Sendable, Equatable {
    let state: XVFHealthState
    let reason: XVFHealthReason
    let warnings: [XVFHealthWarning]
    let recovery: XVFRecoveryHealth
    let outputMuted: Bool

    init(_ snapshot: XVFHealthSnapshot) {
        state = snapshot.state
        reason = snapshot.reason
        warnings = snapshot.warnings
        recovery = snapshot.recovery
        outputMuted = snapshot.outputMuted
    }
}

/// Filters the 2 Hz health stream before it reaches MainActor.
final class XVFHealthStatusEventRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var previousSignature: XVFHealthStatusSignature?

    func shouldForward(_ snapshot: XVFHealthSnapshot) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let signature = XVFHealthStatusSignature(snapshot)
        guard signature != previousSignature else { return false }
        previousSignature = signature
        return true
    }
}

struct XVFHardwareStatusEvent: Sendable, Equatable {
    let telemetry: XVFHardwareTelemetrySnapshot
    let speechState: XVFHardwareSpeechState
    let freshness: XVFHardwareTelemetryFreshness
    let speechChanged: Bool
    let freshnessChanged: Bool
}

/// Runs the raw 10 Hz VAD confirmation off MainActor and forwards only the
/// rare speech/freshness transitions needed by the status item.
final class XVFHardwareStatusEventRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var filter = XVFHardwareSpeechPresentationFilter()
    private var previousSpeechState: XVFHardwareSpeechState = .unknown
    private var previousFreshness: XVFHardwareTelemetryFreshness?

    func ingest(
        _ telemetry: XVFHardwareTelemetrySnapshot,
        nowUptime: TimeInterval
    ) -> XVFHardwareStatusEvent? {
        lock.lock()
        defer { lock.unlock() }

        let freshness = telemetry.freshness(nowUptime: nowUptime)
        let speechState = filter.update(
            rawState: telemetry.currentSpeechState(nowUptime: nowUptime),
            freshness: freshness,
            nowUptime: nowUptime
        )
        let speechChanged = speechState != previousSpeechState
        let freshnessChanged = freshness != previousFreshness
        guard speechChanged || freshnessChanged else { return nil }

        previousSpeechState = speechState
        previousFreshness = freshness
        return XVFHardwareStatusEvent(
            telemetry: telemetry,
            speechState: speechState,
            freshness: freshness,
            speechChanged: speechChanged,
            freshnessChanged: freshnessChanged
        )
    }
}
