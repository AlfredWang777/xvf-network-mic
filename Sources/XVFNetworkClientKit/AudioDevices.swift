import AudioToolbox
import CoreAudio
import Foundation
import XVFNetworkBridgeCore

public struct XVFOutputDevice: Sendable, Codable, Equatable {
    public let deviceID: AudioDeviceID
    public let uid: String
    public let name: String
    public let sampleRate: Double
    public let channels: UInt32
    public let inputChannels: UInt32
    public let transportType: UInt32
    public let isDefaultOutput: Bool
    public let isDefaultSystemOutput: Bool
}

public struct XVFAudioInputConsumer: Sendable, Codable, Equatable, Identifiable {
    public let pid: pid_t
    public let bundleID: String?
    public let deviceUIDs: [String]

    public var id: pid_t { pid }
}

public enum XVFAudioDeviceError: Error, LocalizedError {
    case cannotEnumerate
    case cannotReadProperty(String)
    case outputNotFound(String)
    case outputNeedsStereo(String)
    case virtualDeviceRequired(String)
    case cannotSelectOutput(OSStatus)
    case invalidOutputFormat(String)
    case outputSampleRateChanged(expected: Double, actual: Double)
    case unsafeOutputRoute(expected: AudioDeviceID, actual: AudioDeviceID)

    public var errorDescription: String? {
        switch self {
        case .cannotEnumerate:
            "无法枚举 Core Audio 设备"
        case let .cannotReadProperty(property):
            "无法读取 Core Audio 属性：\(property)"
        case let .outputNotFound(query):
            "找不到输出设备：\(query)"
        case let .outputNeedsStereo(name):
            "输出设备 \(name) 少于 2 个声道"
        case let .virtualDeviceRequired(name):
            "拒绝写入非虚拟双工设备 \(name)"
        case let .cannotSelectOutput(status):
            "无法显式选择输出设备，OSStatus=\(status)"
        case let .invalidOutputFormat(name):
            "设备 \(name) 的输出格式无效"
        case let .outputSampleRateChanged(expected, actual):
            "虚拟麦克风采样率已从 \(Int(expected)) Hz 变为 \(Int(actual)) Hz，需要完整重建音频服务"
        case let .unsafeOutputRoute(expected, actual):
            "安全停止音频：输出设备偏离配置的虚拟麦克风（expected=\(expected), actual=\(actual)）"
        }
    }
}

enum XVFOutputDevicePolicy {
    static func target(for query: String) throws -> String {
        let target = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else {
            throw XVFAudioDeviceError.outputNotFound(query)
        }
        return target
    }

    static func exactMatch(
        for target: String,
        in outputs: [XVFOutputDevice]
    ) throws -> XVFOutputDevice? {
        outputs.first { $0.uid == target }
    }

    static func validate(_ device: XVFOutputDevice) throws {
        guard device.channels >= 2 else {
            throw XVFAudioDeviceError.outputNeedsStereo(device.name)
        }
        guard device.transportType == kAudioDeviceTransportTypeVirtual,
              device.inputChannels > 0 else {
            throw XVFAudioDeviceError.virtualDeviceRequired(device.name)
        }
    }
}

enum XVFOutputRouteSafety {
    static func validate(
        expected: AudioDeviceID,
        actual: AudioDeviceID
    ) throws {
        guard actual == expected else {
            throw XVFAudioDeviceError.unsafeOutputRoute(
                expected: expected,
                actual: actual
            )
        }
    }

    static func validateSampleRate(
        expected: Double,
        actual: Double
    ) throws {
        guard abs(expected - actual) < 1 else {
            throw XVFAudioDeviceError.outputSampleRateChanged(
                expected: expected,
                actual: actual
            )
        }
    }
}

public enum XVFAudioDevices {
    public static let loopbackDeviceUID =
        "com.rogueamoeba.Loopback::8E963B97-8BD5-4948-AE88-2F0B735C9D8B"

