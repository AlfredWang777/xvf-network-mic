import Foundation

/// Big-endian helpers shared by the canonical XVF wire codecs.
public enum XVFBigEndian {
    public static func readUInt16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
    }

    public static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) {
            ($0 << 8) | UInt32(bytes[offset + $1])
        }
    }

    public static func readUInt64(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        (0..<8).reduce(UInt64(0)) {
            ($0 << 8) | UInt64(bytes[offset + $1])
        }
    }

    public static func writeUInt16(
        _ value: UInt16,
        to bytes: inout [UInt8],
        at offset: Int
    ) {
        bytes[offset] = UInt8(truncatingIfNeeded: value >> 8)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value)
    }

    public static func writeUInt32(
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

    public static func writeUInt64(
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
}

/// CRC-32C/Castagnoli: reflected polynomial 0x82F63B78, init/xorout
/// 0xFFFFFFFF. The standard `123456789` vector is 0xE3069283.
public enum XVFCRC32C {
    public static func checksum(_ data: Data) -> UInt32 {
        checksum([UInt8](data))
    }

    public static func checksum<C: Collection>(_ bytes: C) -> UInt32
    where C.Element == UInt8 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                let mask = UInt32(bitPattern: -Int32(crc & 1))
                crc = (crc >> 1) ^ (0x82F6_3B78 & mask)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}
