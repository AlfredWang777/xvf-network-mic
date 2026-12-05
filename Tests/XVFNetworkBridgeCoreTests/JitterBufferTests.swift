import Foundation
import Testing
@testable import XVFNetworkBridgeCore

@Suite("XVF jitter buffer")
struct JitterBufferTests {
    @Test("prebuffers then restores reordered packets")
    func restoresReorderedPackets() {
        let buffer = XVFJitterBuffer(
            configuration: .init(
                prebufferPackets: 3,
                reorderWindowPackets: 3
            )
        )
        #expect(buffer.receive(packet(10, 0), arrival: 0).isEmpty)
        #expect(buffer.receive(packet(12, 640), arrival: 0.020).isEmpty)
        let output = buffer.receive(packet(11, 320), arrival: 0.040)

        #expect(output.map(\.firstSampleIndex) == [0, 320, 640])
        #expect(output.allSatisfy { $0.kind == .audio })
        #expect(buffer.snapshot().reorderedPackets == 1)
        #expect(buffer.snapshot().lostPackets == 0)
    }

    @Test("waits for reorder deadline then fills one packet with silence")
    func fillsMissingPacket() {
        let buffer = XVFJitterBuffer(
            configuration: .init(
                prebufferPackets: 1,
                reorderWindowPackets: 4,
                missingPacketWait: 0.060
            )
        )
        #expect(buffer.receive(packet(20, 0), arrival: 0).count == 1)
        #expect(buffer.receive(packet(22, 640), arrival: 0.020).isEmpty)
        let output = buffer.advance(now: 0.081)

        #expect(output.map(\.kind) == [.silence, .audio])
        #expect(output.map(\.firstSampleIndex) == [320, 640])
        #expect(buffer.snapshot().insertedSilencePackets == 1)
        #expect(buffer.snapshot().lostPackets == 1)
    }

    @Test("long outage skips stale time and prebuffers live audio again")
    func skipsLongOutage() {
        let buffer = XVFJitterBuffer(
            configuration: .init(
                prebufferPackets: 4,
                reorderWindowPackets: 4,
                maximumFillGapPackets: 25
            )
        )
        for index in 0..<4 {
            _ = buffer.receive(
                packet(UInt32(index), UInt64(index * 320)),
                arrival: Double(index) * 0.020
            )
        }
        let liveStart = UInt64(100 * 320)
        #expect(
            buffer.receive(packet(100, liveStart), arrival: 2).isEmpty
        )
        #expect(buffer.receive(packet(101, liveStart + 320), arrival: 2.02).isEmpty)
        #expect(buffer.receive(packet(102, liveStart + 640), arrival: 2.04).isEmpty)
        let output = buffer.receive(
            packet(103, liveStart + 960),
            arrival: 2.06
        )

