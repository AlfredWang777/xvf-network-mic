import Foundation
import Testing
import XVFNetworkClientKit
@testable import XVFNetworkMicApp

@Suite("XVF persisted configuration")
struct PersistedConfigurationTests {
    @Test("missing values retain the validated production defaults")
    func defaultsRemainUsable() throws {
        let resolution = try XVFNetworkMicPersistedConfiguration.resolve([:])
        let configuration = resolution.configuration
        #expect(configuration.bindAddress == "192.0.2.10")
        #expect(configuration.port == 12_345)
        #expect(configuration.senderAddress == "192.0.2.40")
        #expect(configuration.deviceID == 0x0000_5e00_5301)
        #expect(configuration.outputDeviceUID == XVFAudioDevices.loopbackDeviceUID)
        #expect(!resolution.shouldPersistOutputUID)
    }

    @Test("valid persisted values are parsed without disabling either whitelist")
    func parsesValidValues() throws {
        let uid = "com.rogueamoeba.Loopback::test"
        let resolution = try XVFNetworkMicPersistedConfiguration.resolve([
            XVFNetworkMicPersistedConfiguration.bindAddressKey: "0.0.0.0",
            XVFNetworkMicPersistedConfiguration.portKey: "65535",
            XVFNetworkMicPersistedConfiguration.senderAddressKey: "127.0.0.1",
            XVFNetworkMicPersistedConfiguration.deviceIDKey: "AABBCCDDEEFF",
            XVFNetworkMicPersistedConfiguration.outputDeviceUIDKey: uid,
        ])
        #expect(resolution.configuration.bindAddress == "0.0.0.0")
        #expect(resolution.configuration.port == 65_535)
        #expect(resolution.configuration.senderAddress == "127.0.0.1")
        #expect(resolution.configuration.deviceID == 0xaabb_ccdd_eeff)
        #expect(resolution.configuration.outputDeviceUID == uid)
    }

    @Test("out-of-range and malformed ports fail instead of trapping")
    func rejectsInvalidPorts() {
        for value: Any in [0, -1, 65_536, "12.5", "", true] {
            expectInvalid([XVFNetworkMicPersistedConfiguration.portKey: value], key: XVFNetworkMicPersistedConfiguration.portKey)
        }
    }

    @Test("invalid sender and device IDs cannot silently remove whitelists")
    func rejectsInvalidWhitelistValues() {
        expectInvalid([XVFNetworkMicPersistedConfiguration.senderAddressKey: ""], key: XVFNetworkMicPersistedConfiguration.senderAddressKey)
        expectInvalid([XVFNetworkMicPersistedConfiguration.senderAddressKey: "device.local"], key: XVFNetworkMicPersistedConfiguration.senderAddressKey)
        expectInvalid([XVFNetworkMicPersistedConfiguration.deviceIDKey: ""], key: XVFNetworkMicPersistedConfiguration.deviceIDKey)
        expectInvalid([XVFNetworkMicPersistedConfiguration.deviceIDKey: "not-a-device"], key: XVFNetworkMicPersistedConfiguration.deviceIDKey)
        expectInvalid([XVFNetworkMicPersistedConfiguration.deviceIDKey: "00112233445566"], key: XVFNetworkMicPersistedConfiguration.deviceIDKey)
    }

    @Test("bind and sender values must be canonical IPv4 addresses")
    func rejectsInvalidAddresses() {
        for value in ["10.10.10", "10.10.10.256", "10.10.010.1", "::1"] {
            expectInvalid([XVFNetworkMicPersistedConfiguration.bindAddressKey: value], key: XVFNetworkMicPersistedConfiguration.bindAddressKey)
        }
    }

    @Test("empty output UID fails visibly")
    func rejectsEmptyOutputUID() {
        expectInvalid([XVFNetworkMicPersistedConfiguration.outputDeviceUIDKey: ""], key: XVFNetworkMicPersistedConfiguration.outputDeviceUIDKey)
    }

    @Test("exact Loopback UID feeds both output and monitor")
    func loopbackUIDFeedsServiceComposition() throws {
        let uid = "com.rogueamoeba.Loopback::test"
        let composition = XVFNetworkMicServiceComposition.configuration(
            from: try XVFNetworkMicPersistedConfiguration.resolve([
                XVFNetworkMicPersistedConfiguration.outputDeviceUIDKey: uid,
            ]).configuration
        )
        #expect(composition.clientConfiguration.outputDeviceUID == uid)
        #expect(composition.clientConfiguration.loopbackInputDeviceUID == uid)
    }

    @Test("UserDefaults feeds the exact production service composition")
    func defaultsFeedServiceComposition() throws {
        let suiteName = "xvf-service-composition-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let uid = "com.rogueamoeba.Loopback::test"
        defaults.set("127.0.0.1", forKey: "xvf.bindAddress")
        defaults.set(24_680, forKey: "xvf.port")
        defaults.set("127.0.0.2", forKey: "xvf.senderAddress")
        defaults.set("001122aabbcc", forKey: "xvf.deviceID")
        defaults.set(uid, forKey: "xvf.outputDeviceUID")

        let value = try XVFNetworkMicServiceComposition.load(from: defaults).clientConfiguration
        #expect(value.bindAddress == "127.0.0.1")
        #expect(value.port == 24_680)
        #expect(value.senderAddress == "127.0.0.2")
        #expect(value.deviceID == 0x0011_22aa_bbcc)
        #expect(value.outputDeviceUID == uid)
        #expect(value.loopbackInputDeviceUID == uid)
        #expect(value.jitterMilliseconds == 160)
        #expect(value.metricsInterval == 5)
        #expect(!value.dryRun)
    }

    private func expectInvalid(_ values: [String: Any], key: String) {
        do {
            _ = try XVFNetworkMicPersistedConfiguration.resolve(values)
            Issue.record("expected invalid configuration for \(key)")
        } catch let error as XVFNetworkMicConfigurationError {
            guard case let .invalidValue(actualKey, _, _) = error else {
                Issue.record("unexpected configuration error: \(error)")
                return
            }
            #expect(actualKey == key)
            #expect(error.localizedDescription.contains(key))
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }
}
