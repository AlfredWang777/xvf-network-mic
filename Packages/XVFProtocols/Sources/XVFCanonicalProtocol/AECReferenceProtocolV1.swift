import Foundation

public enum XVFAECReferenceV1 {
    public static let magic = Data([0x41, 0x45, 0x52, 0x31])  // AER1
    public static let version: UInt8 = 1
    public static let headerBytes: UInt8 = 20
    public static let sampleRate = 16_000
    public static let samplesPerPacket = 160
    public static let payloadBytes = samplesPerPacket * 2
    public static let packetBytes = Int(headerBytes) + payloadBytes + 4
    public static let defaultPort: UInt16 = 12_347
}

public struct XVFAECReferencePacket: Sendable, Equatable {
    public let sequence: UInt32
    public let payload: Data

    public init(sequence: UInt32, payload: Data) {
        self.sequence = sequence
        self.payload = payload
    }
}

public enum XVFAECReferenceProtocolError: Error, Sendable, Equatable {
    case wrongPacketLength(Int)
    case badMagic
    case unsupportedVersion(UInt8)
    case unsupportedHeaderLength(UInt8)
    case unknownFlags(UInt16)
    case unexpectedSampleRate(UInt32)
    case unexpectedSampleCount(UInt16)
    case unexpectedSampleFormat(channels: UInt8, bitsPerSample: UInt8)
    case badCRC(expected: UInt32, actual: UInt32)
}

public enum XVFAECReferenceCodec {
    public static func parse(_ datagram: Data) throws -> XVFAECReferencePacket {
        guard datagram.count == XVFAECReferenceV1.packetBytes else {
            throw XVFAECReferenceProtocolError.wrongPacketLength(datagram.count)
        }
        let bytes = [UInt8](datagram)
        guard Data(bytes[0..<4]) == XVFAECReferenceV1.magic else {
            throw XVFAECReferenceProtocolError.badMagic
        }
        guard bytes[4] == XVFAECReferenceV1.version else {
            throw XVFAECReferenceProtocolError.unsupportedVersion(bytes[4])
        }
        guard bytes[5] == XVFAECReferenceV1.headerBytes else {
            throw XVFAECReferenceProtocolError.unsupportedHeaderLength(bytes[5])
        }
        let flags = XVFBigEndian.readUInt16(bytes, at: 6)
        guard flags == 0 else {
            throw XVFAECReferenceProtocolError.unknownFlags(flags)
        }
        let sampleRate = XVFBigEndian.readUInt32(bytes, at: 12)
        guard sampleRate == UInt32(XVFAECReferenceV1.sampleRate) else {
            throw XVFAECReferenceProtocolError.unexpectedSampleRate(sampleRate)
        }
        let sampleCount = XVFBigEndian.readUInt16(bytes, at: 16)
        guard sampleCount == UInt16(XVFAECReferenceV1.samplesPerPacket) else {
            throw XVFAECReferenceProtocolError.unexpectedSampleCount(sampleCount)
        }
        guard bytes[18] == 1, bytes[19] == 16 else {
            throw XVFAECReferenceProtocolError.unexpectedSampleFormat(
                channels: bytes[18],
                bitsPerSample: bytes[19]
            )
        }
        let crcOffset = XVFAECReferenceV1.packetBytes - 4
        let expectedCRC = XVFBigEndian.readUInt32(bytes, at: crcOffset)
        let actualCRC = XVFCRC32C.checksum(bytes[0..<crcOffset])
        guard expectedCRC == actualCRC else {
            throw XVFAECReferenceProtocolError.badCRC(
                expected: expectedCRC,
                actual: actualCRC
            )
        }
        return XVFAECReferencePacket(
            sequence: XVFBigEndian.readUInt32(bytes, at: 8),
            payload: Data(bytes[20..<crcOffset])
        )
    }

    public static func encode(_ packet: XVFAECReferencePacket) throws -> Data {
        guard packet.payload.count == XVFAECReferenceV1.payloadBytes else {
            throw XVFAECReferenceProtocolError.wrongPacketLength(
                Int(XVFAECReferenceV1.headerBytes) + packet.payload.count + 4
            )
        }
        var bytes = [UInt8](repeating: 0, count: XVFAECReferenceV1.packetBytes)
        bytes.replaceSubrange(0..<4, with: XVFAECReferenceV1.magic)
        bytes[4] = XVFAECReferenceV1.version
        bytes[5] = XVFAECReferenceV1.headerBytes
        XVFBigEndian.writeUInt32(packet.sequence, to: &bytes, at: 8)
        XVFBigEndian.writeUInt32(
            UInt32(XVFAECReferenceV1.sampleRate),
            to: &bytes,
            at: 12
        )
        XVFBigEndian.writeUInt16(
            UInt16(XVFAECReferenceV1.samplesPerPacket),
            to: &bytes,
            at: 16
        )
        bytes[18] = 1
        bytes[19] = 16
        bytes.replaceSubrange(20..<(20 + packet.payload.count), with: packet.payload)
        let crcOffset = XVFAECReferenceV1.packetBytes - 4
        XVFBigEndian.writeUInt32(
            XVFCRC32C.checksum(bytes[0..<crcOffset]),
            to: &bytes,
            at: crcOffset
        )
        return Data(bytes)
    }
}
