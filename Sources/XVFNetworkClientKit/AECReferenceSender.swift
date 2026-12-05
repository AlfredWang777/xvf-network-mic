import AudioToolbox
import CXVFAudioRing
import CoreAudio
import Darwin
import Foundation
import XVFCanonicalProtocol

enum XVFAECReferenceError: Error, LocalizedError {
    case cannotCreateSocket(Int32)
    case invalidTarget(String)
    case requiresMacOS14Point2
    case cannotCreateTap(OSStatus)
    case cannotReadTapUID(OSStatus)
    case cannotCreateAggregate(OSStatus)
    case ringAllocationFailed

    var errorDescription: String? {
        switch self {
        case .cannotCreateSocket(let code):
            "无法创建 AEC reference UDP socket，errno=\(code)"
        case .invalidTarget(let address):
            "无效的 AEC reference 目标地址：\(address)"
        case .requiresMacOS14Point2:
            "AEC reference 播放 tap 需要 macOS 14.2 或更高版本"
        case .cannotCreateTap(let status):
            "无法捕获 Mac 播放参考，OSStatus=\(status)"
        case .cannotReadTapUID(let status):
            "无法读取播放 tap UID，OSStatus=\(status)"
        case .cannotCreateAggregate(let status):
            "无法创建私有播放 tap 设备，OSStatus=\(status)"
        case .ringAllocationFailed:
            "无法分配 AEC reference 实时音频环"
        }
    }
}

public struct XVFAECReferenceHealth: Sendable, Equatable {
    public var captureRunning = false
    public var outputDeviceUID: String?
    public var packetsSent: UInt64 = 0
    public var nonSilentPackets: UInt64 = 0
    public var sendFailures: UInt64 = 0
    public var lastPacketUptime: TimeInterval?
    public var failure: String?

    public init(
        captureRunning: Bool = false,
        outputDeviceUID: String? = nil,
        packetsSent: UInt64 = 0,
        nonSilentPackets: UInt64 = 0,
        sendFailures: UInt64 = 0,
        lastPacketUptime: TimeInterval? = nil,
        failure: String? = nil
    ) {
        self.captureRunning = captureRunning
        self.outputDeviceUID = outputDeviceUID
        self.packetsSent = packetsSent
        self.nonSilentPackets = nonSilentPackets
        self.sendFailures = sendFailures
        self.lastPacketUptime = lastPacketUptime
        self.failure = failure
    }
}

final class XVFAECReferenceSender: @unchecked Sendable {
    private let queue = DispatchQueue(
        label: "com.voicemem0.xvf-aec-reference",
        qos: .userInteractive
    )
    private let targetAddress: String
    private let targetPort: UInt16
    private let outputDeviceUID: String
    private var destination = sockaddr_in()
    private var fileDescriptor: Int32 = -1
    private var capture: XVFSystemOutputTap?
    private var timer: DispatchSourceTimer?
    private var sequence: UInt32 = 0
    private var health = XVFAECReferenceHealth()
    private var left = [Float](
        repeating: 0,
        count: XVFAECReferenceV1.samplesPerPacket
    )
    private var right = [Float](
        repeating: 0,
        count: XVFAECReferenceV1.samplesPerPacket
    )

    init(
        targetAddress: String,
        targetPort: UInt16 = XVFAECReferenceV1.defaultPort,
        outputDeviceUID: String
    ) throws {
        self.targetAddress = targetAddress
        self.targetPort = targetPort
        self.outputDeviceUID = outputDeviceUID
        let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else {
            throw XVFAECReferenceError.cannotCreateSocket(errno)
        }
        fileDescriptor = descriptor
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = targetPort.bigEndian
        guard inet_pton(AF_INET, targetAddress, &destination.sin_addr) == 1 else {
            close(descriptor)
            fileDescriptor = -1
            throw XVFAECReferenceError.invalidTarget(targetAddress)
        }
    }

    deinit {
        stop()
        if fileDescriptor >= 0 { close(fileDescriptor) }
    }

    func start() throws {
        try queue.sync {
            guard timer == nil else { return }
            let replacement = XVFSystemOutputTap(outputDeviceUID: outputDeviceUID)
            do {
                try replacement.start()
            } catch {
                health.failure = error.localizedDescription
                throw error
            }
            capture = replacement
            health = XVFAECReferenceHealth(
                captureRunning: true,
                outputDeviceUID: outputDeviceUID
            )
            sequence = 0
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(
                deadline: .now(),
                repeating: .milliseconds(10),
                leeway: .milliseconds(1)
            )
            source.setEventHandler { [weak self] in self?.sendFrame() }
            timer = source
            source.resume()
        }
    }

    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            capture?.stop()
            capture = nil
            health.captureRunning = false
        }
    }

    func snapshot() -> XVFAECReferenceHealth {
        queue.sync { health }
    }

    private func sendFrame() {
        guard let capture else { return }
        left.withUnsafeMutableBufferPointer { leftBuffer in
            right.withUnsafeMutableBufferPointer { rightBuffer in
                guard let leftAddress = leftBuffer.baseAddress,
                      let rightAddress = rightBuffer.baseAddress else { return }
                _ = capture.render(
                    left: leftAddress,
                    right: rightAddress,
                    frames: UInt32(leftBuffer.count)
                )
            }
        }
        var payload = Data(capacity: XVFAECReferenceV1.payloadBytes)
        var nonSilent = false
        for sample in left {
            nonSilent = nonSilent || abs(sample) > 0.000_1
            let scaled = Int32((max(-1, min(0.999_969, sample)) * 32_768).rounded())
            let pcm = UInt16(bitPattern: Int16(clamping: scaled))
            payload.append(UInt8(truncatingIfNeeded: pcm))
            payload.append(UInt8(truncatingIfNeeded: pcm >> 8))
        }
        guard let datagram = try? XVFAECReferenceCodec.encode(
            XVFAECReferencePacket(sequence: sequence, payload: payload)
        ) else { return }
        sequence &+= 1
        let sent = datagram.withUnsafeBytes { bytes in
            withUnsafePointer(to: &destination) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(
                        fileDescriptor,
                        bytes.baseAddress,
                        bytes.count,
                        0,
                        $0,
                        socklen_t(MemoryLayout<sockaddr_in>.size)
                    )
                }
            }
        }
        if sent == datagram.count {
            health.packetsSent &+= 1
            if nonSilent { health.nonSilentPackets &+= 1 }
            health.lastPacketUptime = XVFContinuousClock.now()
            health.failure = nil
        } else {
            health.sendFailures &+= 1
            health.failure = "AEC reference UDP 发送失败，errno=\(errno)"
        }
    }
}

