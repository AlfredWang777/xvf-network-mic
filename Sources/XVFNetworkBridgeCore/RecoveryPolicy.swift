import Foundation

public struct XVFRecoveryConfiguration: Sendable, Equatable {
    public var backoffSeconds: [TimeInterval]
    public var maximumAttemptsPerWindow: Int
    public var attemptWindowSeconds: TimeInterval
    public var circuitOpenSeconds: TimeInterval

    public init(
        backoffSeconds: [TimeInterval] = [1, 2, 4, 8, 30],
        maximumAttemptsPerWindow: Int = 5,
        attemptWindowSeconds: TimeInterval = 600,
        circuitOpenSeconds: TimeInterval = 300
    ) {
        self.backoffSeconds = backoffSeconds.isEmpty ? [1] : backoffSeconds
        self.maximumAttemptsPerWindow = max(1, maximumAttemptsPerWindow)
        self.attemptWindowSeconds = max(1, attemptWindowSeconds)
        self.circuitOpenSeconds = max(1, circuitOpenSeconds)
    }
}

public struct XVFRecoveryHistory: Sendable, Equatable {
    public var attemptUptimes: [TimeInterval]
    public var retryAfterUptime: TimeInterval?
    public var circuitOpenUntilUptime: TimeInterval?

    public init(
        attemptUptimes: [TimeInterval] = [],
        retryAfterUptime: TimeInterval? = nil,
        circuitOpenUntilUptime: TimeInterval? = nil
    ) {
        self.attemptUptimes = attemptUptimes
        self.retryAfterUptime = retryAfterUptime
        self.circuitOpenUntilUptime = circuitOpenUntilUptime
    }
}

public struct XVFRecoveryDecision: Sendable, Equatable {
    public let action: XVFRecoveryAction
    public let result: XVFRecoveryResult
    public let history: XVFRecoveryHistory

    public init(
        action: XVFRecoveryAction,
        result: XVFRecoveryResult,
        history: XVFRecoveryHistory
    ) {
        self.action = action
        self.result = result
        self.history = history
    }
}

public enum XVFRecoveryPolicy {
    public static func evaluate(
        reason: XVFHealthReason,
        nowUptime: TimeInterval,
        history inputHistory: XVFRecoveryHistory,
        manual: Bool = false,
        configuration: XVFRecoveryConfiguration = .init()
    ) -> XVFRecoveryDecision {
        var history = inputHistory
        history.attemptUptimes.removeAll {
            nowUptime - $0 > configuration.attemptWindowSeconds
        }

        if let openUntil = history.circuitOpenUntilUptime,
           nowUptime >= openUntil {
            history = .init()
        }

        if manual {
            history.retryAfterUptime = nil
            history.circuitOpenUntilUptime = nil
            history.attemptUptimes.append(nowUptime)
            return .init(
                action: .manualRepair,
                result: .inProgress,
                history: history
            )
        }
        guard let action = automaticAction(for: reason) else {
            return .init(
                action: .none,
                result: .neverAttempted,
                history: history
            )
        }
        if let openUntil = history.circuitOpenUntilUptime,
           nowUptime < openUntil {
            return .init(
                action: .none,
                result: .circuitOpen,
                history: history
            )
        }
        if let retryAfter = history.retryAfterUptime,
           nowUptime < retryAfter {
            return .init(
                action: .none,
                result: .suppressedByBackoff,
                history: history
            )
        }
        if history.attemptUptimes.count
            >= configuration.maximumAttemptsPerWindow {
            history.circuitOpenUntilUptime =
                nowUptime + configuration.circuitOpenSeconds
            return .init(
                action: .none,
                result: .circuitOpen,
                history: history
            )
        }

        let attemptIndex = min(
            history.attemptUptimes.count,
            configuration.backoffSeconds.count - 1
        )
        history.attemptUptimes.append(nowUptime)
        history.retryAfterUptime =
            nowUptime + configuration.backoffSeconds[attemptIndex]
        return .init(action: action, result: .inProgress, history: history)
    }

    private static func automaticAction(
        for reason: XVFHealthReason
    ) -> XVFRecoveryAction? {
        switch reason {
        case .loopbackProbeStalled:
            .restartLoopbackProbe
        case .rendererStopped,
             .rendererCallbackStalled,
             .sourceActiveSinkSilent,
             .outputRouteChanged:
            .rebuildOutputGraph
        case .serviceFailure:
            .rebuildClientService
        case .none,
             .awaitingPackets,
             .insufficientEvidence,
             .packetDelayed,
             .sourceOffline,
             .virtualMicrophoneMissing:
            nil
        }
    }
}
