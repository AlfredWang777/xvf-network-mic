import Foundation

public enum XVFHardwareTelemetryV1 {
    public static let magic = Data([0x58, 0x56, 0x4D, 0x31])
    public static let version: UInt8 = 1
    public static let headerBytes: UInt8 = 48
    public static let recordBytes = 128
    public static let sampleRate = 16_000
    public static let samplesPerAudioPacket = 320
    public static let defaultPeriodSamples = 1_600
    public static let defaultPort: UInt16 = 12_346
}

public struct XVFHardwareTelemetryFlags:
    OptionSet,
    Sendable,
    Codable,
    Equatable
{
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let streamStart = Self(rawValue: 1 << 0)
    public static let discontinuity = Self(rawValue: 1 << 1)
    public static let i2cPartial = Self(rawValue: 1 << 2)
    public static let metadataQueueDrop = Self(rawValue: 1 << 3)
    public static let hardwareMuted = Self(rawValue: 1 << 4)
    public static let capabilitiesChanged = Self(rawValue: 1 << 5)
    public static let aecReferenceFresh = Self(rawValue: 1 << 6)
    public static let known: Self = [
        .streamStart,
        .discontinuity,
        .i2cPartial,
        .metadataQueueDrop,
        .hardwareMuted,
        .capabilitiesChanged,
        .aecReferenceFresh,
    ]
}

public struct XVFTelemetryCapabilities:
    OptionSet,
    Sendable,
    Codable,
    Equatable
{
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let firmwareVersion = Self(rawValue: 1 << 0)
    public static let fourBeamDoA = Self(rawValue: 1 << 1)
    public static let fourBeamSpeechEnergy = Self(rawValue: 1 << 2)
    public static let dedicatedVADBoolean = Self(rawValue: 1 << 3)
    public static let energyDerivedVAD = Self(rawValue: 1 << 4)
    public static let muteReadback = Self(rawValue: 1 << 5)
    public static let configuredFeatureReadback = Self(rawValue: 1 << 6)
    public static let i2cDiagnostics = Self(rawValue: 1 << 7)
    public static let processedDoAPresence = Self(rawValue: 1 << 8)
    public static let aecReferenceInput = Self(rawValue: 1 << 9)
}

public struct XVFHardwareTelemetryValidity:
    OptionSet,
    Sendable,
    Codable,
    Equatable
{
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let firmwareVersion = Self(rawValue: 1 << 0)
    public static let fourBeamDoA = Self(rawValue: 1 << 1)
    public static let fourBeamSpeechEnergy = Self(rawValue: 1 << 2)
    public static let speechState = Self(rawValue: 1 << 3)
    public static let vadCounts = Self(rawValue: 1 << 4)
    public static let vadThresholds = Self(rawValue: 1 << 5)
    public static let muteState = Self(rawValue: 1 << 6)
    public static let configuredFeatures = Self(rawValue: 1 << 7)
    public static let xmosStatus = Self(rawValue: 1 << 8)
    public static let i2cCounters = Self(rawValue: 1 << 9)
    public static let aecReferenceState = Self(rawValue: 1 << 10)
    public static let wifiLink = Self(rawValue: 1 << 11)
    public static let known: Self = [
        .firmwareVersion,
        .fourBeamDoA,
        .fourBeamSpeechEnergy,
        .speechState,
        .vadCounts,
        .vadThresholds,
        .muteState,
        .configuredFeatures,
        .xmosStatus,
        .i2cCounters,
        .aecReferenceState,
        .wifiLink,
    ]
}

public struct XVFProductFeatures:
    OptionSet,
    Sendable,
    Codable,
    Equatable
{
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let aec = Self(rawValue: 1 << 0)
    public static let agc = Self(rawValue: 1 << 1)
    public static let doa = Self(rawValue: 1 << 2)
    public static let beamforming = Self(rawValue: 1 << 3)
    public static let vad = Self(rawValue: 1 << 4)
    public static let noiseSuppression = Self(rawValue: 1 << 5)
    public static let dereverberation = Self(rawValue: 1 << 6)
    public static let capture360Degrees = Self(rawValue: 1 << 7)
    public static let dualFirmwareModes = Self(rawValue: 1 << 8)
    public static let fourMicrophoneArray = Self(rawValue: 1 << 9)

    public static let advertisedXVF3800: Self = [
        .aec,
        .agc,
        .doa,
        .beamforming,
        .vad,
        .noiseSuppression,
        .dereverberation,
        .capture360Degrees,
        .dualFirmwareModes,
        .fourMicrophoneArray,
    ]
}