private final class XVFAudioRingOwner: @unchecked Sendable {
    let pointer: OpaquePointer

    init?(
        capacity: UInt32,
        inputSampleRate: Double,
        outputSampleRate: Double
    ) {
        guard let pointer = xvf_audio_ring_create(
            capacity,
            inputSampleRate,
            outputSampleRate
        ) else { return nil }
        self.pointer = pointer
    }

    deinit {
        xvf_audio_ring_destroy(pointer)
    }
}

private final class XVFSystemOutputTap: @unchecked Sendable {
    private let outputDeviceUID: String
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var input: XVFAudioQueueInput?
    private var ringOwner: XVFAudioRingOwner?

    init(outputDeviceUID: String) {
        self.outputDeviceUID = outputDeviceUID
    }

    func start() throws {
        guard input == nil else { return }
        guard #available(macOS 14.2, *) else {
            throw XVFAECReferenceError.requiresMacOS14Point2
        }
        let description = CATapDescription(
            excludingProcesses: [],
            deviceUID: outputDeviceUID,
            stream: 0
        )
        description.name = "XVF AEC Playback Reference"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var newTap = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &newTap)
        guard tapStatus == noErr else {
            throw XVFAECReferenceError.cannotCreateTap(tapStatus)
        }
        tapID = newTap
        do {
            let tapUID = try readTapUID(newTap)
            let tapEntry: [String: Any] = [
                kAudioSubTapUIDKey: tapUID,
                kAudioSubTapDriftCompensationKey: true,
            ]
            let aggregateUID =
                "com.voicemem0.xvf-aec-reference.\(UUID().uuidString)"
            let aggregateDescription: [String: Any] = [
                kAudioAggregateDeviceNameKey: "XVF AEC Reference",
                kAudioAggregateDeviceUIDKey: aggregateUID,
                kAudioAggregateDeviceTapListKey: [tapEntry],
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceIsPrivateKey: true,
            ]
            var newAggregate = AudioObjectID(kAudioObjectUnknown)
            let aggregateStatus = AudioHardwareCreateAggregateDevice(
                aggregateDescription as CFDictionary,
                &newAggregate
            )
            guard aggregateStatus == noErr else {
                throw XVFAECReferenceError.cannotCreateAggregate(aggregateStatus)
            }
            aggregateID = newAggregate
            try startInput(deviceUID: aggregateUID)
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        input?.stop()
        input = nil
        ringOwner = nil
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            if #available(macOS 14.2, *) {
                AudioHardwareDestroyProcessTap(tapID)
            }
            tapID = kAudioObjectUnknown
        }
    }

    func render(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frames: UInt32
    ) -> UInt32 {
        guard let ringOwner else {
            left.initialize(repeating: 0, count: Int(frames))
            right.initialize(repeating: 0, count: Int(frames))
            return 0
        }
        return xvf_audio_ring_render_stereo(
            ringOwner.pointer,
            left,
            right,
            frames
        )
    }

    private func startInput(deviceUID: String) throws {
        guard let owner = XVFAudioRingOwner(
            capacity: 16_384,
            inputSampleRate: 48_000,
            outputSampleRate: Double(XVFAECReferenceV1.sampleRate)
        ) else {
            throw XVFAECReferenceError.ringAllocationFailed
        }
        xvf_audio_ring_set_resume_threshold(
            owner.pointer,
            UInt32(XVFAECReferenceV1.samplesPerPacket)
        )
        let replacement = try XVFAudioQueueInput(
            deviceUID: deviceUID,
            sampleRate: 48_000,
            channels: 2
        ) { samples, count in
            _ = xvf_audio_ring_write_f32_interleaved_mix(
                owner.pointer,
                samples,
                2,
                count / 2
            )
        }
        try replacement.start()
        ringOwner = owner
        input = replacement
    }

    private func readTapUID(_ objectID: AudioObjectID) throws -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, $0)
        }
        guard status == noErr else {
            throw XVFAECReferenceError.cannotReadTapUID(status)
        }
        return value as String
    }
}
