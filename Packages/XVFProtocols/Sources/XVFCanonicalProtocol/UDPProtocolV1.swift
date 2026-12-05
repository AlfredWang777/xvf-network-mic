import Foundation

public enum XVFUDPv1 {
    public static let magic = Data([0x58, 0x56, 0x46, 0x31])
    public static let version: UInt8 = 1
    public static let headerBytes = 40
    public static let sampleRate = 16_000
    public static let samplesPerPacket = 320
    public static let payloadBytes = 640
    public static let packetBytes = 680
    public static let sampleFormatPCM16LE: UInt8 = 1
    public static let channels: UInt8 = 1
}

public struct XVFPacketFlags: OptionSet, Sendable, Codable, Equatable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    public static let discontinuity = Self(rawValue: 1 << 0)
    public static let i2sOverflow = Self(rawValue: 1 << 1)
    public static let queueDrop = Self(rawValue: 1 << 2)
    public static let streamStart = Self(rawValue: 1 << 3)
    public static let muted = Self(rawValue: 1 << 4)
    public static let known: Self = [
        .discontinuity,
        .i2sOverflow,
        .queueDrop,
        .streamStart,
        .muted,
    ]
}

public struct XVFUDPPacket: Sendable, Equatable {
    public let flags: XVFPacketFlags
    public let deviceID: UInt64
    public let bootID: UInt32
    public let sequence: UInt32
    public let firstSampleIndex: UInt64
    public let payload: Data

    public init(
        flags: XVFPacketFlags,
        deviceID: UInt64,
        bootID: UInt32,
        sequence: UInt32,
        firstSampleIndex: UInt64,
        payload: Data
    ) {
        self.flags = flags
        self.deviceID = deviceID
        self.bootID = bootID
        self.sequence = sequence
        self.firstSampleIndex = firstSampleIndex
        self.payload = payload
    }

    public var deviceIDHex: String {
        String(format: "%012llx", deviceID)
    }

    public var bootIDHex: String {
        String(format: "%08x", bootID)
    }
}

public enum XVFUDPProtocolError: Error, Sendable, Equatable, LocalizedError {
    case wrongPacketLength(Int)
    case badMagic
    case unsupportedVersion(UInt8)
    case unsupportedHeaderLength(UInt8)
    case unknownFlags(UInt16)
    case unexpectedSampleRate(UInt16)
    case unexpectedSamplesPerPacket(UInt16)
    case unexpectedPayloadLength(UInt16)
    case unexpectedSampleFormat(UInt8)
    case unexpectedChannels(UInt8)
    case unalignedSampleIndex(UInt64)
    case payloadLength(Int)

    public var errorDescription: String? {
        switch self {
        case let .wrongPacketLength(length):
            "UDP datagram 长度 \(length)，预期 \(XVFUDPv1.packetBytes)"
        case .badMagic:
            "UDP magic 不是 XVF1"
        case let .unsupportedVersion(version):
            "不支持 UDP 协议版本 \(version)"
        case let .unsupportedHeaderLength(length):
            "不支持 header 长度 \(length)"
        case let .unknownFlags(flags):
            "UDP 包含未知 flags 0x\(String(flags, radix: 16))"
        case let .unexpectedSampleRate(rate):
            "采样率 \(rate) 不符合冻结协议"
        case let .unexpectedSamplesPerPacket(samples):
            "每包采样数 \(samples) 不符合冻结协议"
        case let .unexpectedPayloadLength(length):
            "payload 长度 \(length) 不符合冻结协议"
        case let .unexpectedSampleFormat(format):
            "采样格式 \(format) 不符合冻结协议"
        case let .unexpectedChannels(channels):
            "声道数 \(channels) 不符合冻结协议"
        case let .unalignedSampleIndex(index):
            "sample index \(index) 未按 320 对齐"
        case let .payloadLength(length):
            "测试 payload 长度 \(length)，预期 \(XVFUDPv1.payloadBytes)"
        }
    }
}

