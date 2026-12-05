import Foundation

public struct XVFBridgeMetrics: Sendable, Codable, Equatable {
    public let schema: String
    public let timestampUTC: String
    public let senderAddress: String?
    public let invalidDatagrams: Int
    public let unexpectedSenders: Int
    public let rendererRestarts: Int
    public let rendererRestartFailures: Int
    public let jitter: XVFJitterMetrics
    public let audio: XVFAudioRingSnapshot

    public init(
        date: Date = Date(),
        senderAddress: String?,
        invalidDatagrams: Int,
        unexpectedSenders: Int,
        rendererRestarts: Int = 0,
        rendererRestartFailures: Int = 0,
        jitter: XVFJitterMetrics,
        audio: XVFAudioRingSnapshot
    ) {
        schema = "xvf-network-bridge-metrics-v1"
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        timestampUTC = formatter.string(from: date)
        self.senderAddress = senderAddress
        self.invalidDatagrams = invalidDatagrams
        self.unexpectedSenders = unexpectedSenders
        self.rendererRestarts = rendererRestarts
        self.rendererRestartFailures = rendererRestartFailures
        self.jitter = jitter
        self.audio = audio
    }
}
