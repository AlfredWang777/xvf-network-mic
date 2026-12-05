import AudioToolbox
import CoreAudio
import CXVFAudioRing
import Foundation
import XVFNetworkBridgeCore

enum XVFLoopbackMonitorError: Error, LocalizedError {
    case meterAllocationFailed

    var errorDescription: String? {
        switch self {
        case .meterAllocationFailed:
            "无法分配虚拟麦克风实时电平计"
        }
    }
}

enum XVFAudioQueueInputError: Error, LocalizedError {
    case failed(OSStatus)

    var errorDescription: String? {
        switch self {
        case let .failed(status):
            "无法启动指定的 Core Audio 输入，OSStatus=\(status)"
        }
    }
}

final class XVFAudioQueueInput: @unchecked Sendable {
    typealias Handler = @Sendable (UnsafePointer<Float>, Int) -> Void

    private static let inputCallback: AudioQueueInputCallback = {
        userData, queue, buffer, _, _, _ in
        guard let userData else { return }
        Unmanaged<XVFAudioQueueInput>.fromOpaque(userData)
            .takeUnretainedValue()
            .consumeAndEnqueue(buffer, on: queue)
    }

    let deviceUID: String
    private let handler: Handler
    private let onQueueError: (@Sendable (OSStatus) -> Void)?
    private var queue: AudioQueueRef!
    private var buffers: [AudioQueueBufferRef] = []
    private let byteCapacity: UInt32
    private(set) var started = false

    init(
        deviceUID: String,
        sampleRate: Double,
        channels: UInt32 = 2,
        framesPerBuffer: UInt32 = 480,
        onQueueError: (@Sendable (OSStatus) -> Void)? = nil,
        handler: @escaping Handler
    ) throws {
        self.deviceUID = deviceUID
        self.handler = handler
        self.onQueueError = onQueueError
        var format = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: channels * UInt32(MemoryLayout<Float>.size),
            mFramesPerPacket: 1,
            mBytesPerFrame: channels * UInt32(MemoryLayout<Float>.size),
            mChannelsPerFrame: channels,
            mBitsPerChannel: 8 * UInt32(MemoryLayout<Float>.size),
            mReserved: 0
        )
        byteCapacity = framesPerBuffer * format.mBytesPerFrame
        var replacement: AudioQueueRef?
        let createStatus = AudioQueueNewInput(
            &format,
            Self.inputCallback,
            Unmanaged.passUnretained(self).toOpaque(),
            nil,
            nil,
            0,
            &replacement
        )
        guard createStatus == noErr, let replacement else {
            throw XVFAudioQueueInputError.failed(createStatus)
        }
        queue = replacement
        var completed = false
        defer {
            if !completed { AudioQueueDispose(replacement, true) }
        }
        var uid = deviceUID as CFString
        let selectStatus = withUnsafePointer(to: &uid) {
            AudioQueueSetProperty(
                replacement,
                kAudioQueueProperty_CurrentDevice,
                $0,
                UInt32(MemoryLayout<CFString>.size)
            )
        }
        guard selectStatus == noErr, isBoundToExpectedDevice else {
            throw XVFAudioQueueInputError.failed(selectStatus)
        }
        for _ in 0..<3 {
            var buffer: AudioQueueBufferRef?
            let status = AudioQueueAllocateBuffer(
                replacement,
                byteCapacity,
                &buffer
            )
            guard status == noErr, let buffer else {
                throw XVFAudioQueueInputError.failed(status)
            }
            buffers.append(buffer)
        }
        completed = true
    }

    deinit {
        stop()
        AudioQueueDispose(queue, true)
    }

    func start() throws {
        guard !started else { return }
        for buffer in buffers {
            buffer.pointee.mAudioDataByteSize = byteCapacity
            let status = AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
            guard status == noErr else {
                throw XVFAudioQueueInputError.failed(status)
            }
        }
        let status = AudioQueueStart(queue, nil)
        guard status == noErr else {
            AudioQueueStop(queue, true)
            throw XVFAudioQueueInputError.failed(status)
        }
        started = true
    }

    func stop() {
        guard started else { return }
        started = false
        AudioQueueStop(queue, true)
    }

    var isRunning: Bool {
        guard started else { return false }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioQueueGetProperty(
            queue,
            kAudioQueueProperty_IsRunning,
            &value,
            &size
        ) == noErr && value != 0
    }

    var isBoundToExpectedDevice: Bool {
        var value: CFString?
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioQueueGetProperty(
                queue,
                kAudioQueueProperty_CurrentDevice,
                $0,
                &size
            )
        }
        return status == noErr && value as String? == deviceUID
    }

    private func consumeAndEnqueue(
        _ buffer: AudioQueueBufferRef,
        on queue: AudioQueueRef
    ) {
        let count = Int(buffer.pointee.mAudioDataByteSize)
            / MemoryLayout<Float>.size
        if count > 0 {
            handler(
                UnsafePointer(
                    buffer.pointee.mAudioData
                        .assumingMemoryBound(to: Float.self)
                ),
                count
            )
        }
        buffer.pointee.mAudioDataByteSize = byteCapacity
        let status = AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
        if status != noErr {
            onQueueError?(status)
        }
    }
}

