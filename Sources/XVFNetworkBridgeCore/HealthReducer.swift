import Foundation

public struct XVFHealthConfiguration: Sendable, Equatable {
    public var packetFreshSeconds: TimeInterval
    public var packetOfflineSeconds: TimeInterval
    public var callbackFreshSeconds: TimeInterval
    public var activityWindowSeconds: TimeInterval
    public var sourceToLoopbackAllowanceSeconds: TimeInterval
    public var loopbackProbeRequired: Bool
    public var minimumPacketsPerSecond: Double
    public var maximumPacketsPerSecond: Double

    public init(
        packetFreshSeconds: TimeInterval = 0.250,
        packetOfflineSeconds: TimeInterval = 1.0,
        callbackFreshSeconds: TimeInterval = 1.0,
        activityWindowSeconds: TimeInterval = 0.200,
        sourceToLoopbackAllowanceSeconds: TimeInterval = 1.0,
        loopbackProbeRequired: Bool = true,
        minimumPacketsPerSecond: Double = 45,
        maximumPacketsPerSecond: Double = 55
    ) {
        self.packetFreshSeconds = packetFreshSeconds
        self.packetOfflineSeconds = packetOfflineSeconds
        self.callbackFreshSeconds = callbackFreshSeconds
        self.activityWindowSeconds = activityWindowSeconds
        self.sourceToLoopbackAllowanceSeconds = sourceToLoopbackAllowanceSeconds
        self.loopbackProbeRequired = loopbackProbeRequired
        self.minimumPacketsPerSecond = minimumPacketsPerSecond
        self.maximumPacketsPerSecond = maximumPacketsPerSecond
    }
}

public struct XVFHealthEvidence: Sendable, Equatable {
    public var runningRequested: Bool
    public var starting: Bool
    public var nowUptime: TimeInterval
    public var packet: XVFPacketHealth
    public var sourceSignal: XVFSignalLevel
    public var render: XVFRenderHealth
    public var loopback: XVFLoopbackHealth
    public var routing: XVFRoutingHealth

    public init(
        runningRequested: Bool,
        starting: Bool = false,
        nowUptime: TimeInterval,
        packet: XVFPacketHealth,
        sourceSignal: XVFSignalLevel,
        render: XVFRenderHealth,
        loopback: XVFLoopbackHealth,
        routing: XVFRoutingHealth
    ) {
        self.runningRequested = runningRequested
        self.starting = starting
        self.nowUptime = nowUptime
        self.packet = packet
        self.sourceSignal = sourceSignal
        self.render = render
        self.loopback = loopback
        self.routing = routing
    }
}

public struct XVFHealthDecision: Sendable, Equatable {
    public let state: XVFHealthState
    public let reason: XVFHealthReason
    public let warnings: [XVFHealthWarning]

    public init(
        state: XVFHealthState,
        reason: XVFHealthReason,
        warnings: [XVFHealthWarning] = []
    ) {
        self.state = state
        self.reason = reason
        self.warnings = warnings
    }
}