    public static func availableOutputs() throws -> [XVFOutputDevice] {
        let ids = try deviceIDs()
        let defaultOutput = try? defaultDevice(
            selector: kAudioHardwarePropertyDefaultOutputDevice
        )
        let defaultSystemOutput = try? defaultDevice(
            selector: kAudioHardwarePropertyDefaultSystemOutputDevice
        )
        let outputs = ids.compactMap { id in
            try? outputDevice(
                id: id,
                defaultOutput: defaultOutput,
                defaultSystemOutput: defaultSystemOutput
            )
        }
        return outputs.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    public static func resolveOutput(query: String) throws -> XVFOutputDevice {
        let target = try XVFOutputDevicePolicy.target(for: query)
        let outputs = try availableOutputs()
        if let device = try XVFOutputDevicePolicy.exactMatch(
            for: target,
            in: outputs
        ) {
            try XVFOutputDevicePolicy.validate(device)
            return device
        }

        // Enumeration intentionally skips transient malformed devices. An
        // exact UID gets one direct attempt so its property error is retained.
        let deviceID = try translateDeviceUID(target)
        guard deviceID != kAudioObjectUnknown,
              let device = try outputDevice(
                  id: deviceID,
                  defaultOutput: try? defaultDevice(
                      selector: kAudioHardwarePropertyDefaultOutputDevice
                  ),
                  defaultSystemOutput: try? defaultDevice(
                      selector: kAudioHardwarePropertyDefaultSystemOutputDevice
                  )
              ),
              device.uid == target else {
            throw XVFAudioDeviceError.outputNotFound(query)
        }
        try XVFOutputDevicePolicy.validate(device)
        return device
    }

    private static func outputDevice(
        id: AudioDeviceID,
        defaultOutput: AudioDeviceID?,
        defaultSystemOutput: AudioDeviceID?
    ) throws -> XVFOutputDevice? {
        let channels = try channelCount(
            deviceID: id,
            scope: kAudioDevicePropertyScopeOutput
        )
        guard channels > 0 else { return nil }
        return XVFOutputDevice(
            deviceID: id,
            uid: try stringProperty(
                deviceID: id,
                selector: kAudioDevicePropertyDeviceUID
            ),
            name: try stringProperty(
                deviceID: id,
                selector: kAudioObjectPropertyName
            ),
            sampleRate: try nominalSampleRate(deviceID: id),
            channels: channels,
            inputChannels: try channelCount(
                deviceID: id,
                scope: kAudioDevicePropertyScopeInput
            ),
            transportType: try uint32Property(
                objectID: id,
                selector: kAudioDevicePropertyTransportType,
                scope: kAudioObjectPropertyScopeGlobal
            ),
            isDefaultOutput: id == defaultOutput,
            isDefaultSystemOutput: id == defaultSystemOutput
        )
    }

    private static func translateDeviceUID(
        _ uid: String
    ) throws -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var qualifier = uid as CFString
        let status = withUnsafePointer(to: &qualifier) {
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<CFString>.size),
                $0,
                &size,
                &value
            )
        }
        guard status == noErr else {
            throw XVFAudioDeviceError.cannotReadProperty(
                "translate device UID \(uid)"
            )
        }
        return value
    }

    public static func defaultOutputUIDs() throws -> (output: String, system: String) {
        let outputID = try defaultDevice(
            selector: kAudioHardwarePropertyDefaultOutputDevice
        )
        let systemID = try defaultDevice(
            selector: kAudioHardwarePropertyDefaultSystemOutputDevice
        )
        return (
            try stringProperty(
                deviceID: outputID,
                selector: kAudioDevicePropertyDeviceUID
            ),
            try stringProperty(
                deviceID: systemID,
                selector: kAudioDevicePropertyDeviceUID
            )
        )
    }

    public static func defaultInputUID() throws -> String {
        let inputID = try defaultDevice(
            selector: kAudioHardwarePropertyDefaultInputDevice
        )
        return try stringProperty(
            deviceID: inputID,
            selector: kAudioDevicePropertyDeviceUID
        )
    }

    public static func setDefaultInput(uid: String) throws {
        var deviceID = try resolveInputID(uid: uid)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &deviceID
        )
        guard status == noErr else {
            throw XVFAudioDeviceError.cannotReadProperty(
                "set default input, OSStatus=\(status)"
            )
        }
    }

    public static func activeInputConsumers(
        deviceUID: String
    ) throws -> [XVFAudioInputConsumer] {
        try processObjectIDs().compactMap { processID in
            guard (try? uint32Property(
                objectID: processID,
                selector: kAudioProcessPropertyIsRunningInput,
                scope: kAudioObjectPropertyScopeGlobal
            )) == 1,
            let pid = try? pidProperty(processID: processID),
            pid > 0 else {
                return nil
            }
            let inputDeviceIDs = (try? audioObjectIDArrayProperty(
                objectID: processID,
                selector: kAudioProcessPropertyDevices,
                scope: kAudioObjectPropertyScopeInput
            )) ?? []
            let inputUIDs = inputDeviceIDs.compactMap {
                try? stringProperty(
                    deviceID: $0,
                    selector: kAudioDevicePropertyDeviceUID
                )
            }
            guard inputUIDs.contains(deviceUID) else { return nil }
            return XVFAudioInputConsumer(
                pid: pid,
                bundleID: try? processBundleID(processID: processID),
                deviceUIDs: inputUIDs
            )
        }
        .sorted {
            ($0.bundleID ?? "").localizedStandardCompare(
                $1.bundleID ?? ""
            ) == .orderedAscending
        }
    }

    static func resolveInputID(uid: String) throws -> AudioDeviceID {
        for id in try deviceIDs() {
            guard try channelCount(
                deviceID: id,
                scope: kAudioDevicePropertyScopeInput
            ) > 0 else {
                continue
            }
            if try stringProperty(
                deviceID: id,
                selector: kAudioDevicePropertyDeviceUID
            ) == uid {
                return id
            }
        }
        throw XVFAudioDeviceError.outputNotFound(uid)
    }

    private static func deviceIDs() throws -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        ) == noErr else {
            throw XVFAudioDeviceError.cannotEnumerate
        }
        var values = [AudioDeviceID](
            repeating: kAudioObjectUnknown,
            count: Int(size) / MemoryLayout<AudioDeviceID>.size
        )
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &values
        ) == noErr else {
            throw XVFAudioDeviceError.cannotEnumerate
        }
        return values
    }

    private static func processObjectIDs() throws -> [AudioObjectID] {
        try audioObjectIDArrayProperty(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyProcessObjectList,
            scope: kAudioObjectPropertyScopeGlobal
        )
    }

    private static func audioObjectIDArrayProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) throws -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            objectID,
            &address,
            0,
            nil,
            &size
        ) == noErr else {
            throw XVFAudioDeviceError.cannotReadProperty(
                "audio object array \(selector)"
            )
        }
        var values = [AudioObjectID](
            repeating: kAudioObjectUnknown,
            count: Int(size) / MemoryLayout<AudioObjectID>.size
        )
        guard AudioObjectGetPropertyData(
            objectID,
            &address,
            0,
            nil,
            &size,
            &values
        ) == noErr else {
            throw XVFAudioDeviceError.cannotReadProperty(
                "audio object array \(selector)"
            )
        }
        return values
    }

    private static func uint32Property(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) throws -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(
            objectID,
            &address,
            0,
            nil,
            &size,
            &value
        ) == noErr else {
            throw XVFAudioDeviceError.cannotReadProperty(
                "uint32 \(selector)"
            )
        }
        return value
    }

    private static func pidProperty(
        processID: AudioObjectID
    ) throws -> pid_t {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = pid_t(0)
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(
            processID,
            &address,
            0,
            nil,
            &size,
            &value
        ) == noErr else {
            throw XVFAudioDeviceError.cannotReadProperty("process pid")
        }
        return value
    }

    private static func processBundleID(
        processID: AudioObjectID
    ) throws -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: CFString?
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(
                processID,
                &address,
                0,
                nil,
                &size,
                $0
            )
        }
        guard status == noErr, let value else {
            throw XVFAudioDeviceError.cannotReadProperty(
                "process bundle id"
            )
        }
        return value as String
    }

    private static func defaultDevice(
        selector: AudioObjectPropertySelector
    ) throws -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &value
        ) == noErr else {
            throw XVFAudioDeviceError.cannotReadProperty("default output")
        }
        return value
    }

    private static func stringProperty(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector
    ) throws -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: CFString?
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(
                deviceID,
                &address,
                0,
                nil,
                &size,
                $0
            )
        }
        guard status == noErr, let value else {
            throw XVFAudioDeviceError.cannotReadProperty(
                selector == kAudioObjectPropertyName ? "name" : "uid"
            )
        }
        return value as String
    }

    private static func nominalSampleRate(
        deviceID: AudioDeviceID
    ) throws -> Double {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = Double(0)
        var size = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            &size,
            &value
        ) == noErr, value > 0 else {
            throw XVFAudioDeviceError.cannotReadProperty("sample rate")
        }
        return value
    }

    private static func channelCount(
        deviceID: AudioDeviceID,
        scope: AudioObjectPropertyScope
    ) throws -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            deviceID,
            &address,
            0,
            nil,
            &size
        ) == noErr else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            &size,
            raw
        ) == noErr else {
            return 0
        }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        return UnsafeMutableAudioBufferListPointer(list).reduce(0) {
            $0 + $1.mNumberChannels
        }
    }
}