public enum XVFHardwareSpeechState: UInt8, Sendable, Codable, Equatable {
    case unknown = 0
    case inactive = 1
    case active = 2
}

public enum XVFHardwareSpeechMethod: UInt8, Sendable, Codable, Equatable {
    case none = 0
    case dedicatedXVFVAD = 1
    case autoBeamSpeechEnergyHysteresis = 2
    case processedDoAPresence = 3
}

public enum XVFBeam: UInt8, Sendable, Codable, Equatable {
    case focusedOne = 0
    case focusedTwo = 1
    case freeRunning = 2
    case autoSelected = 3
    case unknown = 255
}

public struct XVFHardwareTelemetryPacket: Sendable, Codable, Equatable {
    public var flags: XVFHardwareTelemetryFlags
    public var metadataSequence: UInt32
    public var deviceID: UInt64
    public var bootID: UInt32
    public var producerUptimeMilliseconds: UInt32
    public var firstSampleIndexStart: UInt64
    public var firstSampleIndexEndExclusive: UInt64
    public var nominalPeriodSamples: UInt16
    public var capabilities: XVFTelemetryCapabilities
    public var validity: XVFHardwareTelemetryValidity
    public var advertisedFeatures: XVFProductFeatures
    public var speechState: XVFHardwareSpeechState
    public var speechMethod: XVFHardwareSpeechMethod
    public var selectedBeam: XVFBeam
    public var vadActiveRatioQ15: UInt16
    public var vadPollCount: UInt16
    public var vadActivePollCount: UInt16
    public var vadEnterThreshold: UInt32
    public var vadExitThreshold: UInt32
    public var beamDoACentidegrees: [UInt16]
    public var beamSpeechEnergy: [UInt32]
    public var firmwareVersion: [UInt8]
    public var lastXMOSStatus: UInt8
    public var i2cTransactions: UInt32
    public var i2cFailures: UInt32
    public var configuredFeatures: XVFProductFeatures
    /// Wi-Fi link telemetry, only meaningful when `validity` contains
    /// `.wifiLink`. RSSI/channel use `nil` for the wire value "unknown".
    public var wifiRssiDbm: Int8?
    public var wifiChannel: UInt8?
    public var wifiSendFailureDelta: UInt8

    public init(
        flags: XVFHardwareTelemetryFlags = [],
        metadataSequence: UInt32,
        deviceID: UInt64,
        bootID: UInt32,
        producerUptimeMilliseconds: UInt32,
        firstSampleIndexStart: UInt64,
        firstSampleIndexEndExclusive: UInt64,
        nominalPeriodSamples: UInt16 = UInt16(
            XVFHardwareTelemetryV1.defaultPeriodSamples
        ),
        capabilities: XVFTelemetryCapabilities = [],
        validity: XVFHardwareTelemetryValidity = [],
        advertisedFeatures: XVFProductFeatures = .advertisedXVF3800,
        speechState: XVFHardwareSpeechState = .unknown,
        speechMethod: XVFHardwareSpeechMethod = .none,
        selectedBeam: XVFBeam = .unknown,
        vadActiveRatioQ15: UInt16 = 0,
        vadPollCount: UInt16 = 0,
        vadActivePollCount: UInt16 = 0,
        vadEnterThreshold: UInt32 = 0,
        vadExitThreshold: UInt32 = 0,
        beamDoACentidegrees: [UInt16] = [0, 0, 0, 0],
        beamSpeechEnergy: [UInt32] = [0, 0, 0, 0],
        firmwareVersion: [UInt8] = [0, 0, 0],
        lastXMOSStatus: UInt8 = 0,
        i2cTransactions: UInt32 = 0,
        i2cFailures: UInt32 = 0,
        configuredFeatures: XVFProductFeatures = [],
        wifiRssiDbm: Int8? = nil,
        wifiChannel: UInt8? = nil,
        wifiSendFailureDelta: UInt8 = 0
    ) {
        self.flags = flags
        self.metadataSequence = metadataSequence
        self.deviceID = deviceID
        self.bootID = bootID
        self.producerUptimeMilliseconds = producerUptimeMilliseconds
        self.firstSampleIndexStart = firstSampleIndexStart
        self.firstSampleIndexEndExclusive = firstSampleIndexEndExclusive
        self.nominalPeriodSamples = nominalPeriodSamples
        self.capabilities = capabilities
        self.validity = validity
        self.advertisedFeatures = advertisedFeatures
        self.speechState = speechState
        self.speechMethod = speechMethod
        self.selectedBeam = selectedBeam
        self.vadActiveRatioQ15 = vadActiveRatioQ15
        self.vadPollCount = vadPollCount
        self.vadActivePollCount = vadActivePollCount
        self.vadEnterThreshold = vadEnterThreshold
        self.vadExitThreshold = vadExitThreshold
        self.beamDoACentidegrees = beamDoACentidegrees
        self.beamSpeechEnergy = beamSpeechEnergy
        self.firmwareVersion = firmwareVersion
        self.lastXMOSStatus = lastXMOSStatus
        self.i2cTransactions = i2cTransactions
        self.i2cFailures = i2cFailures
        self.configuredFeatures = configuredFeatures
        self.wifiRssiDbm = wifiRssiDbm
        self.wifiChannel = wifiChannel
        self.wifiSendFailureDelta = wifiSendFailureDelta
    }

