import Foundation
import Testing
import XVFNetworkBridgeCore
@testable import XVFNetworkClientKit

@Suite("XVF hardware telemetry tracker")
struct HardwareTelemetryTrackerTests {
    private let sender = "192.0.2.40"
    private let deviceID: UInt64 = 0x0000_5e00_5301
    private let bootID: UInt32 = 0x1122_3344

    @Test("metadata is accepted only for the current audio identity")
    func requiresCurrentAudioIdentity() throws {
        let tracker = XVFHardwareTelemetryTracker(expectedSender: sender)
        let datagram = try metadata(sequence: 7)

        tracker.ingest(
            datagram: datagram,
            sender: sender,
            receivedUptime: 100
        )
        #expect(tracker.snapshot().packet == nil)

        tracker.setAudioIdentity(identity())
        tracker.ingest(
            datagram: datagram,
            sender: sender,
            receivedUptime: 101
        )

        let snapshot = tracker.snapshot()
        #expect(snapshot.packet?.metadataSequence == 7)
        #expect(snapshot.packet?.deviceID == deviceID)
        #expect(snapshot.packet?.bootID == bootID)
        #expect(snapshot.senderAddress == sender)
        #expect(snapshot.freshness(nowUptime: 101.2) == .fresh)
        #expect(snapshot.freshness(nowUptime: 101.6) == .stale)
        #expect(snapshot.freshness(nowUptime: 103) == .interrupted)
        #expect(snapshot.currentSpeechState(nowUptime: 101.2) == .active)
        #expect(snapshot.currentDoADegrees(nowUptime: 101.2) == 40)
    }

    @Test("sender and stream identity failures never replace valid metadata")
    func rejectsWrongSenderDeviceAndBoot() throws {
        let tracker = XVFHardwareTelemetryTracker(expectedSender: sender)
        tracker.setAudioIdentity(identity())
        tracker.ingest(
            datagram: try metadata(sequence: 1),
            sender: sender,
            receivedUptime: 100
        )
        tracker.ingest(
            datagram: try metadata(sequence: 2),
            sender: "192.0.2.99",
            receivedUptime: 101
        )
        tracker.ingest(
            datagram: try metadata(sequence: 2, deviceID: deviceID + 1),
            sender: sender,
            receivedUptime: 102
        )
        tracker.ingest(
            datagram: try metadata(sequence: 2, bootID: bootID + 1),
            sender: sender,
            receivedUptime: 103
        )

        let snapshot = tracker.snapshot()
        #expect(snapshot.packet?.metadataSequence == 1)
        #expect(snapshot.receivedUptime == 100)
        #expect(snapshot.unexpectedSenders == 1)
        #expect(snapshot.identityMismatches == 2)
    }

    @Test("sequence tracking handles UInt32 wrap, gaps, duplicates, and reordering")
    func sequenceWrapAndDiagnostics() throws {
        let tracker = XVFHardwareTelemetryTracker(expectedSender: sender)
        tracker.setAudioIdentity(identity())

        for sequence: UInt32 in [0xffff_fffe, 0xffff_ffff, 0, 2, 2, 1] {
            tracker.ingest(
                datagram: try metadata(sequence: sequence),
                sender: sender,
                receivedUptime: 100 + Double(sequence & 0xff) / 1_000
            )
        }

        let snapshot = tracker.snapshot()
        #expect(snapshot.packet?.metadataSequence == 2)
        #expect(snapshot.sequenceGaps == 1)
        #expect(snapshot.duplicateDatagrams == 1)
        #expect(snapshot.reorderedDatagrams == 1)
    }

    @Test("malformed packets and receiver failure stay inside telemetry")
    func parseAndReceiverFailureAreIsolated() {
        let tracker = XVFHardwareTelemetryTracker(expectedSender: sender)
        tracker.setAudioIdentity(identity())
        tracker.ingest(
            datagram: Data([0x58, 0x56, 0x4d, 0x31]),
            sender: sender,
            receivedUptime: 100
        )
        tracker.markReceiverFailure("test bind failure")

        let snapshot = tracker.snapshot()
        #expect(snapshot.invalidDatagrams == 1)
        #expect(snapshot.receiverError == "test bind failure")
        #expect(snapshot.freshness(nowUptime: 100) == .receiverUnavailable)
    }

    @Test("a new audio boot immediately invalidates old telemetry")
    func bootChangeClearsCurrentPacket() throws {
        let tracker = XVFHardwareTelemetryTracker(expectedSender: sender)
        tracker.setAudioIdentity(identity())
        tracker.ingest(
            datagram: try metadata(sequence: 1),
            sender: sender,
            receivedUptime: 100
        )
        tracker.setAudioIdentity(
            XVFAudioTelemetryIdentity(
                senderAddress: sender,
                deviceID: deviceID,
                bootID: bootID + 1
            )
        )

        let snapshot = tracker.snapshot()
        #expect(snapshot.packet == nil)
        #expect(snapshot.receivedUptime == nil)
        #expect(snapshot.freshness(nowUptime: 100) == .awaiting)
    }

    private func identity() -> XVFAudioTelemetryIdentity {
        XVFAudioTelemetryIdentity(
            senderAddress: sender,
            deviceID: deviceID,
            bootID: bootID
        )
    }

    private func metadata(
        sequence: UInt32,
        deviceID: UInt64? = nil,
        bootID: UInt32? = nil
    ) throws -> Data {
        try XVFHardwareTelemetryCodec.encodeFixture(
            XVFHardwareTelemetryPacket(
                flags: sequence == 0 ? [.streamStart] : [],
                metadataSequence: sequence,
                deviceID: deviceID ?? self.deviceID,
                bootID: bootID ?? self.bootID,
                producerUptimeMilliseconds: sequence,
                firstSampleIndexStart: 0,
                firstSampleIndexEndExclusive: 1_600,
                capabilities: [.fourBeamDoA, .dedicatedVADBoolean],
                validity: [.fourBeamDoA, .speechState],
                speechState: .active,
                speechMethod: .dedicatedXVFVAD,
                selectedBeam: .autoSelected,
                beamDoACentidegrees: [1_000, 2_000, 3_000, 4_000]
            )
        )
    }
}