        #expect(output.count == 4)
        #expect(output.first?.firstSampleIndex == liveStart)
        #expect(buffer.snapshot().insertedSilencePackets == 0)
        #expect(buffer.snapshot().skippedLongGapPackets == 96)
    }

    @Test("new boot requires stream-start and retired boot cannot return")
    func isolatesBoots() {
        let buffer = XVFJitterBuffer(
            configuration: .init(prebufferPackets: 1)
        )
        #expect(buffer.receive(packet(0, 0, boot: 1), arrival: 0).count == 1)
        #expect(buffer.receive(packet(0, 0, boot: 2), arrival: 1).isEmpty)
        #expect(
            buffer.receive(
                packet(0, 0, boot: 2, flags: [.streamStart]),
                arrival: 1.02
            ).count == 1
        )
        #expect(
            buffer.receive(
                packet(1, 320, boot: 1, flags: [.streamStart]),
                arrival: 1.04
            ).isEmpty
        )
        let metrics = buffer.snapshot()
        #expect(metrics.streamRestarts == 1)
        #expect(metrics.unexpectedBootPackets == 2)
        #expect(metrics.currentBootID == "00000002")
    }

    @Test("boot churn retains only recent retired boots")
    func boundsRetiredBootHistory() {
        let buffer = XVFJitterBuffer(
            configuration: .init(prebufferPackets: 1)
        )
        let lastBoot = UInt32(XVFJitterBuffer.retiredBootHistoryLimit + 2)

        for boot in UInt32(1)...lastBoot {
            let flags: XVFPacketFlags = boot == 1 ? [] : [.streamStart]
            #expect(
                buffer.receive(
                    packet(0, 0, boot: boot, flags: flags),
                    arrival: Double(boot)
                ).count == 1
            )
        }

        let recentRetiredBoot = lastBoot - 1
        #expect(
            buffer.receive(
                packet(
                    1,
                    320,
                    boot: recentRetiredBoot,
                    flags: [.streamStart]
                ),
                arrival: Double(lastBoot) + 0.020
            ).isEmpty
        )

        // Boot 1 has aged out, so an explicit stream-start can establish it
        // again. This is a restart, not an unexpected-boot rejection.
        #expect(
            buffer.receive(
                packet(0, 0, boot: 1, flags: [.streamStart]),
                arrival: Double(lastBoot) + 0.040
            ).count == 1
        )
        #expect(
            buffer.receive(
                packet(1, 320, boot: lastBoot, flags: [.streamStart]),
                arrival: Double(lastBoot) + 0.060
            ).isEmpty
        )

        let metrics = buffer.snapshot()
        #expect(
            metrics.streamRestarts
                == XVFJitterBuffer.retiredBootHistoryLimit + 2
        )
        #expect(metrics.unexpectedBootPackets == 2)
        #expect(metrics.currentBootID == "00000001")
    }

    @Test("duplicates and unexpected devices are observable")
    func countsDuplicatesAndWrongDevice() {
        let buffer = XVFJitterBuffer(
            configuration: .init(
                prebufferPackets: 1,
                expectedDeviceID: 0x0011_2233_4455
            )
        )
        let first = packet(1, 0)
        _ = buffer.receive(first, arrival: 0)
        _ = buffer.receive(first, arrival: 0.01)
        _ = buffer.receive(
            packet(2, 320, device: 0x00aa_bbcc_ddee),
            arrival: 0.02
        )
        #expect(buffer.snapshot().duplicatePackets == 1)
        #expect(buffer.snapshot().invalidDevicePackets == 1)
    }

    @Test(
        "terminal UInt64 sample index is rejected before stream establishment"
    )
    func rejectsExhaustedTimeline() {
        let buffer = XVFJitterBuffer(
            configuration: .init(prebufferPackets: 1)
        )
        let packetSamples = UInt64(XVFUDPv1.samplesPerPacket)
        let terminalIndex = UInt64.max - UInt64.max % packetSamples

        #expect(
            buffer.receive(packet(1, terminalIndex), arrival: 0).isEmpty
        )
        var metrics = buffer.snapshot()
        #expect(metrics.exhaustedTimelinePackets == 1)
        #expect(metrics.validPackets == 0)
        #expect(metrics.bufferedPackets == 0)
        #expect(metrics.expectedSampleIndex == nil)
        #expect(metrics.currentBootID == nil)

        let output = buffer.receive(packet(2, 0), arrival: 0.020)
        #expect(output.map(\.firstSampleIndex) == [0])
        metrics = buffer.snapshot()
        #expect(metrics.exhaustedTimelinePackets == 1)
        #expect(metrics.expectedSampleIndex == packetSamples)
    }

    @Test("exhausted packets cannot replace or reset the active boot")
    func exhaustedPacketsPreserveActiveBoot() {
        let buffer = XVFJitterBuffer(
            configuration: .init(prebufferPackets: 2)
        )
        let boot: UInt32 = 1
        let packetSamples = UInt64(XVFUDPv1.samplesPerPacket)
        let terminalIndex = UInt64.max - UInt64.max % packetSamples
        let first = packet(10, 0, boot: boot)
        let second = packet(11, packetSamples, boot: boot)

        #expect(buffer.receive(first, arrival: 0).isEmpty)
        #expect(
            buffer.receive(second, arrival: 0.020).map(\.payload)
                == [first.payload, second.payload]
        )
        #expect(
            buffer.receive(
                packet(
                    90,
                    terminalIndex,
                    boot: 2,
                    flags: [.streamStart]
                ),
                arrival: 0.040
            ).isEmpty
        )

        let continued = packet(12, packetSamples * 2, boot: boot)
        let continuedOutput = buffer.receive(continued, arrival: 0.060)
        #expect(continuedOutput.map(\.firstSampleIndex) == [packetSamples * 2])
        #expect(continuedOutput.map(\.payload) == [continued.payload])

        #expect(
            buffer.receive(
                packet(91, terminalIndex, boot: boot),
                arrival: 0.080
            ).isEmpty
        )
        let final = packet(13, packetSamples * 3, boot: boot)
        let finalOutput = buffer.receive(final, arrival: 0.100)
        #expect(finalOutput.map(\.firstSampleIndex) == [packetSamples * 3])
        #expect(finalOutput.map(\.payload) == [final.payload])

        let metrics = buffer.snapshot()
        #expect(metrics.exhaustedTimelinePackets == 2)
        #expect(metrics.currentBootID == "00000001")
        #expect(metrics.streamRestarts == 0)
        #expect(metrics.unexpectedBootPackets == 0)
        #expect(metrics.validPackets == 4)
        #expect(metrics.expectedSampleIndex == packetSamples * 4)
    }

    @Test(
        "bridge metrics v1 decodes legacy jitter metrics and encodes the new field"
    )
    func legacyMetricsCodableCompatibility() throws {
        var jitter = XVFJitterMetrics()
        jitter.validPackets = 7
        jitter.exhaustedTimelinePackets = 3
        let metrics = XVFBridgeMetrics(
            date: Date(timeIntervalSince1970: 0),
            senderAddress: "192.0.2.1",
            invalidDatagrams: 1,
            unexpectedSenders: 2,
            jitter: jitter,
            audio: .empty
        )
        let encoded = try JSONEncoder().encode(metrics)
        var legacyObject = try #require(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        var legacyJitter = try #require(
            legacyObject["jitter"] as? [String: Any]
        )

        #expect(
            legacyObject["schema"] as? String
                == "xvf-network-bridge-metrics-v1"
        )
        #expect(legacyJitter["exhaustedTimelinePackets"] as? Int == 3)
        legacyJitter.removeValue(forKey: "exhaustedTimelinePackets")
        legacyObject["jitter"] = legacyJitter

        let legacyData = try JSONSerialization.data(
            withJSONObject: legacyObject
        )
        let decoded = try JSONDecoder().decode(
            XVFBridgeMetrics.self,
            from: legacyData
        )
        #expect(decoded.schema == "xvf-network-bridge-metrics-v1")
        #expect(decoded.jitter.validPackets == 7)
        #expect(decoded.jitter.exhaustedTimelinePackets == 0)

        let reencoded = try JSONEncoder().encode(decoded)
        let reencodedObject = try #require(
            JSONSerialization.jsonObject(with: reencoded) as? [String: Any]
        )
        let reencodedJitter = try #require(
            reencodedObject["jitter"] as? [String: Any]
        )
        #expect(
            reencodedObject["schema"] as? String
                == "xvf-network-bridge-metrics-v1"
        )
        #expect(reencodedJitter["exhaustedTimelinePackets"] as? Int == 0)
    }

    @Test("near-UInt64-max gap is counted without conversion overflow")
    func handlesMaximumGap() {
        let buffer = XVFJitterBuffer(
            configuration: .init(
                prebufferPackets: 1,
                maximumFillGapPackets: 25
            )
        )
        let packetSamples = UInt64(XVFUDPv1.samplesPerPacket)
        let terminalIndex = UInt64.max - UInt64.max % packetSamples
        let highStart = terminalIndex - packetSamples * 3

        #expect(buffer.receive(packet(1, 0), arrival: 0).count == 1)
        #expect(buffer.receive(packet(2, highStart), arrival: 1).isEmpty)

        let gapPackets = (highStart - packetSamples) / packetSamples
        let observableGap = gapPackets > UInt64(Int.max)
            ? Int.max
            : Int(gapPackets)
        var metrics = buffer.snapshot()
        #expect(metrics.lostPackets == observableGap)
        #expect(metrics.skippedLongGapPackets == observableGap)
        #expect(metrics.expectedSampleIndex == nil)

        let output = buffer.receive(
            packet(3, highStart + packetSamples),
            arrival: 1.020
        )
        #expect(
            output.map(\.firstSampleIndex) == [
                highStart,
                highStart + packetSamples,
            ]
        )
        metrics = buffer.snapshot()
        #expect(metrics.exhaustedTimelinePackets == 0)
        #expect(metrics.expectedSampleIndex == highStart + packetSamples * 2)
    }
}

private func packet(
    _ sequence: UInt32,
    _ sampleIndex: UInt64,
    device: UInt64 = 0x0011_2233_4455,
    boot: UInt32 = 0x89ab_cdef,
    flags: XVFPacketFlags = []
) -> XVFUDPPacket {
    XVFUDPPacket(
        flags: flags,
        deviceID: device,
        bootID: boot,
        sequence: sequence,
        firstSampleIndex: sampleIndex,
        payload: Data(
            repeating: UInt8(truncatingIfNeeded: sequence),
            count: XVFUDPv1.payloadBytes
        )
    )
}
