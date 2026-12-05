import Foundation
import XVFCanonicalProtocol

public enum XVFResolvedFrameKind: String, Sendable, Codable {
    case audio
    case silence
}

public struct XVFResolvedFrame: Sendable, Equatable {
    public let kind: XVFResolvedFrameKind
    public let firstSampleIndex: UInt64
    public let payload: Data
    public let discontinuity: Bool

    public init(
        kind: XVFResolvedFrameKind,
        firstSampleIndex: UInt64,
        payload: Data,
        discontinuity: Bool
    ) {
        self.kind = kind
        self.firstSampleIndex = firstSampleIndex
        self.payload = payload
        self.discontinuity = discontinuity
    }
}

public struct XVFJitterBufferConfiguration: Sendable, Equatable {
    public var prebufferPackets: Int
    public var reorderWindowPackets: Int
    public var missingPacketWait: TimeInterval
    public var maximumFillGapPackets: Int
    public var expectedDeviceID: UInt64?

    public init(
        prebufferPackets: Int = 4,
        reorderWindowPackets: Int = 4,
        missingPacketWait: TimeInterval = 0.060,
        maximumFillGapPackets: Int = 25,
        expectedDeviceID: UInt64? = nil
    ) {
        self.prebufferPackets = max(1, prebufferPackets)
        self.reorderWindowPackets = max(1, reorderWindowPackets)
        self.missingPacketWait = max(0, missingPacketWait)
        self.maximumFillGapPackets = max(1, maximumFillGapPackets)
        self.expectedDeviceID = expectedDeviceID
    }
}

public struct XVFJitterMetrics: Sendable, Codable, Equatable {
    public var validPackets = 0
    public var emittedAudioPackets = 0
    public var insertedSilencePackets = 0
    public var lostPackets = 0
    public var duplicatePackets = 0
    public var reorderedPackets = 0
    public var latePackets = 0
    public var invalidDevicePackets = 0
    /// Packets rejected because their boot is not the active boot. Retirement
    /// is intentionally bounded, so a stream-start older than the retained
    /// history is accepted as a new restart rather than counted here.
    public var unexpectedBootPackets = 0
    /// Accepted stream-start transitions, including a boot that has aged out
    /// of the bounded retirement history.
    public var streamRestarts = 0
    public var discontinuityPackets = 0
    public var i2sOverflowPackets = 0
    public var queueDropPackets = 0
    public var mutedPackets = 0
    public var skippedLongGapPackets = 0
    public var exhaustedTimelinePackets = 0
    public var bufferedPackets = 0
    public var jitterMilliseconds = 0.0
    public var currentDeviceID: String?
    public var currentBootID: String?
    public var expectedSampleIndex: UInt64?

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case validPackets
        case emittedAudioPackets
        case insertedSilencePackets
        case lostPackets
        case duplicatePackets
        case reorderedPackets
        case latePackets
        case invalidDevicePackets
        case unexpectedBootPackets
        case streamRestarts
        case discontinuityPackets
        case i2sOverflowPackets
        case queueDropPackets
        case mutedPackets
        case skippedLongGapPackets
        case exhaustedTimelinePackets
        case bufferedPackets
        case jitterMilliseconds
        case currentDeviceID
        case currentBootID
        case expectedSampleIndex
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        validPackets = try values.decode(Int.self, forKey: .validPackets)
        emittedAudioPackets = try values.decode(
            Int.self,
            forKey: .emittedAudioPackets
        )
        insertedSilencePackets = try values.decode(
            Int.self,
            forKey: .insertedSilencePackets
        )
        lostPackets = try values.decode(Int.self, forKey: .lostPackets)
        duplicatePackets = try values.decode(
            Int.self,
            forKey: .duplicatePackets
        )
        reorderedPackets = try values.decode(
            Int.self,
            forKey: .reorderedPackets
        )
        latePackets = try values.decode(Int.self, forKey: .latePackets)
        invalidDevicePackets = try values.decode(
            Int.self,
            forKey: .invalidDevicePackets
        )
        unexpectedBootPackets = try values.decode(
            Int.self,
            forKey: .unexpectedBootPackets
        )
        streamRestarts = try values.decode(Int.self, forKey: .streamRestarts)
        discontinuityPackets = try values.decode(
            Int.self,
            forKey: .discontinuityPackets
        )
        i2sOverflowPackets = try values.decode(
            Int.self,
            forKey: .i2sOverflowPackets
        )
        queueDropPackets = try values.decode(
            Int.self,
            forKey: .queueDropPackets
        )
        mutedPackets = try values.decode(Int.self, forKey: .mutedPackets)
        skippedLongGapPackets = try values.decode(
            Int.self,
            forKey: .skippedLongGapPackets
        )
        exhaustedTimelinePackets = try values.decodeIfPresent(
            Int.self,
            forKey: .exhaustedTimelinePackets
        ) ?? 0
        bufferedPackets = try values.decode(Int.self, forKey: .bufferedPackets)
        jitterMilliseconds = try values.decode(
            Double.self,
            forKey: .jitterMilliseconds
        )
        currentDeviceID = try values.decodeIfPresent(
            String.self,
            forKey: .currentDeviceID
        )
        currentBootID = try values.decodeIfPresent(
            String.self,
            forKey: .currentBootID
        )
        expectedSampleIndex = try values.decodeIfPresent(
            UInt64.self,
            forKey: .expectedSampleIndex
        )
    }
}