public enum XVFUDPCodec {
    public static func parse(_ datagram: Data) throws -> XVFUDPPacket {
        guard datagram.count == XVFUDPv1.packetBytes else {
            throw XVFUDPProtocolError.wrongPacketLength(datagram.count)
        }
        let bytes = [UInt8](datagram)
        guard Data(bytes[0..<4]) == XVFUDPv1.magic else {
            throw XVFUDPProtocolError.badMagic
        }
        guard bytes[4] == XVFUDPv1.version else {
            throw XVFUDPProtocolError.unsupportedVersion(bytes[4])
        }
        guard bytes[5] == UInt8(XVFUDPv1.headerBytes) else {
            throw XVFUDPProtocolError.unsupportedHeaderLength(bytes[5])
        }
        let flagsRaw = XVFBigEndian.readUInt16(bytes, at: 6)
        guard flagsRaw & ~XVFPacketFlags.known.rawValue == 0 else {
            throw XVFUDPProtocolError.unknownFlags(flagsRaw)
        }
        let sampleRate = XVFBigEndian.readUInt16(bytes, at: 32)
        guard sampleRate == UInt16(XVFUDPv1.sampleRate) else {
            throw XVFUDPProtocolError.unexpectedSampleRate(sampleRate)
        }
        let samplesPerPacket = XVFBigEndian.readUInt16(bytes, at: 34)
        guard samplesPerPacket == UInt16(XVFUDPv1.samplesPerPacket) else {
            throw XVFUDPProtocolError.unexpectedSamplesPerPacket(samplesPerPacket)
        }
        let payloadBytes = XVFBigEndian.readUInt16(bytes, at: 36)
        guard payloadBytes == UInt16(XVFUDPv1.payloadBytes) else {
            throw XVFUDPProtocolError.unexpectedPayloadLength(payloadBytes)
        }
        guard bytes[38] == XVFUDPv1.sampleFormatPCM16LE else {
            throw XVFUDPProtocolError.unexpectedSampleFormat(bytes[38])
        }
        guard bytes[39] == XVFUDPv1.channels else {
            throw XVFUDPProtocolError.unexpectedChannels(bytes[39])
        }
        let firstSampleIndex = XVFBigEndian.readUInt64(bytes, at: 24)
        guard firstSampleIndex.isMultiple(
            of: UInt64(XVFUDPv1.samplesPerPacket)
        ) else {
            throw XVFUDPProtocolError.unalignedSampleIndex(firstSampleIndex)
        }
        return XVFUDPPacket(
            flags: XVFPacketFlags(rawValue: flagsRaw),
            deviceID: XVFBigEndian.readUInt64(bytes, at: 8),
            bootID: XVFBigEndian.readUInt32(bytes, at: 16),
            sequence: XVFBigEndian.readUInt32(bytes, at: 20),
            firstSampleIndex: firstSampleIndex,
            payload: datagram.subdata(in: XVFUDPv1.headerBytes..<datagram.count)
        )
    }

    public static func encodeFixture(_ packet: XVFUDPPacket) throws -> Data {
        guard packet.payload.count == XVFUDPv1.payloadBytes else {
            throw XVFUDPProtocolError.payloadLength(packet.payload.count)
        }
        var bytes = [UInt8](repeating: 0, count: XVFUDPv1.packetBytes)
        bytes.replaceSubrange(0..<4, with: XVFUDPv1.magic)
        bytes[4] = XVFUDPv1.version
        bytes[5] = UInt8(XVFUDPv1.headerBytes)
        XVFBigEndian.writeUInt16(packet.flags.rawValue, to: &bytes, at: 6)
        XVFBigEndian.writeUInt64(packet.deviceID, to: &bytes, at: 8)
        XVFBigEndian.writeUInt32(packet.bootID, to: &bytes, at: 16)
        XVFBigEndian.writeUInt32(packet.sequence, to: &bytes, at: 20)
        XVFBigEndian.writeUInt64(packet.firstSampleIndex, to: &bytes, at: 24)
        XVFBigEndian.writeUInt16(
            UInt16(XVFUDPv1.sampleRate),
            to: &bytes,
            at: 32
        )
        XVFBigEndian.writeUInt16(
            UInt16(XVFUDPv1.samplesPerPacket),
            to: &bytes,
            at: 34
        )
        XVFBigEndian.writeUInt16(
            UInt16(XVFUDPv1.payloadBytes),
            to: &bytes,
            at: 36
        )
        bytes[38] = XVFUDPv1.sampleFormatPCM16LE
        bytes[39] = XVFUDPv1.channels
        bytes.replaceSubrange(
            XVFUDPv1.headerBytes..<XVFUDPv1.packetBytes,
            with: packet.payload
        )
        return Data(bytes)
    }
}
