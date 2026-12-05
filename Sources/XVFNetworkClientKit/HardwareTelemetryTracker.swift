import Foundation
import XVFCanonicalProtocol
import XVFNetworkBridgeCore

struct XVFAudioTelemetryIdentity: Sendable, Equatable {
    let senderAddress: String
    let deviceID: UInt64
    let bootID: UInt32

    init(
        senderAddress: String,
        deviceID: UInt64,
        bootID: UInt32
    ) {
        self.senderAddress = senderAddress
        self.deviceID = deviceID
        self.bootID = bootID
    }

    init?(packetHealth: XVFPacketHealth) {
        guard let senderAddress = packetHealth.senderAddress,
              let deviceIDText = packetHealth.deviceID,
              let bootIDText = packetHealth.bootID,
              let deviceID = UInt64(deviceIDText, radix: 16),
              let bootID = UInt32(bootIDText, radix: 16) else {
            return nil
        }
        self.init(
            senderAddress: senderAddress,
            deviceID: deviceID,
            bootID: bootID
        )
    }
}

final class XVFHardwareTelemetryTracker: @unchecked Sendable {
    typealias Handler = @Sendable (XVFHardwareTelemetrySnapshot) -> Void

    private static let halfSequenceRange: UInt32 = 0x8000_0000

    private let expectedSender: String?
    private let queue = DispatchQueue(
        label: "com.voicemem0.xvf-network-client.hardware-telemetry",
        qos: .utility
    )
    private let callbackQueue = DispatchQueue(
        label: "com.voicemem0.xvf-network-client.hardware-telemetry.callback",
        qos: .utility
    )
    private let snapshotLock = NSLock()

    private var state = XVFHardwareTelemetrySnapshot()
    private var publishedSnapshot = XVFHardwareTelemetrySnapshot()
    private var handler: Handler?
    private var audioIdentity: XVFAudioTelemetryIdentity?
    private var lastSequence: UInt32?
    private var freshnessTimer: DispatchSourceTimer?
    private var lastNotifiedFreshness: XVFHardwareTelemetryFreshness?

    init(expectedSender: String?) {
        self.expectedSender = expectedSender
    }

    func start() {
        queue.sync {
            freshnessTimer?.cancel()
            freshnessTimer = nil
            state = .init()
            audioIdentity = nil
            lastSequence = nil
            lastNotifiedFreshness = nil
            publishLocked(nowUptime: XVFContinuousClock.now())

            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(
                deadline: .now() + .milliseconds(100),
                repeating: .milliseconds(100),
                leeway: .milliseconds(20)
            )
            timer.setEventHandler { [weak self] in
                self?.publishFreshnessTransition()
            }
            freshnessTimer = timer
            timer.resume()
        }
    }

    func stop() {
        queue.sync {
            freshnessTimer?.cancel()
            freshnessTimer = nil
            audioIdentity = nil
            lastSequence = nil
            state.packet = nil
            state.senderAddress = nil
            state.receivedUptime = nil
            state.receiverError = "硬件遥测接收器未运行"
            publishLocked(nowUptime: XVFContinuousClock.now())
        }
    }

    func setHandler(_ newHandler: Handler?) {
        queue.sync {
            handler = newHandler
            guard newHandler != nil else { return }
            publishLocked(nowUptime: XVFContinuousClock.now())
        }
    }

    func snapshot() -> XVFHardwareTelemetrySnapshot {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return publishedSnapshot
    }

    func markReceiverStarted() {
        queue.sync {
            guard state.receiverError != nil else { return }
            state.receiverError = nil
            publishLocked(nowUptime: XVFContinuousClock.now())
        }
    }

    func markReceiverFailure(_ description: String) {
        queue.sync {
            state.receiverError = description
            publishLocked(nowUptime: XVFContinuousClock.now())
        }
    }

    func setAudioIdentity(_ identity: XVFAudioTelemetryIdentity?) {
        queue.sync {
            guard identity != audioIdentity else { return }
            audioIdentity = identity
            lastSequence = nil
            state.packet = nil
            state.senderAddress = nil
            state.receivedUptime = nil
            publishLocked(nowUptime: XVFContinuousClock.now())
        }
    }

    func ingest(
        datagram: Data,
        sender: String,
        receivedUptime: TimeInterval = XVFContinuousClock.now()
    ) {
        if let expectedSender, sender != expectedSender {
            queue.sync {
                state.unexpectedSenders += 1
                publishLocked(nowUptime: receivedUptime)
            }
            return
        }

        let packet: XVFHardwareTelemetryPacket
        do {
            packet = try XVFHardwareTelemetryCodec.parse(datagram)
        } catch {
            queue.sync {
                state.invalidDatagrams += 1
                publishLocked(nowUptime: receivedUptime)
            }
            return
        }

        queue.sync {
            guard let audioIdentity else {
                // Metadata is intentionally subordinate to the accepted audio
                // stream. A periodic sender will provide another record once
                // XVF1 has established its device and boot identity.
                return
            }
            guard sender == audioIdentity.senderAddress else {
                state.unexpectedSenders += 1
                publishLocked(nowUptime: receivedUptime)
                return
            }
            guard packet.deviceID == audioIdentity.deviceID,
                  packet.bootID == audioIdentity.bootID else {
                state.identityMismatches += 1
                publishLocked(nowUptime: receivedUptime)
                return
            }

            if let lastSequence {
                let forwardDistance = packet.metadataSequence &- lastSequence
                if forwardDistance == 0 {
                    state.duplicateDatagrams += 1
                    publishLocked(nowUptime: receivedUptime)
                    return
                }
                guard forwardDistance < Self.halfSequenceRange else {
                    state.reorderedDatagrams += 1
                    publishLocked(nowUptime: receivedUptime)
                    return
                }
                if forwardDistance > 1 {
                    state.sequenceGaps += Int(forwardDistance - 1)
                }
            }

            lastSequence = packet.metadataSequence
            state.packet = packet
            state.senderAddress = sender
            state.receivedUptime = receivedUptime
            state.receiverError = nil
            publishLocked(nowUptime: receivedUptime)
        }
    }

    private func publishFreshnessTransition() {
        let now = XVFContinuousClock.now()
        let freshness = state.freshness(nowUptime: now)
        guard freshness != lastNotifiedFreshness else { return }
        publishLocked(nowUptime: now)
    }

    private func publishLocked(nowUptime: TimeInterval) {
        let snapshot = state
        snapshotLock.lock()
        publishedSnapshot = snapshot
        snapshotLock.unlock()

        lastNotifiedFreshness = snapshot.freshness(nowUptime: nowUptime)
        guard let handler else { return }
        callbackQueue.async {
            handler(snapshot)
        }
    }
}
