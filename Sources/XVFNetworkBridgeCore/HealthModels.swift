import Foundation

public enum XVFHealthState: String, Sendable, Codable, Equatable {
    case stopped
    case starting
    case healthyIdle
    case active
    case degraded
    case recovering
    case unavailable
    case unknown
}

public enum XVFHealthReason: String, Sendable, Codable, Equatable, CaseIterable {
    case none
    case awaitingPackets
    case insufficientEvidence
    case packetDelayed
    case sourceOffline
    case rendererStopped
    case rendererCallbackStalled
    case loopbackProbeStalled
    case sourceActiveSinkSilent
    case virtualMicrophoneMissing = "blackHoleMissing"
    case outputRouteChanged
    case serviceFailure
}

public enum XVFHealthWarning: String, Sendable, Codable, Equatable {
    case legacyDefaultInputMismatch = "defaultInputNotBlackHole"
    case defaultOutputChanged
    case defaultSystemOutputChanged
    case packetRateOutsideExpectedRange
    case loopbackProbeUnavailable
}

public enum XVFRecoveryAction: String, Sendable, Codable, Equatable {
    case none
    case restartLoopbackProbe
    case rebuildOutputGraph
    case rebuildClientService
    case manualRepair
}

public enum XVFRecoveryResult: String, Sendable, Codable, Equatable {
    case neverAttempted
    case inProgress
    case verified
    case failed
    case suppressedByBackoff
    case circuitOpen
}

public struct XVFSignalLevel: Sendable, Codable, Equatable {
    public var rms: Double
    public var peak: Double
    public var zeroFraction: Double
    public var lastCallbackUptime: TimeInterval?
    public var lastActiveUptime: TimeInterval?

    public init(
        rms: Double = 0,
        peak: Double = 0,
        zeroFraction: Double = 1,
        lastCallbackUptime: TimeInterval? = nil,
        lastActiveUptime: TimeInterval? = nil
    ) {
        self.rms = rms
        self.peak = peak
        self.zeroFraction = zeroFraction
        self.lastCallbackUptime = lastCallbackUptime
        self.lastActiveUptime = lastActiveUptime
    }

    public var rmsDBFS: Double {
        guard rms > 0 else { return -100 }
        return max(-100, 20 * log10(rms))
    }

    public var peakDBFS: Double {
        guard peak > 0 else { return -100 }
        return max(-100, 20 * log10(peak))
    }
}

public struct XVFPacketHealth: Sendable, Codable, Equatable {
    public var senderAddress: String?
    public var deviceID: String?
    public var bootID: String?
    public var lastPacketUptime: TimeInterval?
    public var packetsPerSecond: Double
    public var invalidDatagrams: Int
    public var lostPackets: Int
    public var reorderedPackets: Int
    public var latePackets: Int

    public init(
        senderAddress: String? = nil,
        deviceID: String? = nil,
        bootID: String? = nil,
        lastPacketUptime: TimeInterval? = nil,
        packetsPerSecond: Double = 0,
        invalidDatagrams: Int = 0,
        lostPackets: Int = 0,
        reorderedPackets: Int = 0,
        latePackets: Int = 0
    ) {
        self.senderAddress = senderAddress
        self.deviceID = deviceID
        self.bootID = bootID
        self.lastPacketUptime = lastPacketUptime
        self.packetsPerSecond = packetsPerSecond
        self.invalidDatagrams = invalidDatagrams
        self.lostPackets = lostPackets
        self.reorderedPackets = reorderedPackets
        self.latePackets = latePackets
    }
}

public struct XVFRenderHealth: Sendable, Codable, Equatable {
    public var engineRunning: Bool
    public var lastCallbackUptime: TimeInterval?
    public var ring: XVFAudioRingSnapshot

    public init(
        engineRunning: Bool = false,
        lastCallbackUptime: TimeInterval? = nil,
        ring: XVFAudioRingSnapshot = .empty
    ) {
        self.engineRunning = engineRunning
        self.lastCallbackUptime = lastCallbackUptime
        self.ring = ring
    }
}

public struct XVFLoopbackHealth: Sendable, Codable, Equatable {
    public var deviceAvailable: Bool
    public var deviceUID: String?
    public var deviceID: UInt32?
    public var probeRunning: Bool
    public var signal: XVFSignalLevel

    public init(
        deviceAvailable: Bool = false,
        deviceUID: String? = nil,
        deviceID: UInt32? = nil,
        probeRunning: Bool = false,
        signal: XVFSignalLevel = .init()
    ) {
        self.deviceAvailable = deviceAvailable
        self.deviceUID = deviceUID
        self.deviceID = deviceID
        self.probeRunning = probeRunning
        self.signal = signal
    }
}

public struct XVFRoutingHealth: Sendable, Codable, Equatable {
    public var defaultInputUID: String?
    public var defaultOutputUID: String?
    public var defaultSystemOutputUID: String?
    public var expectedVirtualMicrophoneUID: String
    public var expectedDefaultOutputUID: String?
    public var expectedDefaultSystemOutputUID: String?

