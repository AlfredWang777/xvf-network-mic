import Foundation
import Testing
@testable import XVFNetworkBridgeCore

@Suite("XVF hardware telemetry XVM1 protocol")
struct HardwareTelemetryProtocolV1Tests {
    @Test("CRC32C matches the Castagnoli standard vector")
    func crc32cStandardVector() {
        let bytes = Data("123456789".utf8)
        #expect(XVFHardwareTelemetryCodec.crc32c(bytes) == 0xE306_9283)
    }

    @Test("fixed 128-byte record preserves every frozen offset")
    func exactOffsetsAndRoundTrip() throws {
        let packet = fixture()
        let encoded = try XVFHardwareTelemetryCodec.encodeFixture(packet)

        #expect(encoded.count == 128)
        #expect(Array(encoded[0..<4]) == [0x58, 0x56, 0x4D, 0x31])
        #expect(Array(encoded[4..<8]) == [0x01, 0x30, 0x00, 0x80])
        #expect(Array(encoded[8..<12]) == [0x00, 0x00, 0x00, 0x15])
        #expect(Array(encoded[12..<16]) == [0x10, 0x20, 0x30, 0x40])
        #expect(
            Array(encoded[16..<24])
                == [0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77]
        )
        #expect(Array(encoded[24..<28]) == [0x89, 0xAB, 0xCD, 0xEF])
        #expect(Array(encoded[28..<32]) == [0x01, 0x02, 0x03, 0x04])
        #expect(
            Array(encoded[32..<40])
                == [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0C, 0x80]
        )
        #expect(
            Array(encoded[40..<48])
                == [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x12, 0xC0]
        )
        #expect(Array(encoded[48..<52]) == [0x3E, 0x80, 0x06, 0x40])
        #expect(Array(encoded[52..<56]) == [0x00, 0x00, 0x01, 0xFF])
        #expect(Array(encoded[56..<60]) == [0x00, 0x00, 0x03, 0xFF])
        #expect(Array(encoded[60..<64]) == [0x00, 0x00, 0x03, 0xFF])
        #expect(Array(encoded[64..<68]) == [0x02, 0x03, 0x03, 0x00])
        #expect(Array(encoded[68..<76]) == [
            0x60, 0x00,
            0x00, 0x0A,
            0x00, 0x07,
            0x00, 0x00,
        ])
        #expect(Array(encoded[76..<84]) == [
            0x01, 0x02, 0x03, 0x04,
            0x00, 0x01, 0x02, 0x03,
        ])
        #expect(Array(encoded[84..<92]) == [
            0x00, 0x00,
            0x23, 0x28,
            0x46, 0x50,
            0x8C, 0x9F,
        ])
        #expect(Array(encoded[92..<108]) == [
            0x00, 0x00, 0x00, 0x01,
            0x01, 0x02, 0x03, 0x04,
            0x11, 0x22, 0x33, 0x44,
            0xFE, 0xDC, 0xBA, 0x98,
        ])
        #expect(Array(encoded[108..<112]) == [0x01, 0x00, 0x04, 0x40])
        #expect(Array(encoded[112..<116]) == [0x01, 0x02, 0x03, 0x04])
        #expect(Array(encoded[116..<120]) == [0x00, 0x00, 0x00, 0x05])
        #expect(Array(encoded[120..<124]) == [0x00, 0x00, 0x00, 0x2A])
        #expect(
            readUInt32BE([UInt8](encoded), at: 124)
                == independentCRC32C(encoded[0..<124])
        )
        #expect(try XVFHardwareTelemetryCodec.parse(encoded) == packet)
        #expect(packet.capabilities.contains(.processedDoAPresence))
        #expect(packet.speechMethod == .processedDoAPresence)
    }

    @Test("one corrupted bit is rejected by CRC before use")
    func rejectsSingleBitCorruption() throws {
        let encoded = try XVFHardwareTelemetryCodec.encodeFixture(fixture())
        var corrupted = encoded
        corrupted[100] ^= 0x01
        let expected = readUInt32BE([UInt8](corrupted), at: 124)
        let actual = independentCRC32C(corrupted[0..<124])

        #expect(
            throws: XVFHardwareTelemetryProtocolError.badCRC(
                expected: expected,
                actual: actual
            )
        ) {
            try XVFHardwareTelemetryCodec.parse(corrupted)
        }
    }

    @Test("strict header rejects length, identity, unknown bits, and reserved bytes")
    func rejectsMalformedHeaderContract() throws {
        let encoded = try XVFHardwareTelemetryCodec.encodeFixture(fixture())

        var short = encoded
        short.removeLast()
        #expect(throws: XVFHardwareTelemetryProtocolError.wrongRecordLength(127)) {
            try XVFHardwareTelemetryCodec.parse(short)
        }

        var badMagic = encoded
        badMagic[0] = 0
        #expect(throws: XVFHardwareTelemetryProtocolError.badMagic) {
            try XVFHardwareTelemetryCodec.parse(badMagic)
        }

        var badVersion = encoded
        badVersion[4] = 2
        #expect(
            throws: XVFHardwareTelemetryProtocolError.unsupportedVersion(2)
        ) {
            try XVFHardwareTelemetryCodec.parse(badVersion)
        }

        var badHeaderLength = encoded
        badHeaderLength[5] = 49
        #expect(
            throws: XVFHardwareTelemetryProtocolError
                .unsupportedHeaderLength(49)
        ) {
            try XVFHardwareTelemetryCodec.parse(badHeaderLength)
        }

        var badRecordLength = encoded
        writeUInt16BE(127, to: &badRecordLength, at: 6)
        #expect(
            throws: XVFHardwareTelemetryProtocolError
                .unsupportedRecordLength(127)
        ) {
            try XVFHardwareTelemetryCodec.parse(badRecordLength)
        }

        var unknownFlags = encoded
        writeUInt32BE(0x8000_0015, to: &unknownFlags, at: 8)
        #expect(
            throws: XVFHardwareTelemetryProtocolError
                .unknownFlags(0x8000_0015)
        ) {
            try XVFHardwareTelemetryCodec.parse(unknownFlags)
        }

        var unknownValidity = encoded
        writeUInt32BE(0x8000_03FF, to: &unknownValidity, at: 56)
        #expect(
            throws: XVFHardwareTelemetryProtocolError
                .unknownValidity(0x8000_03FF)
        ) {
            try XVFHardwareTelemetryCodec.parse(unknownValidity)
        }

        var reservedByte = encoded
        reservedByte[67] = 1
        #expect(
            throws: XVFHardwareTelemetryProtocolError.reservedFieldNonzero(67)
        ) {
            try XVFHardwareTelemetryCodec.parse(reservedByte)
        }

        var reservedWord = encoded
        reservedWord[75] = 1
        #expect(
            throws: XVFHardwareTelemetryProtocolError.reservedFieldNonzero(74)
        ) {
            try XVFHardwareTelemetryCodec.parse(reservedWord)
        }
    }

    @Test("period and sample interval must align to 20 ms audio frames")
    func rejectsInvalidSampleAlignmentAndRange() throws {
        let encoded = try XVFHardwareTelemetryCodec.encodeFixture(fixture())

        let zeroPeriod = resigned(encoded) {
            writeUInt16BE(0, to: &$0, at: 50)
        }
        #expect(throws: XVFHardwareTelemetryProtocolError.invalidPeriod(0)) {
            try XVFHardwareTelemetryCodec.parse(zeroPeriod)
        }

        let unalignedPeriod = resigned(encoded) {
            writeUInt16BE(321, to: &$0, at: 50)
        }
        #expect(throws: XVFHardwareTelemetryProtocolError.invalidPeriod(321)) {
            try XVFHardwareTelemetryCodec.parse(unalignedPeriod)
        }

        let unalignedStart = resigned(encoded) {
            writeUInt64BE(3_201, to: &$0, at: 32)
        }
        #expect(
            throws: XVFHardwareTelemetryProtocolError
                .invalidSampleRange(3_201, 4_800)
        ) {
            try XVFHardwareTelemetryCodec.parse(unalignedStart)
        }

        let emptyRange = resigned(encoded) {
            writeUInt64BE(3_200, to: &$0, at: 40)
        }
        #expect(
            throws: XVFHardwareTelemetryProtocolError
                .invalidSampleRange(3_200, 3_200)
        ) {
            try XVFHardwareTelemetryCodec.parse(emptyRange)
        }

        let unalignedEnd = resigned(encoded) {
            writeUInt64BE(4_801, to: &$0, at: 40)
        }
        #expect(
            throws: XVFHardwareTelemetryProtocolError
                .invalidSampleRange(3_200, 4_801)
        ) {
            try XVFHardwareTelemetryCodec.parse(unalignedEnd)
        }
    }

    @Test("DoA, Q15 ratio, poll counts, and thresholds are range checked")
    func rejectsInvalidTelemetryRanges() throws {
        let encoded = try XVFHardwareTelemetryCodec.encodeFixture(fixture())

        let invalidDoA = resigned(encoded) {
            writeUInt16BE(36_000, to: &$0, at: 84)
        }
        #expect(throws: XVFHardwareTelemetryProtocolError.invalidDoA(36_000)) {
            try XVFHardwareTelemetryCodec.parse(invalidDoA)
        }

        let invalidRatio = resigned(encoded) {
            writeUInt16BE(32_769, to: &$0, at: 68)
        }
        #expect(
            throws: XVFHardwareTelemetryProtocolError.invalidVADRatio(32_769)
        ) {
            try XVFHardwareTelemetryCodec.parse(invalidRatio)
        }

        let invalidCounts = resigned(encoded) {
            writeUInt16BE(2, to: &$0, at: 70)
            writeUInt16BE(3, to: &$0, at: 72)
        }
        #expect(
            throws: XVFHardwareTelemetryProtocolError.invalidVADCounts(2, 3)
        ) {
            try XVFHardwareTelemetryCodec.parse(invalidCounts)
        }

        let invalidThresholds = resigned(encoded) {
            writeUInt32BE(1, to: &$0, at: 76)
            writeUInt32BE(2, to: &$0, at: 80)
        }
        #expect(
            throws: XVFHardwareTelemetryProtocolError
                .invalidVADThresholds(1, 2)
        ) {
            try XVFHardwareTelemetryCodec.parse(invalidThresholds)
        }
    }

    @Test("nonzero fields without their validity bit are rejected")
    func rejectsPopulatedAbsentFields() throws {
        let encoded = try XVFHardwareTelemetryCodec.encodeFixture(fixture())
        let cases: [(XVFHardwareTelemetryValidity, String)] = [
            (.firmwareVersion, "firmwareVersion"),
            (.fourBeamDoA, "fourBeamDoA"),
            (.fourBeamSpeechEnergy, "fourBeamSpeechEnergy"),
            (.speechState, "speechState"),
            (.vadCounts, "vadCounts"),
            (.vadThresholds, "vadThresholds"),
            (.muteState, "muteState"),
            (.configuredFeatures, "configuredFeatures"),
            (.xmosStatus, "xmosStatus"),
            (.i2cCounters, "i2cCounters"),
        ]

        for (validityBit, field) in cases {
            let malformed = resigned(encoded) {
                let validity = readUInt32BE($0, at: 56)
                writeUInt32BE(
                    validity & ~validityBit.rawValue,
                    to: &$0,
                    at: 56
                )
            }
            #expect(
                throws: XVFHardwareTelemetryProtocolError
                    .invalidAbsentField(field)
            ) {
                try XVFHardwareTelemetryCodec.parse(malformed)
            }
        }
    }

    @Test("freshness boundaries hide stale speech and DoA without affecting data")
    func freshnessBoundaries() {
        let packet = fixture()
        let snapshot = XVFHardwareTelemetrySnapshot(
            packet: packet,
            senderAddress: "192.0.2.40",
            receivedUptime: 0
        )

        #expect(snapshot.freshness(nowUptime: 0.350) == .fresh)
        #expect(snapshot.currentSpeechState(nowUptime: 0.350) == .active)
        #expect(snapshot.currentDoADegrees(nowUptime: 0.350) == 359.99)

        #expect(snapshot.freshness(nowUptime: 0.351) == .stale)
        #expect(snapshot.currentSpeechState(nowUptime: 0.351) == .unknown)
        #expect(snapshot.currentDoADegrees(nowUptime: 0.351) == nil)

        #expect(snapshot.freshness(nowUptime: 1.500) == .stale)
        #expect(snapshot.freshness(nowUptime: 1.501) == .interrupted)

        let awaiting = XVFHardwareTelemetrySnapshot()
        #expect(awaiting.freshness(nowUptime: 10) == .awaiting)

        let unavailable = XVFHardwareTelemetrySnapshot(
            packet: packet,
            receivedUptime: 0,
            receiverError: "bind failed"
        )
        #expect(
            unavailable.freshness(nowUptime: 0.010)
                == .receiverUnavailable
        )
        #expect(
            unavailable.currentSpeechState(nowUptime: 0.010) == .unknown
        )
    }
}