    public var deviceIDHex: String {
        String(format: "%012llx", deviceID)
    }

    public var bootIDHex: String {
        String(format: "%08x", bootID)
    }

    public var firmwareVersionText: String? {
        guard validity.contains(.firmwareVersion),
              firmwareVersion.count == 3 else { return nil }
        return firmwareVersion.map(String.init).joined(separator: ".")
    }

    public var autoSelectedDoADegrees: Double? {
        guard validity.contains(.fourBeamDoA),
              beamDoACentidegrees.count == 4 else { return nil }
        return Double(beamDoACentidegrees[3]) / 100
    }

    public var autoSelectedSpeechEnergy: UInt32? {
        guard validity.contains(.fourBeamSpeechEnergy),
              beamSpeechEnergy.count == 4 else { return nil }
        return beamSpeechEnergy[3]
    }
}

public enum XVFHardwareTelemetryProtocolError:
    Error,
    Sendable,
    Equatable,
    LocalizedError
{
    case wrongRecordLength(Int)
    case badMagic
    case unsupportedVersion(UInt8)
    case unsupportedHeaderLength(UInt8)
    case unsupportedRecordLength(UInt16)
    case unknownFlags(UInt32)
    case unknownValidity(UInt32)
    case reservedFieldNonzero(Int)
    case badCRC(expected: UInt32, actual: UInt32)
    case unexpectedSampleRate(UInt16)
    case invalidPeriod(UInt16)
    case invalidSampleRange(UInt64, UInt64)
    case invalidSpeechState(UInt8)
    case invalidSpeechMethod(UInt8)
    case invalidBeam(UInt8)
    case invalidVADRatio(UInt16)
    case invalidVADCounts(UInt16, UInt16)
    case invalidVADThresholds(UInt32, UInt32)
    case invalidDoA(UInt16)
    case invalidFieldCount
    case invalidAbsentField(String)
    case wifiTelemetryOutOfRange(rssi: Int8, channel: UInt8)

    public var errorDescription: String? {
        switch self {
        case let .wrongRecordLength(length):
            "XVM1 长度 \(length)，预期 \(XVFHardwareTelemetryV1.recordBytes)"
        case .badMagic:
            "硬件遥测 magic 不是 XVM1"
        case let .unsupportedVersion(version):
            "不支持硬件遥测版本 \(version)"
        case let .unsupportedHeaderLength(length):
            "不支持硬件遥测 header 长度 \(length)"
        case let .unsupportedRecordLength(length):
            "不支持硬件遥测 record 长度 \(length)"
        case let .unknownFlags(flags):
            "硬件遥测包含未知 flags 0x\(String(flags, radix: 16))"
        case let .unknownValidity(validity):
            "硬件遥测包含未知 validity 0x\(String(validity, radix: 16))"
        case let .reservedFieldNonzero(offset):
            "硬件遥测保留字段 \(offset) 非零"
        case let .wifiTelemetryOutOfRange(rssi, channel):
            "硬件遥测 Wi-Fi 数值越界：RSSI \(rssi) dBm / 信道 \(channel)"
        case let .badCRC(expected, actual):
            "硬件遥测 CRC 错误，预期 \(expected)，实际 \(actual)"
        case let .unexpectedSampleRate(rate):
            "硬件遥测采样率 \(rate) 不符合当前音频协议"
        case let .invalidPeriod(period):
            "硬件遥测周期 \(period) 未与 20 ms 音频帧对齐"
        case let .invalidSampleRange(start, end):
            "硬件遥测采样区间无效：\(start)..<\(end)"
        case let .invalidSpeechState(value):
            "硬件语音状态 \(value) 无效"
        case let .invalidSpeechMethod(value):
            "硬件语音检测方法 \(value) 无效"
        case let .invalidBeam(value):
            "波束编号 \(value) 无效"
        case let .invalidVADRatio(value):
            "VAD Q15 比例 \(value) 超出范围"
        case let .invalidVADCounts(total, active):
            "VAD 轮询计数无效：\(active)/\(total)"
        case let .invalidVADThresholds(enter, exit):
            "VAD 迟滞阈值无效：enter=\(enter) exit=\(exit)"
        case let .invalidDoA(value):
            "DoA \(value) 百分之一度超出 0…35999"
        case .invalidFieldCount:
            "硬件遥测数组字段数量错误"
        case let .invalidAbsentField(field):
            "字段 \(field) 未声明有效却携带了非空值"
        }
    }
}

