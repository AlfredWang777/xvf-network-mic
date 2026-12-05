import Darwin
import Foundation
import Testing
import XVFNetworkBridgeCore
@testable import XVFNetworkClientKit

@Suite("XVF headless client health")
struct HeadlessHealthIntegrationTests {
    @Test("local non-production UDP produces a typed end-to-end snapshot")
    func dryRunSnapshot() async throws {
        let port: UInt16 = 23_451
        let metadataPort: UInt16 = 23_452
        let service = XVFNetworkClientService(
            configuration: XVFNetworkClientConfiguration(
                bindAddress: "127.0.0.1",
                port: port,
                metadataPort: metadataPort,
                outputDeviceUID: "dry-run",
                jitterMilliseconds: 80,
                metricsInterval: 60,
                dryRun: true
            )
        )
        try service.start()
        defer { service.stop() }

        for sequence in 0..<55 {
            try send(
                packet(sequence: UInt32(sequence)),
                port: port
            )
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(100))
        try send(
            metadataPacket(sequence: 9),
            port: metadataPort
        )
        try await Task.sleep(for: .milliseconds(100))

        let snapshot = try #require(service.snapshot())
        #expect(snapshot.schema == "xvf-health-snapshot")
        #expect(snapshot.version == 1)
        #expect(snapshot.packet.deviceID == "00005e005301")
        #expect(snapshot.packet.bootID == "11223344")
        #expect(snapshot.packet.lastPacketUptime != nil)
        #expect(snapshot.sourceSignal.rms > 0)
        #expect(snapshot.packet.invalidDatagrams == 0)
        #expect(snapshot.render.engineRunning)
        #expect(snapshot.loopback.probeRunning)
        #expect(
            snapshot.state == .active || snapshot.state == .healthyIdle,
            "state=\(snapshot.state.rawValue) reason=\(snapshot.reason.rawValue)"
        )

        let metadata = service.hardwareTelemetrySnapshot()
        #expect(metadata.packet?.metadataSequence == 9)
        #expect(metadata.packet?.deviceIDHex == "00005e005301")
        #expect(metadata.packet?.bootIDHex == "11223344")
        #expect(metadata.invalidDatagrams == 0)
        #expect(metadata.identityMismatches == 0)
        #expect(
            metadata.freshness(nowUptime: metadata.receivedUptime ?? 0)
                == .fresh
        )
    }

    @Test("metadata bind failure does not stop the audio data plane")
    func metadataBindFailureIsIsolated() async throws {
        let reservation = try reserveUDPPort()
        defer { close(reservation.descriptor) }
        let audioPort = try unusedUDPPort()
        let service = XVFNetworkClientService(
            configuration: XVFNetworkClientConfiguration(
                bindAddress: "127.0.0.1",
                port: audioPort,
                metadataPort: reservation.port,
                outputDeviceUID: "dry-run",
                jitterMilliseconds: 80,
                metricsInterval: 60,
                dryRun: true
            )
        )
        try service.start()
        defer { service.stop() }

        for sequence in 0..<10 {
            try send(packet(sequence: UInt32(sequence)), port: audioPort)
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(600))

        let health = try #require(service.snapshot())
        #expect(health.packet.deviceID == "00005e005301")
        #expect(health.packet.bootID == "11223344")
        #expect(health.packet.invalidDatagrams == 0)
        #expect(health.render.engineRunning)
        #expect(health.reason != .serviceFailure)

        let metadata = service.hardwareTelemetrySnapshot()
        #expect(metadata.receiverError != nil)
        #expect(metadata.freshness(nowUptime: 0) == .receiverUnavailable)
    }

    private func packet(sequence: UInt32) throws -> Data {
        var payload = Data(capacity: XVFUDPv1.payloadBytes)
        for index in 0..<XVFUDPv1.samplesPerPacket {
            let sample = Int16(index.isMultiple(of: 2) ? 2_000 : -2_000)
            let raw = UInt16(bitPattern: sample)
            payload.append(UInt8(truncatingIfNeeded: raw))
            payload.append(UInt8(truncatingIfNeeded: raw >> 8))
        }
        return try XVFUDPCodec.encodeFixture(
            XVFUDPPacket(
                flags: sequence == 0 ? [.streamStart] : [],
                deviceID: 0x0000_5e00_5301,
                bootID: 0x1122_3344,
                sequence: sequence,
                firstSampleIndex:
                    UInt64(sequence) * UInt64(XVFUDPv1.samplesPerPacket),
                payload: payload
            )
        )
    }

    private func metadataPacket(sequence: UInt32) throws -> Data {
        try XVFHardwareTelemetryCodec.encodeFixture(
            XVFHardwareTelemetryPacket(
                flags: [.streamStart],
                metadataSequence: sequence,
                deviceID: 0x0000_5e00_5301,
                bootID: 0x1122_3344,
                producerUptimeMilliseconds: 1_000,
                firstSampleIndexStart: 16_000,
                firstSampleIndexEndExclusive: 17_600,
                capabilities: [.fourBeamDoA, .dedicatedVADBoolean],
                validity: [.fourBeamDoA, .speechState],
                speechState: .active,
                speechMethod: .dedicatedXVFVAD,
                selectedBeam: .autoSelected,
                beamDoACentidegrees: [9_000, 18_000, 27_000, 35_900]
            )
        )
    }

    private func send(_ datagram: Data, port: UInt16) throws {
        let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else {
            throw POSIXError(.ENOTSOCK)
        }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
        let sent = datagram.withUnsafeBytes { bytes in
            withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(
                        descriptor,
                        bytes.baseAddress,
                        bytes.count,
                        0,
                        $0,
                        socklen_t(MemoryLayout<sockaddr_in>.size)
                    )
                }
            }
        }
        guard sent == datagram.count else {
            throw POSIXError(.EIO)
        }
    }

    private func unusedUDPPort() throws -> UInt16 {
        let reservation = try reserveUDPPort()
        close(reservation.descriptor)
        return reservation.port
    }

    private func reserveUDPPort() throws -> (
        descriptor: Int32,
        port: UInt16
    ) {
        let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else {
            throw POSIXError(.ENOTSOCK)
        }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
        let bindStatus = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(
                    descriptor,
                    $0,
                    socklen_t(MemoryLayout<sockaddr_in>.size)
                )
            }
        }
        guard bindStatus == 0 else {
            let code = errno
            close(descriptor)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }

        var addressLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameStatus = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &addressLength)
            }
        }
        guard nameStatus == 0 else {
            let code = errno
            close(descriptor)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return (descriptor, UInt16(bigEndian: address.sin_port))
    }
}
