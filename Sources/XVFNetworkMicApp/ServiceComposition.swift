import Foundation
import XVFNetworkClientKit

struct XVFNetworkMicServiceComposition {
    let persistedConfiguration: XVFNetworkMicPersistedConfiguration
    let clientConfiguration: XVFNetworkClientConfiguration

    static func load(
        from defaults: UserDefaults
    ) throws -> XVFNetworkMicServiceComposition {
        configuration(
            from: try XVFNetworkMicPersistedConfiguration.load(
                from: defaults
            ),
            loopbackMonitorEnabled: defaults.bool(
                forKey: "xvf.loopbackMonitorEnabled"
            ),
            aecReferenceEnabled: defaults.bool(
                forKey: "xvf.aecReferenceEnabled"
            )
        )
    }

    static func configuration(
        from persisted: XVFNetworkMicPersistedConfiguration,
        loopbackMonitorEnabled: Bool = false,
        aecReferenceEnabled: Bool = false
    ) -> XVFNetworkMicServiceComposition {
        XVFNetworkMicServiceComposition(
            persistedConfiguration: persisted,
            clientConfiguration: XVFNetworkClientConfiguration(
                bindAddress: persisted.bindAddress,
                port: persisted.port,
                senderAddress: persisted.senderAddress,
                deviceID: persisted.deviceID,
                outputDeviceUID: persisted.outputDeviceUID,
                loopbackInputDeviceUID: persisted.outputDeviceUID,
                jitterMilliseconds: 160,
                metricsInterval: 5,
                loopbackMonitorEnabled: loopbackMonitorEnabled,
                aecReferenceTargetAddress: persisted.senderAddress,
                aecReferenceEnabled: aecReferenceEnabled
            )
        )
    }

    func makeService() -> XVFNetworkClientService {
        XVFNetworkClientService(configuration: clientConfiguration)
    }
}
