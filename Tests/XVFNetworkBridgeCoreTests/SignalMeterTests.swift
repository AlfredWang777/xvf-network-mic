import Foundation
import Testing
@testable import XVFNetworkBridgeCore

@Suite("XVF signal meter")
struct SignalMeterTests {
    @Test("PCM16LE level and zero fraction are deterministic")
    func pcmMeter() {
        let samples: [Int16] = [0, 16_384, -16_384, 0]
        var bytes: [UInt8] = []
        for sample in samples {
            let value = UInt16(bitPattern: sample)
            bytes.append(UInt8(truncatingIfNeeded: value))
            bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        }
        let meter = XVFSignalMeter.pcm16LE(
            Data(bytes),
            activeRMSThreshold: 0.1,
            nowUptime: 5,
            previousLastActiveUptime: nil
        )
        #expect(abs(meter.rms - sqrt(0.125)) < 0.000_001)
        #expect(meter.peak == 0.5)
        #expect(meter.zeroFraction == 0.5)
        #expect(meter.lastActiveUptime == 5)
    }

    @Test("digital silence uses the documented minus one hundred dB floor")
    func silenceFloor() {
        let meter = XVFSignalMeter.pcm16LE(
            Data(repeating: 0, count: 640),
            activeRMSThreshold: 0.001,
            nowUptime: 8,
            previousLastActiveUptime: nil
        )
        #expect(meter.rmsDBFS == -100)
        #expect(meter.peakDBFS == -100)
        #expect(meter.zeroFraction == 1)
        #expect(meter.lastActiveUptime == nil)
    }

    @Test("malformed empty payload remains a safe callback observation")
    func malformedPayload() {
        let meter = XVFSignalMeter.pcm16LE(
            Data(),
            activeRMSThreshold: 0.001,
            nowUptime: 9,
            previousLastActiveUptime: 7
        )
        #expect(meter.rmsDBFS == -100)
        #expect(meter.lastCallbackUptime == 9)
        #expect(meter.lastActiveUptime == 7)
    }
}
