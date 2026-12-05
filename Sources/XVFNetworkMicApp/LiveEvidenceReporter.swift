import Foundation
import XVFNetworkBridgeCore
import XVFNetworkClientKit

private struct XVFLiveConfigurationEvidence: Codable {
    let source: String
    let bindAddress: String
    let port: UInt16
    let metadataPort: UInt16
    let senderAddress: String?
    let deviceID: String?
    let outputDeviceUID: String
    let loopbackInputDeviceUID: String
    let jitterMilliseconds: Int
    let metricsInterval: TimeInterval
}

private struct XVFLiveOutputEvidence: Codable {
    let requestedUID: String
    let resolvedUID: String
    let resolvedDeviceID: UInt32
    let resolvedName: String
    let currentDeviceVerified: Bool
    let verificationMethod: String
}

private struct XVFLiveEvidenceSnapshot: Codable {
    let schema: String
    let revision: UInt64
    let updatedAtUTC: String
    let state: String
    let configuration: XVFLiveConfigurationEvidence?
    let output: XVFLiveOutputEvidence?
    let serviceRunning: Bool
    let healthState: String?
    let healthReason: String?
    let rendererRunning: Bool
    let metrics: XVFBridgeMetrics?
    let error: String?
    let shutdownReason: String?
}

final class XVFNetworkMicLiveEvidenceReporter: @unchecked Sendable {
    private static let optInValue = "I_ACCEPT_LIVE_AUDIO_AND_CONTAMINATION"

    private let path: URL
    private let lock = NSLock()
    private var revision: UInt64 = 0
    private var configuration: XVFLiveConfigurationEvidence?
    private var outputDevice: XVFOutputDevice?

    static func fromProcessEnvironment(
        _ environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> XVFNetworkMicLiveEvidenceReporter? {
        guard environment["XVF_NETWORK_MIC_E2E_OPT_IN"] == optInValue,
              let rawPath = environment["XVF_NETWORK_MIC_E2E_STATUS_PATH"],
              rawPath.hasPrefix("/") else {
            return nil
        }
        return XVFNetworkMicLiveEvidenceReporter(
            path: URL(fileURLWithPath: rawPath)
        )
    }

    private init(path: URL) {
        self.path = path
    }

    func recordConfiguration(
        _ composition: XVFNetworkMicServiceComposition,
        outputDevice: XVFOutputDevice
    ) {
        let value = composition.clientConfiguration
        lock.lock()
        configuration = XVFLiveConfigurationEvidence(
            source: "UserDefaults.standard",
            bindAddress: value.bindAddress,
            port: value.port,
            metadataPort: value.metadataPort,
            senderAddress: value.senderAddress,
            deviceID: value.deviceID.map { String(format: "%012llx", $0) },
            outputDeviceUID: value.outputDeviceUID,
            loopbackInputDeviceUID: value.loopbackInputDeviceUID,
            jitterMilliseconds: value.jitterMilliseconds,
            metricsInterval: value.metricsInterval
        )
        self.outputDevice = outputDevice
        writeLocked(
            state: "configured",
            serviceRunning: false,
            health: nil,
            metrics: nil,
            error: nil,
            shutdownReason: nil
        )
        lock.unlock()
    }

    func recordWaiting(metrics: XVFBridgeMetrics?) {
        record(
            state: "waitingForAudio",
            serviceRunning: true,
            health: nil,
            metrics: metrics
        )
    }

    func recordHealth(
        _ health: XVFHealthSnapshot,
        metrics: XVFBridgeMetrics?
    ) {
        let ready = health.render.engineRunning
            && (health.state == .active || health.state == .healthyIdle)
        record(
            state: ready ? "ready" : "waitingForAudio",
            serviceRunning: true,
            health: health,
            metrics: metrics
        )
    }

    func recordFailure(_ message: String, metrics: XVFBridgeMetrics? = nil) {
        record(
            state: "failed",
            serviceRunning: false,
            health: nil,
            metrics: metrics,
            error: message
        )
    }

    func recordStopped(
        metrics: XVFBridgeMetrics?,
        reason: String
    ) {
        record(
            state: "stopped",
            serviceRunning: false,
            health: nil,
            metrics: metrics,
            shutdownReason: reason
        )
    }

    private func record(
        state: String,
        serviceRunning: Bool,
        health: XVFHealthSnapshot?,
        metrics: XVFBridgeMetrics?,
        error: String? = nil,
        shutdownReason: String? = nil
    ) {
        lock.lock()
        writeLocked(
            state: state,
            serviceRunning: serviceRunning,
            health: health,
            metrics: metrics,
            error: error,
            shutdownReason: shutdownReason
        )
        lock.unlock()
    }

    private func writeLocked(
        state: String,
        serviceRunning: Bool,
        health: XVFHealthSnapshot?,
        metrics: XVFBridgeMetrics?,
        error: String?,
        shutdownReason: String?
    ) {
        revision &+= 1
        let rendererRunning = health?.render.engineRunning ?? false
        let output = outputDevice.map {
            XVFLiveOutputEvidence(
                requestedUID: configuration?.outputDeviceUID ?? $0.uid,
                resolvedUID: $0.uid,
                resolvedDeviceID: $0.deviceID,
                resolvedName: $0.name,
                currentDeviceVerified: rendererRunning,
                verificationMethod: (
                    "AudioQueue CurrentDevice UID is checked at graph start "
                        + "and continuously while rendererRunning is true"
                )
            )
        }
        let snapshot = XVFLiveEvidenceSnapshot(
            schema: "xvf-network-mic-live-evidence-v1",
            revision: revision,
            updatedAtUTC: ISO8601DateFormatter().string(from: Date()),
            state: state,
            configuration: configuration,
            output: output,
            serviceRunning: serviceRunning,
            healthState: health?.state.rawValue,
            healthReason: health?.reason.rawValue,
            rendererRunning: rendererRunning,
            metrics: metrics,
            error: error,
            shutdownReason: shutdownReason
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: path, options: .atomic)
    }
}
