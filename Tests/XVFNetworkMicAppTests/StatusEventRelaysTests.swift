import Foundation
import Testing
import XVFNetworkBridgeCore

@testable import XVFNetworkMicApp

@Suite("XVF status event relays")
struct StatusEventRelaysTests {
    @Test("stopped and superseded client generations reject late callbacks")
    func callbackGenerationRejectsLateEvents() {
        var generation = XVFServiceCallbackGeneration()
        let first = generation.begin()
        #expect(generation.accepts(first))

        generation.invalidate()
        #expect(!generation.accepts(first))

        let second = generation.begin()
        #expect(!generation.accepts(first))
        #expect(generation.accepts(second))
    }

    @Test("health relay ignores changing meters and ages")
    func healthRelayForwardsOnlyStatusChanges() {
        let relay = XVFHealthStatusEventRelay()
        let first = healthSnapshot(rms: 0.1, at: 1)
        let meterOnly = healthSnapshot(rms: 0.3, at: 2)
        var degraded = healthSnapshot(rms: 0.3, at: 3)
        degraded.state = .degraded
        degraded.reason = .sourceActiveSinkSilent

        #expect(relay.shouldForward(first))
        #expect(!relay.shouldForward(meterOnly))
        #expect(relay.shouldForward(degraded))
    }

    @Test("hardware relay keeps 10 Hz confirmation but emits only transitions")
    func hardwareRelayEmitsOnlyTransitions() {
        let relay = XVFHardwareStatusEventRelay()

        let first = relay.ingest(telemetry(.inactive, at: 0), nowUptime: 0)
        let unchanged = relay.ingest(
            telemetry(.inactive, at: 0.1),
            nowUptime: 0.1
        )
        _ = relay.ingest(telemetry(.inactive, at: 0.4), nowUptime: 0.4)
        let confirmedInactive = relay.ingest(
            telemetry(.inactive, at: 0.5),
            nowUptime: 0.5
        )
        _ = relay.ingest(telemetry(.active, at: 1), nowUptime: 1)
        _ = relay.ingest(telemetry(.active, at: 1.2), nowUptime: 1.2)
        let confirmedActive = relay.ingest(
            telemetry(.active, at: 1.3),
            nowUptime: 1.3
        )

        #expect(first?.freshnessChanged == true)
        #expect(first?.speechChanged == false)
        #expect(unchanged == nil)
        #expect(confirmedInactive?.speechState == .inactive)
        #expect(confirmedInactive?.speechChanged == true)
        #expect(confirmedActive?.speechState == .active)
        #expect(confirmedActive?.speechChanged == true)
    }

    private func healthSnapshot(
        rms: Double,
        at uptime: TimeInterval
    ) -> XVFHealthSnapshot {
        XVFHealthSnapshot(
            observedUptime: uptime,
            state: .active,
            reason: .none,
            packet: .init(lastPacketUptime: uptime, packetsPerSecond: 50),
            sourceSignal: .init(
                rms: rms,
                peak: rms,
                lastCallbackUptime: uptime,
                lastActiveUptime: uptime
            ),
            render: .init(engineRunning: true, lastCallbackUptime: uptime),
            loopback: .init(
                deviceAvailable: true,
                probeRunning: true,
                signal: .init(
                    rms: rms,
                    peak: rms,
                    lastCallbackUptime: uptime,
                    lastActiveUptime: uptime
                )
            ),
            routing: .init(defaultInputUID: "virtual.microphone.test")
        )
    }

    private func telemetry(
        _ speech: XVFHardwareSpeechState,
        at uptime: TimeInterval
    ) -> XVFHardwareTelemetrySnapshot {
        XVFHardwareTelemetrySnapshot(
            packet: XVFHardwareTelemetryPacket(
                metadataSequence: UInt32(uptime * 10),
                deviceID: 1,
                bootID: 2,
                producerUptimeMilliseconds: UInt32(uptime * 1_000),
                firstSampleIndexStart: UInt64(uptime * 16_000),
                firstSampleIndexEndExclusive: UInt64(uptime * 16_000) + 1_600,
                capabilities: [.processedDoAPresence],
                validity: [.speechState],
                speechState: speech,
                speechMethod: .processedDoAPresence,
                selectedBeam: .autoSelected
            ),
            senderAddress: "192.0.2.40",
            receivedUptime: uptime
        )
    }
}
