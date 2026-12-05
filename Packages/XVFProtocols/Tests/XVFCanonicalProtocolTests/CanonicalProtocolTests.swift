import Foundation
import Testing
@testable import XVFCanonicalProtocol

@Suite("XVF canonical protocols")
struct CanonicalProtocolTests {
    @Test("CRC32C matches Castagnoli standard vector")
    func crcVector() {
        #expect(
            XVFCRC32C.checksum(Data("123456789".utf8)) == 0xE306_9283
        )
        #expect(
            XVFHardwareTelemetryCodec.crc32c(Data("123456789".utf8))
                == 0xE306_9283
        )
    }

    @Test("AER1 preserves the fixed 10 ms reference format")
    func aecReferenceRoundTrip() throws {
        let packet = XVFAECReferencePacket(
            sequence: 0x1020_3040,
            payload: Data((0..<XVFAECReferenceV1.payloadBytes).map(UInt8.init(truncatingIfNeeded:)))
        )
        let encoded = try XVFAECReferenceCodec.encode(packet)
        #expect(encoded.count == 344)
        #expect(Array(encoded[0..<6]) == [0x41, 0x45, 0x52, 0x31, 1, 20])
        #expect(try XVFAECReferenceCodec.parse(encoded) == packet)

        var corrupted = encoded
        corrupted[20] ^= 1
        #expect(throws: (any Error).self) {
            try XVFAECReferenceCodec.parse(corrupted)
        }
    }

    @Test("XVF1 preserves the frozen 680-byte format")
    func audioRoundTrip() throws {
        let packet = audioFixture()
        let encoded = try XVFUDPCodec.encodeFixture(packet)
        #expect(encoded.count == 680)
        #expect(Array(encoded[0..<8]) == [0x58, 0x56, 0x46, 0x31, 1, 40, 0, 5])
        #expect(Array(encoded[32..<40]) == [
            0x3E, 0x80, 0x01, 0x40, 0x02, 0x80, 0x01, 0x01,
        ])
        #expect(try XVFUDPCodec.parse(encoded) == packet)
    }

    @Test("XVF1 rejects malformed length, flags, format, and alignment")
    func audioStrictValidation() throws {
        let encoded = try XVFUDPCodec.encodeFixture(audioFixture())
        #expect(throws: XVFUDPProtocolError.wrongPacketLength(679)) {
            try XVFUDPCodec.parse(encoded.dropLast())
        }
        var flags = encoded
        flags[6] = 0x80
        #expect(throws: XVFUDPProtocolError.unknownFlags(0x8005)) {
            try XVFUDPCodec.parse(flags)
        }
        var format = encoded
        format[38] = 2
        #expect(throws: XVFUDPProtocolError.unexpectedSampleFormat(2)) {
            try XVFUDPCodec.parse(format)
        }
        var unaligned = encoded
        unaligned[31] = 1
        #expect(
            throws: XVFUDPProtocolError.unalignedSampleIndex(
                0x0102_0304_0506_0601
            )
        ) {
            try XVFUDPCodec.parse(unaligned)
        }
    }

    @Test("XVM1 preserves all frozen offsets and inner CRC")
    func telemetryRoundTrip() throws {
        let packet = telemetryFixture()
        let encoded = try XVFHardwareTelemetryCodec.encodeFixture(packet)
        #expect(encoded.count == 128)
        #expect(Array(encoded[0..<8]) == [
            0x58, 0x56, 0x4D, 0x31, 1, 48, 0, 128,
        ])
        #expect(
            XVFBigEndian.readUInt32([UInt8](encoded), at: 124)
                == XVFCRC32C.checksum(encoded[0..<124])
        )
        #expect(try XVFHardwareTelemetryCodec.parse(encoded) == packet)
    }

    @Test("XVM1 round-trips Wi-Fi link telemetry with validity bit 11")
    func telemetryWifiRoundTrip() throws {
        var packet = telemetryFixture()
        packet.validity.insert(.wifiLink)
        packet.wifiRssiDbm = -52
        packet.wifiChannel = 6
        packet.wifiSendFailureDelta = 3
        let encoded = try XVFHardwareTelemetryCodec.encodeFixture(packet)
        let bytes = [UInt8](encoded)
        #expect(bytes[67] == 0xCC)
        #expect(bytes[74] == 6)
        #expect(bytes[75] == 3)
        let parsed = try XVFHardwareTelemetryCodec.parse(encoded)
        #expect(parsed.wifiRssiDbm == -52)
        #expect(parsed.wifiChannel == 6)
        #expect(parsed.wifiSendFailureDelta == 3)
        #expect(parsed == packet)
    }

    @Test("XVM1 rejects Wi-Fi bytes without the validity bit and bad ranges")
    func telemetryWifiAbsentAndRange() throws {
        var packet = telemetryFixture()
        packet.wifiSendFailureDelta = 1
        #expect(throws: XVFHardwareTelemetryProtocolError.self) {
            _ = try XVFHardwareTelemetryCodec.encodeFixture(packet)
        }
        packet.wifiSendFailureDelta = 0
        packet.wifiRssiDbm = 7
        packet.validity.insert(.wifiLink)
        #expect(throws: XVFHardwareTelemetryProtocolError.self) {
            _ = try XVFHardwareTelemetryCodec.encodeFixture(packet)
        }
    }

    @Test("XVM1 detects one-bit corruption before decoding fields")
    func telemetryCRC() throws {
        var encoded = try XVFHardwareTelemetryCodec.encodeFixture(
            telemetryFixture()
        )
        encoded[100] ^= 1
        let expected = XVFBigEndian.readUInt32([UInt8](encoded), at: 124)
        let actual = XVFCRC32C.checksum(encoded[0..<124])
        #expect(
            throws: XVFHardwareTelemetryProtocolError.badCRC(
                expected: expected,
                actual: actual
            )
        ) {
            try XVFHardwareTelemetryCodec.parse(encoded)
        }
    }

    @Test("existing public error text is retained")
    func compatibilityErrorDescriptions() {
        #expect(
            XVFUDPProtocolError.badMagic.errorDescription
                == "UDP magic 不是 XVF1"
        )
        #expect(
            XVFHardwareTelemetryProtocolError.badMagic.errorDescription
                == "硬件遥测 magic 不是 XVM1"
        )
    }

    @Test("existing telemetry snapshot freshness API remains compatible")
    func snapshotCompatibility() {
        let snapshot = XVFHardwareTelemetrySnapshot(
            packet: telemetryFixture(),
            senderAddress: "192.0.2.40",
            receivedUptime: 0
        )
        #expect(snapshot.freshness(nowUptime: 0.350) == .fresh)
        #expect(snapshot.currentSpeechState(nowUptime: 0.350) == .active)
        #expect(snapshot.currentDoADegrees(nowUptime: 0.350) == 359.99)
        #expect(snapshot.freshness(nowUptime: 0.351) == .stale)
        #expect(snapshot.currentSpeechState(nowUptime: 0.351) == .unknown)
        #expect(snapshot.freshness(nowUptime: 1.501) == .interrupted)

        let unavailable = XVFHardwareTelemetrySnapshot(
            packet: telemetryFixture(),
            receivedUptime: 0,
            receiverError: "bind failed"
        )
        #expect(unavailable.freshness(nowUptime: 0.01) == .receiverUnavailable)
    }
}