final class XVFCoreAudioOutput: @unchecked Sendable {
    private final class Graph {
        private static let framesPerBuffer: UInt32 = 480
        private static let outputCallback: AudioQueueOutputCallback = {
            userData, queue, buffer in
            guard let userData else { return }
            Unmanaged<Graph>.fromOpaque(userData)
                .takeUnretainedValue()
                .fillAndEnqueue(buffer, on: queue)
        }

        let device: XVFOutputDevice
        private var queue: AudioQueueRef!
        private let ring: XVFAdaptiveAudioRing
        private let leftScratch: UnsafeMutablePointer<Float>
        private let rightScratch: UnsafeMutablePointer<Float>
        private var buffers: [AudioQueueBufferRef] = []
        var started = false

        init(device: XVFOutputDevice, ring: XVFAdaptiveAudioRing) throws {
            self.device = device
            self.ring = ring
            let left = UnsafeMutablePointer<Float>.allocate(
                capacity: Int(Self.framesPerBuffer)
            )
            let right = UnsafeMutablePointer<Float>.allocate(
                capacity: Int(Self.framesPerBuffer)
            )
            leftScratch = left
            rightScratch = right
            var completed = false
            var replacement: AudioQueueRef?
            defer {
                if !completed {
                    if let replacement {
                        AudioQueueDispose(replacement, true)
                    }
                    left.deallocate()
                    right.deallocate()
                }
            }
            var format = AudioStreamBasicDescription(
                mSampleRate: device.sampleRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat
                    | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 2 * UInt32(MemoryLayout<Float>.size),
                mFramesPerPacket: 1,
                mBytesPerFrame: 2 * UInt32(MemoryLayout<Float>.size),
                mChannelsPerFrame: 2,
                mBitsPerChannel: 8 * UInt32(MemoryLayout<Float>.size),
                mReserved: 0
            )
            let createStatus = AudioQueueNewOutput(
                &format,
                Self.outputCallback,
                Unmanaged.passUnretained(self).toOpaque(),
                nil,
                nil,
                0,
                &replacement
            )
            guard createStatus == noErr, let replacement else {
                throw XVFAudioDeviceError.cannotSelectOutput(createStatus)
            }
            queue = replacement
            var uid = device.uid as CFString
            let status = withUnsafePointer(to: &uid) {
                AudioQueueSetProperty(
                    replacement,
                    kAudioQueueProperty_CurrentDevice,
                    $0,
                    UInt32(MemoryLayout<CFString>.size)
                )
            }
            guard status == noErr else {
                throw XVFAudioDeviceError.cannotSelectOutput(status)
            }
            try verifySelectedDevice()
            let byteCapacity = Self.framesPerBuffer
                * format.mBytesPerFrame
            for _ in 0..<3 {
                var buffer: AudioQueueBufferRef?
                let allocationStatus = AudioQueueAllocateBuffer(
                    replacement,
                    byteCapacity,
                    &buffer
                )
                guard allocationStatus == noErr, let buffer else {
                    throw XVFAudioDeviceError.cannotSelectOutput(
                        allocationStatus
                    )
                }
                buffers.append(buffer)
            }
            completed = true
        }

