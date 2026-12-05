import Foundation
import Testing
@testable import XVFNetworkBridgeCore

@Suite("XVF UDP v1 protocol")
struct UDPProtocolV1Tests {
    @Test("exact frozen 40-byte header")
    func exactFrozenHeader() throws {
        let packet = fixture(
            sequence: 0x1020_3040,
            sampleIndex: 0x0102_0304_0506_0680,
            byte: 0x5a,
            flags: [.discontinuity, .queueDrop]
        )
        let encoded = try XVFUDPCodec.encodeFixture(packet)

        #expect(encoded.count == 680)
        #expect(Array(encoded[0..<4]) == [0x58, 0x56, 0x46, 0x31])
        #expect(encoded[4] == 1)
        #expect(encoded[5] == 40)
        #expect(Array(encoded[6..<8]) == [0x00, 0x05])
        #expect(
            Array(encoded[8..<16])
                == [0x00, 0x00, 0x00, 0x11, 0x22, 0x33, 0x44, 0x55]
        )
        #expect(Array(encoded[16..<20]) == [0x89, 0xab, 0xcd, 0xef])
        #expect(Array(encoded[20..<24]) == [0x10, 0x20, 0x30, 0x40])
        #expect(
            Array(encoded[24..<32])
                == [0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x06, 0x80]
        )
        #expect(
            Array(encoded[32..<40])
                == [0x3e, 0x80, 0x01, 0x40, 0x02, 0x80, 0x01, 0x01]
        )
        #expect(try XVFUDPCodec.parse(encoded) == packet)
    }

    @Test("strictly rejects malformed contract fields")
    func rejectsMalformedFields() throws {
        let encoded = try XVFUDPCodec.encodeFixture(
            fixture(sequence: 0, sampleIndex: 0, byte: 0)
        )
        var wrongLength = encoded
        wrongLength.removeLast()
        #expect(throws: XVFUDPProtocolError.wrongPacketLength(679)) {
            try XVFUDPCodec.parse(wrongLength)
        }

        var badMagic = encoded
        badMagic[0] = 0
        #expect(throws: XVFUDPProtocolError.badMagic) {
            try XVFUDPCodec.parse(badMagic)
        }

        var badFormat = encoded
        badFormat[38] = 2
        #expect(throws: XVFUDPProtocolError.unexpectedSampleFormat(2)) {
            try XVFUDPCodec.parse(badFormat)
        }
    }
}

private func fixture(
    sequence: UInt32,
    sampleIndex: UInt64,
    byte: UInt8,
    flags: XVFPacketFlags = []
) -> XVFUDPPacket {
    XVFUDPPacket(
        flags: flags,
        deviceID: 0x0011_2233_4455,
        bootID: 0x89ab_cdef,
        sequence: sequence,
        firstSampleIndex: sampleIndex,
        payload: Data(repeating: byte, count: XVFUDPv1.payloadBytes)
    )
}