public final class XVFJitterBuffer: @unchecked Sendable {
    static let retiredBootHistoryLimit = 64

    private struct BufferedPacket {
        let packet: XVFUDPPacket
        let arrival: TimeInterval
    }

    private let configuration: XVFJitterBufferConfiguration
    private let lock = NSLock()
    private var buffered: [UInt64: BufferedPacket] = [:]
    private var seenSequences: Set<UInt32> = []
    private var sequenceHistory: [UInt32] = []
    private var retiredBoots: Set<UInt32> = []
    private var retiredBootHistory: [UInt32] = []
    private var currentDeviceID: UInt64?
    private var currentBootID: UInt32?
    private var expectedSampleIndex: UInt64?
    private var highestArrivalSampleIndex: UInt64?
    private var missingSince: TimeInterval?
    private var started = false
    private var previousTransit: TimeInterval?
    private var jitterSeconds = 0.0
    private var metrics = XVFJitterMetrics()

    public init(configuration: XVFJitterBufferConfiguration = .init()) {
        self.configuration = configuration
    }

    public func receive(
        _ packet: XVFUDPPacket,
        arrival: TimeInterval
    ) -> [XVFResolvedFrame] {
        lock.withLock {
            let packetSamples = UInt64(XVFUDPv1.samplesPerPacket)
            let (_, timelineExhausted) = packet.firstSampleIndex
                .addingReportingOverflow(packetSamples)
            guard !timelineExhausted else {
                metrics.exhaustedTimelinePackets = addingSaturating(
                    metrics.exhaustedTimelinePackets,
                    1
                )
                return []
            }
            guard acceptStream(packet) else { return [] }
            if seenSequences.contains(packet.sequence) {
                metrics.duplicatePackets += 1
                return []
            }
            rememberSequence(packet.sequence)
            if let expectedSampleIndex,
               packet.firstSampleIndex < expectedSampleIndex {
                metrics.latePackets += 1
                return []
            }
            if buffered[packet.firstSampleIndex] != nil {
                metrics.duplicatePackets += 1
                return []
            }
            if let highestArrivalSampleIndex,
               packet.firstSampleIndex < highestArrivalSampleIndex {
                metrics.reorderedPackets += 1
            }
            highestArrivalSampleIndex = max(
                highestArrivalSampleIndex ?? packet.firstSampleIndex,
                packet.firstSampleIndex
            )
            updateArrivalJitter(packet: packet, arrival: arrival)
            buffered[packet.firstSampleIndex] = BufferedPacket(
                packet: packet,
                arrival: arrival
            )
            metrics.validPackets += 1
            countFlags(packet.flags)
            return drain(now: arrival)
        }
    }

    public func advance(now: TimeInterval) -> [XVFResolvedFrame] {
        lock.withLock { drain(now: now) }
    }

    public func snapshot() -> XVFJitterMetrics {
        lock.withLock {
            var snapshot = metrics
            snapshot.bufferedPackets = buffered.count
            snapshot.jitterMilliseconds = jitterSeconds * 1_000
            snapshot.currentDeviceID = currentDeviceID.map {
                String(format: "%012llx", $0)
            }
            snapshot.currentBootID = currentBootID.map {
                String(format: "%08x", $0)
            }
            snapshot.expectedSampleIndex = expectedSampleIndex
            return snapshot
        }
    }

    private func acceptStream(_ packet: XVFUDPPacket) -> Bool {
        if let expected = configuration.expectedDeviceID,
           packet.deviceID != expected {
            metrics.invalidDevicePackets += 1
            return false
        }
        guard let currentDeviceID, let currentBootID else {
            establish(packet)
            return true
        }
        guard packet.deviceID == currentDeviceID else {
            metrics.invalidDevicePackets += 1
            return false
        }
        if packet.bootID == currentBootID {
            return true
        }
        guard packet.flags.contains(.streamStart),
              !retiredBoots.contains(packet.bootID) else {
            metrics.unexpectedBootPackets += 1
            return false
        }
        rememberRetiredBoot(currentBootID)
        metrics.streamRestarts += 1
        establish(packet)
        return true
    }

    private func rememberRetiredBoot(_ bootID: UInt32) {
        retiredBoots.insert(bootID)
        retiredBootHistory.append(bootID)
        if retiredBootHistory.count > Self.retiredBootHistoryLimit {
            let expired = retiredBootHistory.removeFirst()
            retiredBoots.remove(expired)
        }
    }