    public init(
        defaultInputUID: String? = nil,
        defaultOutputUID: String? = nil,
        defaultSystemOutputUID: String? = nil,
        expectedVirtualMicrophoneUID: String = "",
        expectedDefaultOutputUID: String? = nil,
        expectedDefaultSystemOutputUID: String? = nil
    ) {
        self.defaultInputUID = defaultInputUID
        self.defaultOutputUID = defaultOutputUID
        self.defaultSystemOutputUID = defaultSystemOutputUID
        self.expectedVirtualMicrophoneUID = expectedVirtualMicrophoneUID
        self.expectedDefaultOutputUID = expectedDefaultOutputUID
        self.expectedDefaultSystemOutputUID = expectedDefaultSystemOutputUID
    }

    enum CodingKeys: String, CodingKey {
        case defaultInputUID
        case defaultOutputUID
        case defaultSystemOutputUID
        case expectedVirtualMicrophoneUID = "expectedBlackHoleUID"
        case expectedDefaultOutputUID
        case expectedDefaultSystemOutputUID
    }
}

public struct XVFRecoveryHealth: Sendable, Codable, Equatable {
    public var action: XVFRecoveryAction
    public var result: XVFRecoveryResult
    public var attempts: Int
    public var lastDurationMilliseconds: Int?
    public var retryAfterUptime: TimeInterval?

    public init(
        action: XVFRecoveryAction = .none,
        result: XVFRecoveryResult = .neverAttempted,
        attempts: Int = 0,
        lastDurationMilliseconds: Int? = nil,
        retryAfterUptime: TimeInterval? = nil
    ) {
        self.action = action
        self.result = result
        self.attempts = attempts
        self.lastDurationMilliseconds = lastDurationMilliseconds
        self.retryAfterUptime = retryAfterUptime
    }
}

public struct XVFHealthSnapshot: Sendable, Codable, Equatable {
    public let schema: String
    public let version: Int
    public let timestampUTC: String
    public let observedUptime: TimeInterval
    public var state: XVFHealthState
    public var reason: XVFHealthReason
    public var warnings: [XVFHealthWarning]
    public var packet: XVFPacketHealth
    public var sourceSignal: XVFSignalLevel
    public var render: XVFRenderHealth
    public var loopback: XVFLoopbackHealth
    public var routing: XVFRoutingHealth
    public var recovery: XVFRecoveryHealth
    public let lastPacketAgeMilliseconds: Int?
    public let sourceRMSDBFS: Double
    public let sourcePeakDBFS: Double
    public let sourceLastActiveAgeMilliseconds: Int?
    public let renderCallbackAgeMilliseconds: Int?
    public let loopbackCallbackAgeMilliseconds: Int?
    public let loopbackRMSDBFS: Double
    public let loopbackPeakDBFS: Double
    public let loopbackLastActiveAgeMilliseconds: Int?
    public let outputMuted: Bool

    public init(
        date: Date = Date(),
        observedUptime: TimeInterval,
        state: XVFHealthState,
        reason: XVFHealthReason,
        warnings: [XVFHealthWarning] = [],
        packet: XVFPacketHealth,
        sourceSignal: XVFSignalLevel,
        render: XVFRenderHealth,
        loopback: XVFLoopbackHealth,
        routing: XVFRoutingHealth,
        recovery: XVFRecoveryHealth = .init()
    ) {
        schema = "xvf-health-snapshot"
        version = 1
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        timestampUTC = formatter.string(from: date)
        self.observedUptime = observedUptime
        self.state = state
        self.reason = reason
        self.warnings = warnings
        self.packet = packet
        self.sourceSignal = sourceSignal
        self.render = render
        self.loopback = loopback
        self.routing = routing
        self.recovery = recovery
        lastPacketAgeMilliseconds = Self.ageMilliseconds(
            since: packet.lastPacketUptime,
            now: observedUptime
        )
        sourceRMSDBFS = sourceSignal.rmsDBFS
        sourcePeakDBFS = sourceSignal.peakDBFS
        sourceLastActiveAgeMilliseconds = Self.ageMilliseconds(
            since: sourceSignal.lastActiveUptime,
            now: observedUptime
        )
        renderCallbackAgeMilliseconds = Self.ageMilliseconds(
            since: render.lastCallbackUptime,
            now: observedUptime
        )
        loopbackCallbackAgeMilliseconds = Self.ageMilliseconds(
            since: loopback.signal.lastCallbackUptime,
            now: observedUptime
        )
        loopbackRMSDBFS = loopback.signal.rmsDBFS
        loopbackPeakDBFS = loopback.signal.peakDBFS
        loopbackLastActiveAgeMilliseconds = Self.ageMilliseconds(
            since: loopback.signal.lastActiveUptime,
            now: observedUptime
        )
        outputMuted = render.ring.muted
    }

    private static func ageMilliseconds(
        since instant: TimeInterval?,
        now: TimeInterval
    ) -> Int? {
        guard let instant, now >= instant else { return nil }
        return Int(((now - instant) * 1_000).rounded())
    }
}

public extension XVFAudioRingSnapshot {
    static let empty = XVFAudioRingSnapshot(
        levelSamples: 0,
        capacitySamples: 0,
        writtenSamples: 0,
        renderedFrames: 0,
        underrunFrames: 0,
        underrunCallbacks: 0,
        overrunSamples: 0,
        discardedSamples: 0,
        rateAdjustment: 1
    )
}