        deinit {
            stop()
            AudioQueueDispose(queue, true)
            leftScratch.deallocate()
            rightScratch.deallocate()
        }

        func start() throws {
            guard !started else { return }
            try verifySelectedDevice()
            for buffer in buffers {
                fillAndEnqueue(buffer, on: queue)
            }
            let status = AudioQueueStart(queue, nil)
            guard status == noErr else {
                AudioQueueStop(queue, true)
                throw XVFAudioDeviceError.cannotSelectOutput(status)
            }
            started = true
            try verifySelectedDevice()
        }

        func stop() {
            guard started else { return }
            started = false
            AudioQueueStop(queue, true)
        }

        var isBoundToExpectedDevice: Bool {
            (try? selectedDeviceUID()) == device.uid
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

        private func selectedDeviceUID() throws -> String {
            var actual: CFString?
            var size = UInt32(MemoryLayout<CFString?>.size)
            let status = withUnsafeMutablePointer(to: &actual) {
                AudioQueueGetProperty(
                    queue,
                    kAudioQueueProperty_CurrentDevice,
                    $0,
                    &size
                )
            }
            guard status == noErr, let actual else {
                throw XVFAudioDeviceError.cannotSelectOutput(status)
            }
            return actual as String
        }

        private func verifySelectedDevice() throws {
            guard try selectedDeviceUID() == device.uid else {
                throw XVFAudioDeviceError.cannotSelectOutput(-1)
            }
        }

        private func fillAndEnqueue(
            _ buffer: AudioQueueBufferRef,
            on queue: AudioQueueRef
        ) {
            let frames = Self.framesPerBuffer
            _ = ring.renderStereo(
                left: leftScratch,
                right: rightScratch,
                frames: frames
            )
            let output = buffer.pointee.mAudioData
                .assumingMemoryBound(to: Float.self)
            for frame in 0..<Int(frames) {
                output[frame * 2] = leftScratch[frame]
                output[frame * 2 + 1] = rightScratch[frame]
            }
            buffer.pointee.mAudioDataByteSize = frames * 2
                * UInt32(MemoryLayout<Float>.size)
            AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
        }
    }