public enum XVFHardwareTelemetryFreshness:
    String,
    Sendable,
    Codable,
    Equatable
{
    case awaiting
    case fresh
    case stale
    case interrupted
    case receiverUnavailable
}

public struct XVFHardwareTelemetrySnapshot: Sendable, Codable, Equatable {
    public let schema: String
    public let version: Int
    public var packet: XVFHardwareTelemetryPacket?
    public var senderAddress: String?
    public var receivedUptime: TimeInterval?
    public var invalidDatagrams: Int
    public var unexpectedSenders: Int
    public var identityMismatches: Int
    public var duplicateDatagrams: Int
    public var reorderedDatagrams: Int
    public var sequenceGaps: Int
    public var receiverError: String?

    public init(
        packet: XVFHardwareTelemetryPacket? = nil,
        senderAddress: String? = nil,
        receivedUptime: TimeInterval? = nil,
        invalidDatagrams: Int = 0,
        unexpectedSenders: Int = 0,
        identityMismatches: Int = 0,
        duplicateDatagrams: Int = 0,
        reorderedDatagrams: Int = 0,
        sequenceGaps: Int = 0,
        receiverError: String? = nil
    ) {
        schema = "xvf-hardware-telemetry-snapshot"
        version = 1
        self.packet = packet
        self.senderAddress = senderAddress
        self.receivedUptime = receivedUptime
        self.invalidDatagrams = invalidDatagrams
        self.unexpectedSenders = unexpectedSenders
        self.identityMismatches = identityMismatches
        self.duplicateDatagrams = duplicateDatagrams
        self.reorderedDatagrams = reorderedDatagrams
        self.sequenceGaps = sequenceGaps
        self.receiverError = receiverError
    }

    public func freshness(
        nowUptime: TimeInterval
    ) -> XVFHardwareTelemetryFreshness {
        if receiverError != nil { return .receiverUnavailable }
        guard let receivedUptime else { return .awaiting }
        let age = max(0, nowUptime - receivedUptime)
        if age <= 0.350 { return .fresh }
        if age <= 1.500 { return .stale }
        return .interrupted
    }

    public func ageMilliseconds(nowUptime: TimeInterval) -> Int? {
        guard let receivedUptime else { return nil }
        return max(0, Int((nowUptime - receivedUptime) * 1_000))
    }

    public func currentSpeechState(
        nowUptime: TimeInterval
    ) -> XVFHardwareSpeechState {
        guard freshness(nowUptime: nowUptime) == .fresh,
              let packet,
              packet.validity.contains(.speechState) else {
            return .unknown
        }
        return packet.speechState
    }

    public func currentDoADegrees(nowUptime: TimeInterval) -> Double? {
        guard currentSpeechState(nowUptime: nowUptime) == .active else {
            return nil
        }
        return packet?.autoSelectedDoADegrees
    }
}