private func audioFixture() -> XVFUDPPacket {
    XVFUDPPacket(
        flags: [.discontinuity, .queueDrop],
        deviceID: 0x0000_0011_2233_4455,
        bootID: 0x89AB_CDEF,
        sequence: 0x1020_3040,
        firstSampleIndex: 0x0102_0304_0506_0680,
        payload: Data(repeating: 0x5A, count: 640)
    )
}

private func telemetryFixture() -> XVFHardwareTelemetryPacket {
    XVFHardwareTelemetryPacket(
        flags: [
            .streamStart,
            .i2cPartial,
            .hardwareMuted,
            .aecReferenceFresh,
        ],
        metadataSequence: 0x1020_3040,
        deviceID: 0x0011_2233_4455_6677,
        bootID: 0x89AB_CDEF,
        producerUptimeMilliseconds: 0x0102_0304,
        firstSampleIndexStart: 3_200,
        firstSampleIndexEndExclusive: 4_800,
        capabilities: [
            .firmwareVersion,
            .fourBeamDoA,
            .fourBeamSpeechEnergy,
            .dedicatedVADBoolean,
            .energyDerivedVAD,
            .muteReadback,
            .configuredFeatureReadback,
            .i2cDiagnostics,
            .processedDoAPresence,
            .aecReferenceInput,
        ],
        validity: [
            .firmwareVersion,
            .fourBeamDoA,
            .fourBeamSpeechEnergy,
            .speechState,
            .vadCounts,
            .vadThresholds,
            .muteState,
            .configuredFeatures,
            .xmosStatus,
            .i2cCounters,
            .aecReferenceState,
        ],
        speechState: .active,
        speechMethod: .processedDoAPresence,
        selectedBeam: .autoSelected,
        vadActiveRatioQ15: 24_576,
        vadPollCount: 10,
        vadActivePollCount: 7,
        vadEnterThreshold: 0x0102_0304,
        vadExitThreshold: 0x0001_0203,
        beamDoACentidegrees: [0, 9_000, 18_000, 35_999],
        beamSpeechEnergy: [1, 0x0102_0304, 0x1122_3344, 0xFEDC_BA98],
        firmwareVersion: [1, 0, 4],
        lastXMOSStatus: 64,
        i2cTransactions: 0x0102_0304,
        i2cFailures: 5,
        configuredFeatures: [.agc, .beamforming, .noiseSuppression]
    )
}