    private let ring: XVFAdaptiveAudioRing
    private let outputUID: String
    private let outputSampleRate: Double
    private var graph: Graph?

    init(device: XVFOutputDevice, ring: XVFAdaptiveAudioRing) throws {
        self.ring = ring
        outputUID = device.uid
        outputSampleRate = device.sampleRate
        graph = try makeGraph()
    }

    func start() throws {
        if graph == nil {
            graph = try makeGraph()
        }
        try graph?.start()
    }

    var isRunning: Bool {
        graph?.started == true
            && graph?.isRunning == true
            && graph?.isBoundToExpectedDevice == true
    }

    var isBoundToExpectedDevice: Bool {
        graph?.isBoundToExpectedDevice == true
    }

    var device: XVFOutputDevice? {
        graph?.device
    }

    func rebuild() throws {
        graph?.stop()
        graph = nil
        let replacement = try makeGraph()
        try replacement.start()
        graph = replacement
    }

    func stop() {
        graph?.stop()
    }

    private func makeGraph() throws -> Graph {
        let resolved = try resolveDevice()
        try XVFOutputRouteSafety.validateSampleRate(
            expected: outputSampleRate,
            actual: resolved.sampleRate
        )
        return try Graph(device: resolved, ring: ring)
    }

    private func resolveDevice() throws -> XVFOutputDevice {
        try XVFAudioDevices.resolveOutput(query: outputUID)
    }
}