public enum XVFHealthReducer {
    public static func reduce(
        _ evidence: XVFHealthEvidence,
        configuration: XVFHealthConfiguration = .init()
    ) -> XVFHealthDecision {
        guard evidence.runningRequested else {
            return .init(state: .stopped, reason: .none)
        }
        if evidence.starting {
            return .init(state: .starting, reason: .awaitingPackets)
        }

        var warnings = routingWarnings(evidence.routing)
            + packetWarnings(evidence.packet, configuration: configuration)

        guard !configuration.loopbackProbeRequired
            || evidence.loopback.deviceAvailable else {
            return .init(
                state: .unavailable,
                reason: .virtualMicrophoneMissing,
                warnings: warnings
            )
        }
        let loopbackProbeFresh = !configuration.loopbackProbeRequired
            || evidence.loopback.probeRunning
            && isFresh(
                evidence.loopback.signal.lastCallbackUptime,
                now: evidence.nowUptime,
                maximumAge: configuration.callbackFreshSeconds
            )
        if !loopbackProbeFresh {
            warnings.append(.loopbackProbeUnavailable)
        }
        guard let lastPacket = evidence.packet.lastPacketUptime else {
            return .init(
                state: .unknown,
                reason: .insufficientEvidence,
                warnings: warnings
            )
        }
        let packetAge = evidence.nowUptime - lastPacket
        if packetAge > configuration.packetOfflineSeconds {
            return .init(
                state: .unavailable,
                reason: .sourceOffline,
                warnings: warnings
            )
        }
        if packetAge > configuration.packetFreshSeconds {
            return .init(
                state: .degraded,
                reason: .packetDelayed,
                warnings: warnings
            )
        }
        guard evidence.render.engineRunning else {
            return .init(
                state: .degraded,
                reason: .rendererStopped,
                warnings: warnings
            )
        }
        guard isFresh(
            evidence.render.lastCallbackUptime,
            now: evidence.nowUptime,
            maximumAge: configuration.callbackFreshSeconds
        ) else {
            return .init(
                state: .degraded,
                reason: .rendererCallbackStalled,
                warnings: warnings
            )
        }

        if evidence.render.ring.muted {
            return .init(
                state: .healthyIdle,
                reason: .none,
                warnings: warnings
            )
        }

        let sourceActive = isFresh(
            evidence.sourceSignal.lastActiveUptime,
            now: evidence.nowUptime,
            maximumAge: configuration.activityWindowSeconds
        )
        let sourceRecentlyActive = isFresh(
            evidence.sourceSignal.lastActiveUptime,
            now: evidence.nowUptime,
            maximumAge: configuration.callbackFreshSeconds
                + configuration.sourceToLoopbackAllowanceSeconds
        )
        if !configuration.loopbackProbeRequired {
            return .init(
                state: sourceActive ? .active : .healthyIdle,
                reason: .none,
                warnings: warnings
            )
        }
        guard loopbackProbeFresh else {
            return .init(
                state: sourceActive ? .active : .healthyIdle,
                reason: .none,
                warnings: warnings
            )
        }
        let loopbackActive = isFresh(
            evidence.loopback.signal.lastActiveUptime,
            now: evidence.nowUptime,
            maximumAge: configuration.activityWindowSeconds
                + configuration.sourceToLoopbackAllowanceSeconds
        )
        let loopbackCoveredLatestSource: Bool
        if let sourceActiveAt = evidence.sourceSignal.lastActiveUptime,
           let loopbackActiveAt = evidence.loopback.signal.lastActiveUptime {
            loopbackCoveredLatestSource = loopbackActiveAt >= sourceActiveAt
        } else {
            loopbackCoveredLatestSource = false
        }
        if sourceRecentlyActive && !loopbackCoveredLatestSource,
           let sourceActiveAt = evidence.sourceSignal.lastActiveUptime,
           evidence.nowUptime - sourceActiveAt
                >= configuration.sourceToLoopbackAllowanceSeconds {
            return .init(
                state: .degraded,
                reason: .sourceActiveSinkSilent,
                warnings: warnings
            )
        }
        if sourceActive && loopbackActive {
            return .init(state: .active, reason: .none, warnings: warnings)
        }
        return .init(state: .healthyIdle, reason: .none, warnings: warnings)
    }

    private static func isFresh(
        _ instant: TimeInterval?,
        now: TimeInterval,
        maximumAge: TimeInterval
    ) -> Bool {
        guard let instant else { return false }
        return now >= instant && now - instant <= maximumAge
    }

    private static func packetWarnings(
        _ packet: XVFPacketHealth,
        configuration: XVFHealthConfiguration
    ) -> [XVFHealthWarning] {
        let expectedRange = (
            configuration.minimumPacketsPerSecond
                ... configuration.maximumPacketsPerSecond
        )
        guard packet.packetsPerSecond > 0,
              !expectedRange.contains(packet.packetsPerSecond) else {
            return []
        }
        return [.packetRateOutsideExpectedRange]
    }

    private static func routingWarnings(
        _ routing: XVFRoutingHealth
    ) -> [XVFHealthWarning] {
        var warnings: [XVFHealthWarning] = []
        if let expected = routing.expectedDefaultOutputUID,
           routing.defaultOutputUID != expected {
            warnings.append(.defaultOutputChanged)
        }
        if let expected = routing.expectedDefaultSystemOutputUID,
           routing.defaultSystemOutputUID != expected {
            warnings.append(.defaultSystemOutputChanged)
        }
        return warnings
    }
}
