import Foundation

public enum XVFSignalMeter {
    public static func pcm16LE(
        _ payload: Data,
        activeRMSThreshold: Double,
        nowUptime: TimeInterval,
        previousLastActiveUptime: TimeInterval?
    ) -> XVFSignalLevel {
        guard payload.count >= 2, payload.count.isMultiple(of: 2) else {
            return XVFSignalLevel(
                lastCallbackUptime: nowUptime,
                lastActiveUptime: previousLastActiveUptime
            )
        }
        var sumSquares = 0.0
        var peak = 0.0
        var zeroCount = 0
        let sampleCount = payload.count / 2
        payload.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for index in 0..<sampleCount {
                let offset = index * 2
                let bits = UInt16(bytes[offset])
                    | UInt16(bytes[offset + 1]) << 8
                let value = Double(Int16(bitPattern: bits)) / 32_768
                sumSquares += value * value
                peak = max(peak, abs(value))
                if bits == 0 { zeroCount += 1 }
            }
        }
        let rms = sqrt(sumSquares / Double(sampleCount))
        return XVFSignalLevel(
            rms: rms,
            peak: peak,
            zeroFraction: Double(zeroCount) / Double(sampleCount),
            lastCallbackUptime: nowUptime,
            lastActiveUptime: rms >= activeRMSThreshold
                ? nowUptime
                : previousLastActiveUptime
        )
    }
}