final class XVFRTSignalMeter: @unchecked Sendable {
    private let pointer: OpaquePointer

    init(activeRMSThreshold: Double) throws {
        guard let pointer = xvf_rt_signal_meter_create(activeRMSThreshold) else {
            throw XVFLoopbackMonitorError.meterAllocationFailed
        }
        self.pointer = pointer
    }

    deinit {
        xvf_rt_signal_meter_destroy(pointer)
    }

    func process(_ samples: UnsafePointer<Float>, count: Int) {
        xvf_rt_signal_meter_process_f32(pointer, samples, count)
    }

    func recordQueueError(_ status: OSStatus) {
        xvf_rt_signal_meter_record_queue_error(pointer, status)
    }

    var queueErrorStatus: OSStatus {
        xvf_rt_signal_meter_get_stats(pointer).queue_error_status
    }

    func snapshot() -> XVFSignalLevel {
        let value = xvf_rt_signal_meter_get_stats(pointer)
        return XVFSignalLevel(
            rms: value.rms,
            peak: value.peak,
            zeroFraction: value.zero_fraction,
            lastCallbackUptime: value.last_callback_host_time == 0
                ? nil
                : xvf_host_time_to_seconds(value.last_callback_host_time),
            lastActiveUptime: value.last_active_host_time == 0
                ? nil
                : xvf_host_time_to_seconds(value.last_active_host_time)
        )
    }

    func reset() {
        xvf_rt_signal_meter_reset(pointer)
    }
}

final class XVFVirtualMicrophoneMonitor: @unchecked Sendable {
    private let deviceUID: String
    private let meter: XVFRTSignalMeter
    private var input: XVFAudioQueueInput?
    private var currentDeviceID: AudioDeviceID?

    init(
        deviceUID: String,
        activeRMSThreshold: Double = 0.000_5
    ) throws {
        self.deviceUID = deviceUID
        meter = try XVFRTSignalMeter(activeRMSThreshold: activeRMSThreshold)
    }

    func start() throws {
        guard input == nil else { return }
        let deviceID = try XVFAudioDevices.resolveInputID(uid: deviceUID)
        let replacement = try XVFAudioQueueInput(
            deviceUID: deviceUID,
            sampleRate: 48_000,
            channels: 2,
            onQueueError: { [meter] status in
                meter.recordQueueError(status)
            }
        ) { [meter] samples, count in
            meter.process(samples, count: count)
        }
        meter.reset()
        try replacement.start()
        currentDeviceID = deviceID
        input = replacement
    }

    func restart() throws {
        stop()
        try start()
    }

    func stop() {
        input?.stop()
        input = nil
        currentDeviceID = nil
        meter.reset()
    }

    var isBoundToExpectedDevice: Bool {
        input?.isBoundToExpectedDevice == true
    }

    func snapshot() -> XVFLoopbackHealth {
        let available = (try? XVFAudioDevices.resolveInputID(uid: deviceUID))
        let bound = isBoundToExpectedDevice
        return XVFLoopbackHealth(
            deviceAvailable: available != nil,
            deviceUID: deviceUID,
            deviceID: currentDeviceID,
            probeRunning: input?.isRunning == true
                && bound
                && meter.queueErrorStatus == noErr,
            signal: meter.snapshot()
        )
    }
}