    private func establish(_ packet: XVFUDPPacket) {
        currentDeviceID = packet.deviceID
        currentBootID = packet.bootID
        resetTimeline()
    }

    private func resetTimeline() {
        buffered.removeAll(keepingCapacity: true)
        seenSequences.removeAll(keepingCapacity: true)
        sequenceHistory.removeAll(keepingCapacity: true)
        expectedSampleIndex = nil
        highestArrivalSampleIndex = nil
        missingSince = nil
        started = false
        previousTransit = nil
        jitterSeconds = 0
    }

    private func drain(now: TimeInterval) -> [XVFResolvedFrame] {
        if !started {
            guard buffered.count >= configuration.prebufferPackets,
                  let first = buffered.keys.min() else {
                return []
            }
            expectedSampleIndex = first
            started = true
        }
        var output: [XVFResolvedFrame] = []
        let packetSamples = UInt64(XVFUDPv1.samplesPerPacket)
        while let expected = expectedSampleIndex {
            if let item = buffered.removeValue(forKey: expected) {
                output.append(
                    XVFResolvedFrame(
                        kind: .audio,
                        firstSampleIndex: expected,
                        payload: item.packet.payload,
                        discontinuity: item.packet.flags.contains(.discontinuity)
                    )
                )
                metrics.emittedAudioPackets += 1
                guard advanceExpectedIndex(expected, by: packetSamples) else {
                    return output
                }
                missingSince = nil
                continue
            }
            guard let nextIndex = buffered.keys.min(),
                  nextIndex > expected else {
                break
            }
            let gapPackets = (nextIndex - expected) / packetSamples
            let maximumFillGapPackets = UInt64(
                max(1, configuration.maximumFillGapPackets)
            )
            if gapPackets > maximumFillGapPackets {
                addSkippedGap(gapPackets)
                expectedSampleIndex = nil
                started = false
                missingSince = nil
                return output
            }
            if missingSince == nil {
                missingSince = now
            }
            let heldLongEnough = now - (missingSince ?? now)
                >= configuration.missingPacketWait
            let beyondWindow = gapPackets >= UInt64(
                max(1, configuration.reorderWindowPackets)
            )
            guard heldLongEnough || beyondWindow else {
                break
            }
            output.append(
                XVFResolvedFrame(
                    kind: .silence,
                    firstSampleIndex: expected,
                    payload: Data(),
                    discontinuity: true
                )
            )
            metrics.insertedSilencePackets += 1
            metrics.lostPackets = addingSaturating(metrics.lostPackets, 1)
            guard advanceExpectedIndex(expected, by: packetSamples) else {
                return output
            }
        }
        return output
    }

    private func advanceExpectedIndex(
        _ expected: UInt64,
        by packetSamples: UInt64
    ) -> Bool {
        let (next, overflow) = expected.addingReportingOverflow(packetSamples)
        guard !overflow else {
            metrics.exhaustedTimelinePackets = addingSaturating(
                metrics.exhaustedTimelinePackets,
                1
            )
            resetTimeline()
            return false
        }
        expectedSampleIndex = next
        return true
    }

    private func addSkippedGap(_ gapPackets: UInt64) {
        let increment = gapPackets > UInt64(Int.max)
            ? Int.max
            : Int(gapPackets)
        metrics.lostPackets = addingSaturating(
            metrics.lostPackets,
            increment
        )
        metrics.skippedLongGapPackets = addingSaturating(
            metrics.skippedLongGapPackets,
            increment
        )
    }

    private func addingSaturating(_ value: Int, _ increment: Int) -> Int {
        let (sum, overflow) = value.addingReportingOverflow(increment)
        return overflow ? Int.max : sum
    }

    private func rememberSequence(_ sequence: UInt32) {
        seenSequences.insert(sequence)
        sequenceHistory.append(sequence)
        if sequenceHistory.count > 512 {
            let removed = Array(sequenceHistory.prefix(256))
            sequenceHistory.removeFirst(256)
            for oldSequence in removed {
                seenSequences.remove(oldSequence)
            }
        }
    }

    private func updateArrivalJitter(
        packet: XVFUDPPacket,
        arrival: TimeInterval
    ) {
        let mediaTime = Double(packet.firstSampleIndex) / 16_000.0
        let transit = arrival - mediaTime
        if let previousTransit {
            let delta = abs(transit - previousTransit)
            jitterSeconds += (delta - jitterSeconds) / 16.0
        }
        previousTransit = transit
    }

    private func countFlags(_ flags: XVFPacketFlags) {
        if flags.contains(.discontinuity) {
            metrics.discontinuityPackets += 1
        }
        if flags.contains(.i2sOverflow) {
            metrics.i2sOverflowPackets += 1
        }
        if flags.contains(.queueDrop) {
            metrics.queueDropPackets += 1
        }
        if flags.contains(.muted) {
            metrics.mutedPackets += 1
        }
    }
}

private extension NSLock {
    func withLock<T>(_ operation: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try operation()
    }
}
