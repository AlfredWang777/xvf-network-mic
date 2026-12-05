import Testing
@testable import XVFNetworkClientKit

@Suite("XVF virtual microphone monitor")
struct VirtualMicrophoneMonitorTests {
    @Test("real-time queue errors remain visible until the monitor resets")
    func queueErrorIsRecordedAndReset() throws {
        let meter = try XVFRTSignalMeter(activeRMSThreshold: 0.001)

        #expect(meter.queueErrorStatus == 0)
        meter.recordQueueError(-50)
        #expect(meter.queueErrorStatus == -50)
        meter.reset()
        #expect(meter.queueErrorStatus == 0)
    }
}
