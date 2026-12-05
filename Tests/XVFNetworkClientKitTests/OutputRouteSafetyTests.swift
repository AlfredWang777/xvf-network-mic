import CoreAudio
import Testing
import XVFNetworkBridgeCore
@testable import XVFNetworkClientKit

@Suite("XVF virtual microphone output safety")
struct OutputRouteSafetyTests {
    @Test("exact configured output device is accepted")
    func acceptsExpectedDevice() throws {
        try XVFOutputRouteSafety.validate(expected: 92, actual: 92)
    }

    @Test("any different output device is rejected")
    func rejectsFallbackDevice() {
        #expect(throws: XVFAudioDeviceError.self) {
            try XVFOutputRouteSafety.validate(expected: 92, actual: 41)
        }
    }

    @Test("default topology writes Loopback and reads it back")
    func defaultLoopbackMirrorTopology() {
        let configuration = XVFNetworkClientConfiguration()
        #expect(configuration.metadataPort == XVFHardwareTelemetryV1.defaultPort)
        #expect(configuration.outputDeviceUID == XVFAudioDevices.loopbackDeviceUID)
        #expect(configuration.loopbackInputDeviceUID == XVFAudioDevices.loopbackDeviceUID)
    }

    @Test("empty output UID is rejected")
    func rejectsEmptyOutputUID() {
        #expect(throws: XVFAudioDeviceError.self) {
            try XVFOutputDevicePolicy.target(for: "  \n ")
        }
    }

    @Test("only an exact UID matches")
    func requiresExactUID() throws {
        let first = output(id: 41, uid: "virtual.a", name: "XVF 网络麦克风")
        let second = output(id: 42, uid: "virtual.b", name: "XVF 网络麦克风")
        #expect(try XVFOutputDevicePolicy.exactMatch(for: "virtual.b", in: [first, second]) == second)
        #expect(try XVFOutputDevicePolicy.exactMatch(for: "XVF 网络麦克风", in: [first, second]) == nil)
    }

    @Test("production accepts only virtual duplex stereo")
    func acceptsVirtualDuplexDevice() throws {
        let loopback = output(id: 51, uid: "virtual.loopback", name: "XVF 网络麦克风", inputChannels: 2, transportType: kAudioDeviceTransportTypeVirtual)
        try XVFOutputDevicePolicy.validate(loopback)

        let outputOnly = output(id: 52, uid: "virtual.output-only", name: "Output Only", inputChannels: 0, transportType: kAudioDeviceTransportTypeVirtual)
        #expect(throws: XVFAudioDeviceError.self) {
            try XVFOutputDevicePolicy.validate(outputOnly)
        }

        let physicalDuplex = output(id: 53, uid: "usb.headset", name: "USB Headset", inputChannels: 2, transportType: kAudioDeviceTransportTypeUSB)
        #expect(throws: XVFAudioDeviceError.self) {
            try XVFOutputDevicePolicy.validate(physicalDuplex)
        }
    }

    @Test("every output graph rejects a changed hardware sample rate")
    func rejectsChangedSampleRate() throws {
        try XVFOutputRouteSafety.validateSampleRate(expected: 48_000, actual: 48_000)
        #expect(throws: XVFAudioDeviceError.self) {
            try XVFOutputRouteSafety.validateSampleRate(expected: 48_000, actual: 44_100)
        }
    }

    private func output(
        id: AudioDeviceID,
        uid: String,
        name: String,
        inputChannels: UInt32 = 0,
        transportType: UInt32 = kAudioDeviceTransportTypeUSB
    ) -> XVFOutputDevice {
        XVFOutputDevice(
            deviceID: id,
            uid: uid,
            name: name,
            sampleRate: 48_000,
            channels: 2,
            inputChannels: inputChannels,
            transportType: transportType,
            isDefaultOutput: false,
            isDefaultSystemOutput: false
        )
    }
}