private func fixture() -> XVFHardwareTelemetryPacket {
    XVFHardwareTelemetryPacket(
        flags: [.streamStart, .i2cPartial, .hardwareMuted],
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

private func resigned(
    _ data: Data,
    mutate: (inout [UInt8]) -> Void
) -> Data {
    var bytes = [UInt8](data)
    mutate(&bytes)
    writeUInt32BE(independentCRC32C(bytes[0..<124]), to: &bytes, at: 124)
    return Data(bytes)
}

private func independentCRC32C<C: Collection>(_ bytes: C) -> UInt32
where C.Element == UInt8 {
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in bytes {
        crc ^= UInt32(byte)
        for _ in 0..<8 {
            crc = (crc >> 1) ^ ((crc & 1) == 0 ? 0 : 0x82F6_3B78)
        }
    }
    return crc ^ 0xFFFF_FFFF
}

private func readUInt32BE<C: RandomAccessCollection>(
    _ bytes: C,
    at offset: Int
) -> UInt32 where C.Element == UInt8, C.Index == Int {
    (0..<4).reduce(UInt32(0)) {
        ($0 << 8) | UInt32(bytes[offset + $1])
    }
}

private func writeUInt16BE(
    _ value: UInt16,
    to bytes: inout Data,
    at offset: Int
) {
    bytes[offset] = UInt8(truncatingIfNeeded: value >> 8)
    bytes[offset + 1] = UInt8(truncatingIfNeeded: value)
}

private func writeUInt16BE(
    _ value: UInt16,
    to bytes: inout [UInt8],
    at offset: Int
) {
    bytes[offset] = UInt8(truncatingIfNeeded: value >> 8)
    bytes[offset + 1] = UInt8(truncatingIfNeeded: value)
}

private func writeUInt32BE(
    _ value: UInt32,
    to bytes: inout Data,
    at offset: Int
) {
    for index in 0..<4 {
        bytes[offset + index] = UInt8(
            truncatingIfNeeded: value >> UInt32((3 - index) * 8)
        )
    }
}

private func writeUInt32BE(
    _ value: UInt32,
    to bytes: inout [UInt8],
    at offset: Int
) {
    for index in 0..<4 {
        bytes[offset + index] = UInt8(
            truncatingIfNeeded: value >> UInt32((3 - index) * 8)
        )
    }
}

private func writeUInt64BE(
    _ value: UInt64,
    to bytes: inout [UInt8],
    at offset: Int
) {
    for index in 0..<8 {
        bytes[offset + index] = UInt8(
            truncatingIfNeeded: value >> UInt64((7 - index) * 8)
        )
    }
}
