@preconcurrency import AVFoundation
import AppKit
import Darwin
import Foundation
import ServiceManagement
import SwiftUI
import UserNotifications
import XVFCanonicalProtocol
import XVFNetworkBridgeCore
import XVFNetworkClientKit

enum XVFNetworkMicConfigurationError: Error, LocalizedError, Equatable {
    case invalidValue(key: String, value: String, requirement: String)

    var errorDescription: String? {
        switch self {
        case let .invalidValue(key, value, requirement):
            "配置 \(key) 无效（\(value)）；\(requirement)。请修正该 defaults 键后重试。"
        }
    }
}

struct XVFNetworkMicConfigurationResolution: Equatable {
    let configuration: XVFNetworkMicPersistedConfiguration
    let shouldPersistOutputUID: Bool
}

struct XVFNetworkMicPersistedConfiguration: Equatable {
    static let bindAddressKey = "xvf.bindAddress"
    static let portKey = "xvf.port"
    static let senderAddressKey = "xvf.senderAddress"
    static let deviceIDKey = "xvf.deviceID"
    static let outputDeviceUIDKey = "xvf.outputDeviceUID"

    // Documentation examples (RFC 5737 TEST-NET-1 and IANA documentation MAC). Replace for a real deployment.
    static let defaultBindAddress = "192.0.2.10"
    static let defaultPort: UInt16 = 12_345
    static let defaultSenderAddress = "192.0.2.40"
    static let defaultDeviceIDText = "00005e005301"
    static let defaultOutputUID = XVFAudioDevices.loopbackDeviceUID

    let bindAddress: String
    let port: UInt16
    let senderAddress: String
    let deviceID: UInt64
    let outputDeviceUID: String

    static func load(
        from defaults: UserDefaults
    ) throws -> XVFNetworkMicPersistedConfiguration {
        var values: [String: Any] = [:]
        for key in persistedKeys {
            if let value = defaults.object(forKey: key) {
                values[key] = value
            }
        }
        let resolution = try resolve(values)
        if resolution.shouldPersistOutputUID {
            defaults.set(defaultOutputUID, forKey: outputDeviceUIDKey)
        }
        return resolution.configuration
    }

    static func resolve(
        _ values: [String: Any]
    ) throws -> XVFNetworkMicConfigurationResolution {
        let bindAddress = try parseIPv4Address(
            values[bindAddressKey],
            key: bindAddressKey,
            defaultValue: defaultBindAddress
        )
        let senderAddress = try parseIPv4Address(
            values[senderAddressKey],
            key: senderAddressKey,
            defaultValue: defaultSenderAddress
        )
        let deviceID = try parseDeviceID(values[deviceIDKey])
        let output = try parseOutputUID(values[outputDeviceUIDKey])
        return XVFNetworkMicConfigurationResolution(
            configuration: XVFNetworkMicPersistedConfiguration(
                bindAddress: bindAddress,
                port: try parsePort(values[portKey]),
                senderAddress: senderAddress,
                deviceID: deviceID,
                outputDeviceUID: output.uid
            ),
            shouldPersistOutputUID: output.shouldPersist
        )
    }

    private static let persistedKeys = [
        bindAddressKey,
        portKey,
        senderAddressKey,
        deviceIDKey,
        outputDeviceUIDKey,
    ]

    private static func parsePort(_ rawValue: Any?) throws -> UInt16 {
        guard let rawValue else { return defaultPort }
        let parsed: Int?
        if rawValue is Bool {
            parsed = nil
        } else if let integer = rawValue as? Int {
            parsed = integer
        } else if let number = rawValue as? NSNumber {
            let value = number.doubleValue
            parsed = value.isFinite
                && value.rounded(.towardZero) == value
                && value >= 1
                && value <= 65_535
                ? Int(value)
                : nil
        } else if let string = rawValue as? String {
            let value = string.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            parsed = !value.isEmpty
                && value.utf8.allSatisfy { (48...57).contains($0) }
                ? Int(value)
                : nil
        } else {
            parsed = nil
        }
        guard let parsed, (1...65_535).contains(parsed) else {
            throw invalid(
                key: portKey,
                rawValue: rawValue,
                requirement: "必须是 1...65535 的整数"
            )
        }
        return UInt16(parsed)
    }

    private static func parseIPv4Address(
        _ rawValue: Any?,
        key: String,
        defaultValue: String
    ) throws -> String {
        let value = try parseString(
            rawValue,
            key: key,
            defaultValue: defaultValue,
            requirement: "必须是完整的 IPv4 点分十进制地址"
        )
        let parts = value.split(
            separator: ".",
            omittingEmptySubsequences: false
        )
        guard parts.count == 4 else {
            throw invalid(
                key: key,
                rawValue: rawValue ?? value,
                requirement: "必须是完整的 IPv4 点分十进制地址"
            )
        }
        var canonicalParts: [String] = []
        canonicalParts.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty,
                  part.count == 1 || part.first != "0",
                  part.utf8.allSatisfy({ (48...57).contains($0) }),
                  let octet = Int(part),
                  (0...255).contains(octet) else {
                throw invalid(
                    key: key,
                    rawValue: rawValue ?? value,
                    requirement: "必须是完整的 IPv4 点分十进制地址"
                )
            }
            canonicalParts.append(String(octet))
        }
        return canonicalParts.joined(separator: ".")
    }

    private static func parseDeviceID(_ rawValue: Any?) throws -> UInt64 {
        let value = try parseString(
            rawValue,
            key: deviceIDKey,
            defaultValue: defaultDeviceIDText,
            requirement: "必须是 12 位十六进制设备 ID，不能为空"
        ).lowercased()
        let validHex = value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
        guard value.utf8.count == 12,
              validHex,
              let deviceID = UInt64(value, radix: 16) else {
            throw invalid(
                key: deviceIDKey,
                rawValue: rawValue ?? value,
                requirement: "必须是 12 位十六进制设备 ID，不能为空"
            )
        }
        return deviceID
    }

    private static func parseOutputUID(
        _ rawValue: Any?
    ) throws -> (uid: String, shouldPersist: Bool) {
        let value = try parseString(
            rawValue,
            key: outputDeviceUIDKey,
            defaultValue: defaultOutputUID,
            requirement: "必须是非空的精确 Core Audio 设备 UID"
        )
        return (value, false)
    }

    private static func parseString(
        _ rawValue: Any?,
        key: String,
        defaultValue: String,
        requirement: String
    ) throws -> String {
        guard let rawValue else { return defaultValue }
        guard let string = rawValue as? String else {
            throw invalid(
                key: key,
                rawValue: rawValue,
                requirement: requirement
            )
        }
        let value = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            throw invalid(
                key: key,
                rawValue: rawValue,
                requirement: requirement
            )
        }
        return value
    }

    private static func invalid(
        key: String,
        rawValue: Any,
        requirement: String
    ) -> XVFNetworkMicConfigurationError {
        let value: String
        if let string = rawValue as? String {
            value = string.isEmpty ? "<empty>" : string
        } else {
            value = String(describing: rawValue)
        }
        return .invalidValue(
            key: key,
            value: value,
            requirement: requirement
        )
    }
}

struct XVFConsumerPresentation: Identifiable {
    let pid: pid_t
    let name: String
    let bundleID: String?
    let icon: NSImage

    var id: pid_t { pid }
}

private struct XVFCodexConsumerSnapshot: Encodable {
    let name: String
    let bundleID: String?
}

private struct XVFCodexAppSnapshot: Encodable {
    let appVersion: String
    let macOSVersion: String
    let serviceRunning: Bool
    let outputMuted: Bool
    let visibleIssueCode: String?
}

private struct XVFNetworkMicDiagnostics: Encodable {
    let schema = "xvf-network-microphone-diagnostics"
    let version = 3
    let capturedUptime: TimeInterval
    let app: XVFCodexAppSnapshot
    let audioHealth: XVFHealthSnapshot?
    let hardwareTelemetry: XVFHardwareTelemetrySnapshot
    let consumers: [XVFCodexConsumerSnapshot]
    let excludedData = [
        "audio",
        "transcripts",
        "API keys",
        "Wi-Fi credentials",
        "Keychain",
        "VoiceMem0 content",
    ]
}

enum XVFCodexDiagnosisState: Equatable {
    case idle
    case running
    case cancelling
    case succeeded(String)
    case failed(String)

    var isRunning: Bool {
        switch self {
        case .running, .cancelling:
            true
        case .idle, .succeeded, .failed:
            false
        }
    }

    var isVisible: Bool {
        if case .idle = self { return false }
        return true
    }

    var isCancelling: Bool {
        if case .cancelling = self { return true }
        return false
    }
}

private struct XVFDashboardFrame: Equatable {
    var health: XVFHealthSnapshot?
    var hardware: XVFHardwareTelemetryPresentationSample

    static let empty = XVFDashboardFrame(
        health: nil,
        hardware: XVFHardwareTelemetryPresentationSample(
            telemetry: .init(),
            capturedUptime: 0
        )
    )
}

@MainActor
final class XVFNetworkMicModel: ObservableObject {
    private static let loginItemRenameMigrationKey =
        "xvf.loginItemRenameMigration.20260901"

    @Published private var dashboardFrame = XVFDashboardFrame.empty
    @Published private(set) var hardwareSpeechState:
        XVFHardwareSpeechState = .unknown
    @Published private(set) var running = false
    @Published private(set) var outputMuted = false
    @Published private(set) var aecReference = XVFAECReferenceHealth()
    @Published private(set) var consumers: [XVFConsumerPresentation] = []
    @Published private(set) var codexDiagnosisState:
        XVFCodexDiagnosisState = .idle
    @Published var lastError: String?
    @Published private(set) var loginEnabled =
        SMAppService.mainApp.status == .enabled

    var onStatusChange: (() -> Void)?

    private var service: XVFNetworkClientService?
    private var previousImportantState: XVFHealthState?
    private var startInFlight = false
    private var consumerRefreshInFlight = false
    private var lastConsumerRefreshUptime: TimeInterval = 0
    private var lastConsumerInputs: [XVFAudioInputConsumer] = []
    private var statusSnapshot: XVFHealthSnapshot?
    private var statusHardwareTelemetry = XVFHardwareTelemetrySnapshot()
    private var dashboardPresentationActive = false
    private var dashboardPresentationGeneration: UInt64 = 0
    private var dashboardPresentationTask: Task<Void, Never>?
    private var dashboardPresentationGate = XVFDashboardPresentationGate()
    private var serviceCallbackGeneration = XVFServiceCallbackGeneration()
    private let codexDiagnosticRunner = XVFCodexDiagnosticRunner()
    private var codexDiagnosisTask: Task<Void, Never>?
    private let defaults: UserDefaults
    private let liveEvidenceReporter: XVFNetworkMicLiveEvidenceReporter?
    private var lastStopReason: String?

    init(
        defaults: UserDefaults = .standard,
        liveEvidenceReporter: XVFNetworkMicLiveEvidenceReporter? =
            .fromProcessEnvironment()
    ) {
        self.defaults = defaults
        self.liveEvidenceReporter = liveEvidenceReporter
    }

    var liveEvidenceEnabled: Bool {
        liveEvidenceReporter != nil
    }

    var snapshot: XVFHealthSnapshot? {
        dashboardFrame.health
    }

    var hardwareTelemetry: XVFHardwareTelemetrySnapshot {
        dashboardFrame.hardware.telemetry
    }

    var hardwareTelemetryAgeMilliseconds: Int? {
        dashboardFrame.hardware.ageMilliseconds
    }

    var state: XVFHealthState {
        statusSnapshot?.state ?? (running ? .starting : .stopped)
    }

    var hasLoopbackMonitorWarning: Bool {
        statusSnapshot?.warnings.contains(.loopbackProbeUnavailable) == true
    }

    var statusText: String {
        if lastError != nil, !running {
            return "网络麦克风启动失败"
        }
        if outputMuted, running {
            return "网络麦克风已静音"
        }
        return switch state {
        case .stopped: "网络麦克风已停止"
        case .starting: "正在连接四麦阵列"
        case .healthyIdle, .active: "麦克风工作正常"
        case .degraded: "音频链路需要恢复"
        case .recovering: "正在自动恢复"
        case .unavailable: "网络麦克风不可用"
        case .unknown: "正在确认链路状态"
        }
    }

    var statusDetail: String {
        if let lastError, !running {
            return lastError
        }
        if outputMuted, running {
            return "闪电说和 VoiceMem0 当前收到数字静音"
        }
        if hasLoopbackMonitorWarning,
           state == .healthyIdle || state == .active {
            return state == .active
                ? "语音正在传输；\(loopbackMonitorText)"
                : "音频链路正常；\(loopbackMonitorText)"
        }
        return switch state {
        case .active: "当前有声音输入"
        case .healthyIdle: "链路正常，当前环境安静"
        case .stopped: "启动后才会向虚拟麦克风提供音频"
        case .starting: "正在等待 ESP32 的网络音频"
        case .recovering: "完成后会通过虚拟麦克风回读确认"
        case .degraded, .unavailable, .unknown: reasonText
        }
    }

    var menuBarSymbol: String {
        if lastError != nil, !running {
            return "exclamationmark.triangle.fill"
        }
        if outputMuted, running { return "mic.slash.fill" }
        return switch state {
        case .stopped, .unknown, .unavailable: "mic.slash"
        case .starting: "mic"
        case .healthyIdle, .active:
            hardwareSpeechActive ? "mic.fill" : "mic"
        case .degraded, .recovering: "arrow.triangle.2.circlepath"
        }
    }

    var statusSymbol: String {
        if lastError != nil, !running {
            return "exclamationmark.triangle.fill"
        }
        if outputMuted, running { return "mic.slash.fill" }
        return switch state {
        case .stopped, .unknown: "mic.slash"
        case .starting: "mic"
        case .healthyIdle, .active:
            hardwareSpeechActive ? "mic.fill" : "mic"
        case .degraded, .recovering: "arrow.triangle.2.circlepath"
        case .unavailable: "exclamationmark.octagon.fill"
        }
    }

    var hardwareFreshness: XVFHardwareTelemetryFreshness {
        dashboardFrame.hardware.freshness
    }

    var hardwareSpeechActive: Bool {
        hardwareSpeechState == .active
    }

    var hardwareDoADegrees: Double? {
        guard hardwareFreshness == .fresh,
              hardwareTelemetry.packet?.validity.contains(
                .fourBeamDoA
              ) == true else {
            return nil
        }
        return hardwareTelemetry.packet?.autoSelectedDoADegrees
    }

    var hardwareDoAPresentation: XVFDoADirectionPresentation? {
        guard let hardwareDoADegrees else { return nil }
        return XVFDoADirectionPresentation(
            boardDegrees: hardwareDoADegrees
        )
    }

    var hardwareSpeechMethodText: String {
        switch hardwareTelemetry.packet?.speechMethod {
        case .dedicatedXVFVAD: "XVF 专用 VAD · 实时确认"
        case .autoBeamSpeechEnergyHysteresis:
            "波束能量推断 · 实时确认"
        case .processedDoAPresence:
            "DoA 存在性推断 · 实时确认"
        case .some(XVFHardwareSpeechMethod.none), nil:
            "当前固件尚未验证可靠 VAD 读回"
        }
    }

    private func statusHardwareDoAPresentation(
        telemetry: XVFHardwareTelemetrySnapshot,
        freshness: XVFHardwareTelemetryFreshness
    ) -> XVFDoADirectionPresentation? {
        guard freshness == .fresh,
              telemetry.packet?.validity.contains(.fourBeamDoA) == true,
              let degrees = telemetry.packet?.autoSelectedDoADegrees else {
            return nil
        }
        return XVFDoADirectionPresentation(boardDegrees: degrees)
    }

    private func statusHardwareSpeechMethodText(
        telemetry: XVFHardwareTelemetrySnapshot
    ) -> String {
        switch telemetry.packet?.speechMethod {
        case .dedicatedXVFVAD: "XVF 专用 VAD · 实时确认"
        case .autoBeamSpeechEnergyHysteresis:
            "波束能量推断 · 实时确认"
        case .processedDoAPresence:
            "DoA 存在性推断 · 实时确认"
        case .some(XVFHardwareSpeechMethod.none), nil:
            "当前固件尚未验证可靠 VAD 读回"
        }
    }

    var hardwareTooltipText: String {
        let telemetry = service?.hardwareTelemetrySnapshot()
            ?? statusHardwareTelemetry
        let freshness = telemetry.freshness(
            nowUptime: ProcessInfo.processInfo.systemUptime
        )
        let direction = statusHardwareDoAPresentation(
            telemetry: telemetry,
            freshness: freshness
        )
        switch freshness {
        case .awaiting:
            return "ESP32 尚未发送 VAD / DoA 状态，音频不受影响"
        case .receiverUnavailable:
            return "设备状态接收器不可用，音频不受影响"
        case .stale:
            return "设备状态数据延迟，音频不受影响"
        case .interrupted:
            return "设备状态数据已中断，音频仍独立运行"
        case .fresh:
            guard telemetry.packet?.validity.contains(
                .speechState
            ) == true else {
                if let direction {
                    return "\(direction.approximateClockText)已读回；"
                        + "VAD 尚未验证"
                }
                return "设备状态已连接；VAD 尚未验证"
            }
            let speech = switch hardwareSpeechState {
            case .active: "检测到人声"
            case .inactive: "当前无人声"
            case .unknown: "状态未知"
            }
            if let direction {
                return "硬件语音：\(speech)；"
                    + "\(direction.approximateClockText)"
                    + "（\(direction.boardAzimuthText)）"
            }
            return "硬件语音：\(speech)（\(statusHardwareSpeechMethodText(telemetry: telemetry))）"
        }
    }

    var statusColor: Color {
        if lastError != nil, !running { return .red }
        if outputMuted, running { return .gray }
        if hasLoopbackMonitorWarning,
           state == .healthyIdle || state == .active {
            return .orange
        }
        return switch state {
        case .stopped, .unknown: .gray
        case .starting: .yellow
        case .healthyIdle, .active: .green
        case .degraded, .recovering: .orange
        case .unavailable: .red
        }
    }

    var statusNSColor: NSColor {
        if lastError != nil, !running { return .systemRed }
        if outputMuted, running { return .secondaryLabelColor }
        if hasLoopbackMonitorWarning,
           state == .healthyIdle || state == .active {
            return .systemOrange
        }
        return switch state {
        case .stopped, .unknown: .secondaryLabelColor
        case .starting: .systemYellow
        case .healthyIdle, .active: .systemGreen
        case .degraded, .recovering: .systemOrange
        case .unavailable: .systemRed
        }
    }

    var loopbackMonitorText: String {
        switch statusSnapshot?.recovery.result {
        case .inProgress, .suppressedByBackoff:
            "回读检测正在恢复，收音不受影响"
        case .circuitOpen:
            "回读检测暂停，收音不受影响"
        case .failed:
            "回读检测暂不可用，收音不受影响"
        default:
            "回读检测受限，收音不受影响"
        }
    }

    var reasonText: String {
        guard let reason = statusSnapshot?.reason else { return "尚未启动" }
        return switch reason {
        case .none: "链路正常"
        case .awaitingPackets: "正在等待网络音频"
        case .insufficientEvidence: "正在收集健康证据"
        case .packetDelayed: "网络音频出现延迟"
        case .sourceOffline: "没有收到 XVF 网络音频"
        case .rendererStopped: "虚拟麦克风输出已停止"
        case .rendererCallbackStalled: "虚拟麦克风输出没有继续运行"
        case .loopbackProbeStalled: "回读检测已停止，收音链路仍正常"
        case .sourceActiveSinkSilent: "网络有声音，但虚拟麦克风没有声音"
        case .virtualMicrophoneMissing: "没有找到配置的虚拟麦克风"
        case .outputRouteChanged: "系统音频路由发生变化"
        case .serviceFailure: "网络麦克风服务启动失败"
        }
    }

    func start() async {
        guard !running, !startInFlight else { return }
        lastStopReason = nil
        startInFlight = true
        defer { startInFlight = false }
        statusSnapshot = nil
        statusHardwareTelemetry = .init()
        dashboardPresentationGate.reset()
        hardwareSpeechState = .unknown
        aecReference = .init()
        lastError = nil
        let composition: XVFNetworkMicServiceComposition
        do {
            composition = try .load(from: defaults)
            if liveEvidenceReporter != nil {
                let output = try XVFAudioDevices.resolveOutput(
                    query: composition.clientConfiguration.outputDeviceUID
                )
                liveEvidenceReporter?.recordConfiguration(
                    composition,
                    outputDevice: output
                )
            }
        } catch {
            lastError = error.localizedDescription
            liveEvidenceReporter?.recordFailure(error.localizedDescription)
            notifyStatusChange()
            return
        }
        let client = composition.makeService()
        let callbackGeneration = serviceCallbackGeneration.begin()
        let healthStatusRelay = XVFHealthStatusEventRelay()
        client.setSnapshotHandler { [weak self] value in
            guard healthStatusRelay.shouldForward(value) else { return }
            Task { @MainActor [weak self] in
                guard let self,
                      self.serviceCallbackGeneration.accepts(
                        callbackGeneration
                      ) else {
                    return
                }
                self.acceptHealthStatusEvent(value)
            }
        }
        let hardwareStatusRelay = XVFHardwareStatusEventRelay()
        client.setHardwareTelemetryHandler { [weak self] value in
            let now = ProcessInfo.processInfo.systemUptime
            guard let event = hardwareStatusRelay.ingest(
                value,
                nowUptime: now
            ) else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self,
                      self.serviceCallbackGeneration.accepts(
                        callbackGeneration
                      ) else {
                    return
                }
                self.acceptHardwareStatusEvent(event)
            }
        }
        do {
            try client.start()
            service = client
            running = true
            client.setOutputMuted(outputMuted)
            lastError = nil
            liveEvidenceReporter?.recordWaiting(
                metrics: client.finalBridgeMetrics()
            )
            if dashboardPresentationActive {
                refreshDashboardFrame(bypassRateLimit: true)
                refreshConsumersIfNeeded(force: true)
            }
            notifyStatusChange()
            _ = try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])
            _ = await microphonePermission()
        } catch {
            serviceCallbackGeneration.invalidate()
            client.setSnapshotHandler(nil)
            client.setHardwareTelemetryHandler(nil)
            lastError = error.localizedDescription
            liveEvidenceReporter?.recordFailure(
                error.localizedDescription,
                metrics: client.finalBridgeMetrics()
            )
            notifyStatusChange()
        }
    }

    func stop(reason: String = "requested") {
        guard lastStopReason == nil || running || service != nil else { return }
        let finalMetrics = service?.finalBridgeMetrics()
        serviceCallbackGeneration.invalidate()
        service?.setSnapshotHandler(nil)
        service?.setHardwareTelemetryHandler(nil)
        service?.stop()
        service = nil
        running = false
        statusSnapshot = nil
        statusHardwareTelemetry = .init()
        dashboardFrame = .empty
        dashboardPresentationGate.reset()
        hardwareSpeechState = .unknown
        lastConsumerInputs = []
        consumers = []
        liveEvidenceReporter?.recordStopped(
            metrics: finalMetrics,
            reason: reason
        )
        lastStopReason = reason
        notifyStatusChange()
    }

    func publishLiveEvidenceSnapshot() {
        guard let liveEvidenceReporter else { return }
        if let statusSnapshot, running {
            liveEvidenceReporter.recordHealth(
                statusSnapshot,
                metrics: service?.finalBridgeMetrics()
            )
        } else if running {
            liveEvidenceReporter.recordWaiting(
                metrics: service?.finalBridgeMetrics()
            )
        }
    }

    func toggleOutputMute() {
        guard running else { return }
        outputMuted.toggle()
        service?.setOutputMuted(outputMuted)
        notifyStatusChange()
    }

    /// Starts and stops only the optional dashboard presentation loop. The
    /// audio bridge, VAD confirmation, health evaluation, route safety, and
    /// automatic recovery remain active regardless of this setting.
    func setDashboardPresentationActive(_ active: Bool) {
        guard dashboardPresentationActive != active else { return }
        dashboardPresentationActive = active
        dashboardPresentationGeneration &+= 1
        dashboardPresentationGate.setPresentationEnabled(active)

        guard active else {
            dashboardPresentationTask?.cancel()
            dashboardPresentationTask = nil
            return
        }

        refreshDashboardFrame(bypassRateLimit: true)
        refreshConsumersIfNeeded(force: true)
        dashboardPresentationTask?.cancel()
        dashboardPresentationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    return
                }
                guard let self,
                      self.dashboardPresentationActive,
                      !Task.isCancelled else {
                    return
                }
                self.refreshDashboardFrame()
            }
        }
    }

    func repair() {
        service?.repair()
    }

    private func acceptHealthStatusEvent(_ value: XVFHealthSnapshot) {
        statusSnapshot = value
        aecReference = service?.aecReferenceSnapshot() ?? .init()
        if outputMuted != value.outputMuted {
            outputMuted = value.outputMuted
        }
        notifyForImportantTransition(value)
        if dashboardPresentationActive {
            refreshDashboardFrame(bypassRateLimit: true)
        }
        liveEvidenceReporter?.recordHealth(
            value,
            metrics: service?.finalBridgeMetrics()
        )
        notifyStatusChange()
    }

    private func acceptHardwareStatusEvent(_ event: XVFHardwareStatusEvent) {
        statusHardwareTelemetry = event.telemetry
        if event.speechChanged,
           hardwareSpeechState != event.speechState {
            hardwareSpeechState = event.speechState
        }
        if (event.speechChanged || event.freshnessChanged),
           dashboardPresentationActive {
            refreshDashboardFrame(bypassRateLimit: true)
        }
        notifyStatusChange()
    }

    private func refreshDashboardFrame(
        bypassRateLimit: Bool = false
    ) {
        guard dashboardPresentationActive else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard dashboardPresentationGate.shouldPresent(
            nowUptime: now,
            bypassRateLimit: bypassRateLimit
        ) else {
            return
        }

        let telemetry = service?.hardwareTelemetrySnapshot()
            ?? statusHardwareTelemetry
        dashboardFrame = XVFDashboardFrame(
            health: service?.snapshot() ?? statusSnapshot,
            hardware: XVFHardwareTelemetryPresentationSample(
                telemetry: telemetry,
                capturedUptime: now
            )
        )
        refreshConsumersIfNeeded()
    }

    func requestCodexDiagnosis() {
        guard !codexDiagnosisState.isRunning else { return }

        let alert = NSAlert()
        alert.messageText = "使用 Codex 检查当前音频链路？"
        alert.informativeText = """
        本次会把脱敏后的设备状态、局域网地址和设备标识、音频电平、\
        虚拟麦克风/Core Audio 路由、恢复计数，以及正在使用麦克风的应用名称\
        交给当前已登录的 Codex 分析。

        不发送音频、转写、API Key、Wi-Fi 密码、Keychain 或 VoiceMem0 内容。\
        Codex 只分析这份快照，不会修改工程、系统设置或执行修复。

        Codex CLI 在本机启动，但模型推理通常在 OpenAI 云端完成。
        """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "本次发送并诊断")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        guard let data = makeCodexDiagnosticData() else {
            codexDiagnosisState = .failed("无法生成脱敏诊断快照。")
            return
        }
        codexDiagnosisState = .running
        codexDiagnosisTask?.cancel()
        codexDiagnosisTask = Task { [weak self] in
            guard let self else { return }
            let result = await codexDiagnosticRunner.run(
                redactedJSON: data
            )
            guard !Task.isCancelled else { return }
            switch result {
            case let .success(text):
                codexDiagnosisState = .succeeded(text)
            case let .failure(failure):
                codexDiagnosisState = .failed(failure.message)
            }
            codexDiagnosisTask = nil
        }
    }

    func cancelCodexDiagnosis() {
        guard case .running = codexDiagnosisState else { return }
        codexDiagnosisState = .cancelling
        Task { [weak self] in
            await self?.cancelCodexDiagnosisAndWait()
        }
    }

    func cancelCodexDiagnosisAndWait() async {
        switch codexDiagnosisState {
        case .running:
            codexDiagnosisState = .cancelling
        case .cancelling:
            break
        case .idle, .succeeded, .failed:
            return
        }
        let task = codexDiagnosisTask
        task?.cancel()
        await codexDiagnosticRunner.cancel()
        await task?.value
        codexDiagnosisTask = nil
        if case .cancelling = codexDiagnosisState {
            codexDiagnosisState = .failed("诊断已取消。")
        }
    }

    func dismissCodexDiagnosis() {
        guard !codexDiagnosisState.isRunning else { return }
        codexDiagnosisState = .idle
    }

    private func makeCodexDiagnosticData() -> Data? {
        let appVersion =
            Bundle.main.object(
                forInfoDictionaryKey: "CFBundleShortVersionString"
            ) as? String ?? "unknown"
        let diagnostics = XVFNetworkMicDiagnostics(
            capturedUptime: ProcessInfo.processInfo.systemUptime,
            app: XVFCodexAppSnapshot(
                appVersion: appVersion,
                macOSVersion:
                    ProcessInfo.processInfo.operatingSystemVersionString,
                serviceRunning: running,
                outputMuted: outputMuted,
                visibleIssueCode: codexVisibleIssueCode
            ),
            audioHealth: service?.snapshot() ?? statusSnapshot,
            hardwareTelemetry:
                service?.hardwareTelemetrySnapshot()
                ?? statusHardwareTelemetry,
            consumers: consumers.map {
                XVFCodexConsumerSnapshot(
                    name: $0.name,
                    bundleID: $0.bundleID
                )
            }
        )
        return try? JSONEncoder.pretty.encode(diagnostics)
    }

    private var codexVisibleIssueCode: String? {
        guard let lastError else { return nil }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .denied
            || lastError.contains("麦克风权限") {
            return "microphonePermissionDenied"
        }
        if lastError.contains("登录启动") {
            return "loginItemRegistrationFailed"
        }
        if lastError.contains("虚拟麦克风") {
            return "virtualMicrophoneUnavailable"
        }
        if lastError.localizedCaseInsensitiveContains("bind")
            || lastError.contains("绑定")
            || lastError.contains("errno=48") {
            return "udpBindFailed"
        }
        return "unclassifiedVisibleIssue"
    }

    func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            loginEnabled = SMAppService.mainApp.status == .enabled
            lastError = nil
        } catch {
            loginEnabled = SMAppService.mainApp.status == .enabled
            lastError = "登录启动设置失败：\(error.localizedDescription)"
        }
    }

    func repairLoginItemRegistration() {
        do {
            if SMAppService.mainApp.status == .enabled,
               !defaults.bool(forKey: Self.loginItemRenameMigrationKey) {
                try SMAppService.mainApp.unregister()
                try SMAppService.mainApp.register()
                defaults.set(true, forKey: Self.loginItemRenameMigrationKey)
            } else if SMAppService.mainApp.status != .enabled {
                try SMAppService.mainApp.register()
            }
            loginEnabled = true
        } catch {
            loginEnabled = SMAppService.mainApp.status == .enabled
            lastError = "登录启动设置修复失败：\(error.localizedDescription)"
        }
    }

    private func refreshConsumersIfNeeded(force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        guard dashboardPresentationActive,
              !consumerRefreshInFlight,
              force || now - lastConsumerRefreshUptime >= 3 else {
            return
        }
        consumerRefreshInFlight = true
        lastConsumerRefreshUptime = now
        let presentationGeneration = dashboardPresentationGeneration
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let virtualMicrophoneUID = snapshot?.loopback.deviceUID
            ?? XVFNetworkMicPersistedConfiguration.defaultOutputUID
        Task { [weak self] in
            let values = await Task.detached {
                (try? XVFAudioDevices.activeInputConsumers(
                    deviceUID: virtualMicrophoneUID
                )) ?? []
            }.value
            guard let self else { return }
            guard dashboardPresentationActive,
                  dashboardPresentationGeneration == presentationGeneration
            else {
                consumerRefreshInFlight = false
                lastConsumerRefreshUptime = 0
                return
            }
            let activeInputs = values.filter { $0.pid != ownPID }
            guard activeInputs != lastConsumerInputs else {
                consumerRefreshInFlight = false
                return
            }
            lastConsumerInputs = activeInputs
            consumers = activeInputs.map { value in
                let application = NSRunningApplication(
                    processIdentifier: value.pid
                )
                let fallbackIcon = NSImage(
                    systemSymbolName: "app.fill",
                    accessibilityDescription: nil
                ) ?? NSImage()
                return XVFConsumerPresentation(
                    pid: value.pid,
                    name: application?.localizedName
                        ?? value.bundleID
                        ?? "进程 \(value.pid)",
                    bundleID: value.bundleID,
                    icon: application?.icon ?? fallbackIcon
                )
            }
            consumerRefreshInFlight = false
        }
    }

    private func notifyStatusChange() {
        onStatusChange?()
    }

    private func notifyForImportantTransition(_ value: XVFHealthSnapshot) {
        let previous = previousImportantState
        previousImportantState = value.state
        guard previous != value.state else { return }
        let body: String?
        switch value.state {
        case .unavailable:
            body = "网络麦克风不可用：\(reasonText)"
        case .degraded:
            body = "检测到音频链路异常：\(reasonText)"
        case .healthyIdle, .active:
            if previous == .degraded
                || previous == .recovering
                || previous == .unavailable {
                body = "XVF 到虚拟麦克风的音频已经恢复。"
            } else {
                body = nil
            }
        default:
            body = nil
        }
        guard let body else { return }
        let content = UNMutableNotificationContent()
        content.title = "XVF 麦克风桥"
        content.body = body
        let request = UNNotificationRequest(
            identifier: "xvf-health-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    private func microphonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            true
        case .notDetermined:
            await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) {
                    continuation.resume(returning: $0)
                }
            }
        case .denied, .restricted:
            false
        @unknown default:
            false
        }
    }

}

private enum XVFStatusBadgeShape: Equatable {
    case microphone
    case dot
}

private final class XVFStatusBadgeView: NSView {
    var color: NSColor = .secondaryLabelColor {
        didSet {
            if !oldValue.isEqual(color) {
                needsDisplay = true
            }
        }
    }
    var shape: XVFStatusBadgeShape = .microphone {
        didSet {
            if oldValue != shape {
                needsDisplay = true
            }
        }
    }
    var speechActive = false {
        didSet {
            if oldValue != speechActive {
                needsDisplay = true
            }
        }
    }

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        switch shape {
        case .microphone:
            // Draw the microphone as one glyph. The coloured capsule is the
            // microphone head itself, rather than an overlay on an SF Symbol,
            // so there is no second outline that can drift out of alignment.
            let microphoneHead = NSRect(
                x: (bounds.width - 5) / 2,
                y: 7.25,
                width: 5,
                height: 8.75
            )
            color.withAlphaComponent(speechActive ? 1 : 0.78).setFill()
            NSBezierPath(
                roundedRect: microphoneHead,
                xRadius: 2.5,
                yRadius: 2.5
            ).fill()

            let frameColor = NSColor.labelColor
            frameColor.setStroke()
            let support = NSBezierPath()
            support.lineWidth = 1.45
            support.lineCapStyle = .round
            support.move(to: NSPoint(x: 4.75, y: 9.25))
            support.curve(
                to: NSPoint(x: bounds.midX, y: 4.75),
                controlPoint1: NSPoint(x: 4.75, y: 6.3),
                controlPoint2: NSPoint(x: 6.45, y: 4.75)
            )
            support.curve(
                to: NSPoint(x: bounds.width - 4.75, y: 9.25),
                controlPoint1: NSPoint(
                    x: bounds.width - 6.45,
                    y: 4.75
                ),
                controlPoint2: NSPoint(
                    x: bounds.width - 4.75,
                    y: 6.3
                )
            )
            support.stroke()

            let stem = NSBezierPath()
            stem.lineWidth = 1.45
            stem.lineCapStyle = .round
            stem.move(to: NSPoint(x: bounds.midX, y: 4.7))
            stem.line(to: NSPoint(x: bounds.midX, y: 2.65))
            stem.move(to: NSPoint(x: 6.25, y: 2.5))
            stem.line(to: NSPoint(x: bounds.width - 6.25, y: 2.5))
            stem.stroke()
        case .dot:
            color.setFill()
            let dot = NSRect(
                x: bounds.width - 5,
                y: bounds.height - 5,
                width: 4.5,
                height: 4.5
            )
            NSBezierPath(ovalIn: dot).fill()
        }
    }
}

@MainActor
final class XVFNetworkMicAppDelegate:
    NSObject,
    NSApplicationDelegate,
    NSWindowDelegate
{
    private let model = XVFNetworkMicModel()
    private var statusItem: NSStatusItem?
    private var statusBadge: XVFStatusBadgeView?
    private var mainWindow: NSWindow?
    private var suspendedWindowFrame: NSRect?
    private var pendingSingleClick: DispatchWorkItem?
    private var signalSources: [DispatchSourceSignal] = []
    private var terminationReason: String?

    override init() {
        super.init()
        installSignalHandlers()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureStatusItem()
        model.repairLoginItemRegistration()
        model.onStatusChange = { [weak self] in
            self?.updateStatusItem()
        }
        updateStatusItem()
        Task {
            for attempt in 0..<3 {
                guard !model.running else { return }
                await model.start()
                guard !model.running, attempt < 2 else { return }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(
        _ sender: NSApplication
    ) -> Bool {
        false
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        showMainWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop(reason: terminationReason ?? "application-terminate")
    }

    func applicationDidHide(_ notification: Notification) {
        suspendDashboardPresentation()
    }

    func applicationDidUnhide(_ notification: Notification) {
        updateDashboardPresentationState()
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(
            withLength: NSStatusItem.squareLength
        )
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(handleStatusItemClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        let badge = XVFStatusBadgeView()
        badge.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 18),
            badge.heightAnchor.constraint(equalToConstant: 18),
            badge.centerXAnchor.constraint(
                equalTo: button.centerXAnchor
            ),
            badge.centerYAnchor.constraint(
                equalTo: button.centerYAnchor
            ),
        ])
        statusBadge = badge
        statusItem = item
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp {
            pendingSingleClick?.cancel()
            showContextMenu(relativeTo: sender)
            return
        }
        if event.clickCount == 2 {
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
            model.toggleOutputMute()
            return
        }
        if event.clickCount > 2 {
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
            return
        }
        pendingSingleClick?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.showMainWindow()
            self?.pendingSingleClick = nil
        }
        pendingSingleClick = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + NSEvent.doubleClickInterval,
            execute: work
        )
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let usesCustomMicrophone =
            !model.outputMuted
            && (model.state == .starting
                || model.state == .healthyIdle
                || model.state == .active)
        let symbolConfiguration = NSImage.SymbolConfiguration(
            pointSize: 14,
            weight: .medium
        )
        let image = NSImage(
            systemSymbolName: model.menuBarSymbol,
            accessibilityDescription: model.statusText
        )?.withSymbolConfiguration(symbolConfiguration)
        image?.isTemplate = true
        button.image = usesCustomMicrophone ? nil : image
        button.contentTintColor = nil
        statusBadge?.color = model.statusNSColor
        statusBadge?.speechActive =
            usesCustomMicrophone && model.hardwareSpeechActive
        statusBadge?.shape = usesCustomMicrophone ? .microphone : .dot
        statusBadge?.isHidden = if model.lastError != nil, !model.running {
            false
        } else {
            switch model.state {
            case .degraded, .recovering:
                false
            default:
                !usesCustomMicrophone
            }
        }
        let hardwareTooltip = model.hardwareTooltipText
        button.toolTip = [
            "\(model.statusText)：\(model.statusDetail)",
            hardwareTooltip,
            model.outputMuted
                ? "单击打开控制中心，双击解除全局静音"
                : "单击打开控制中心，双击静音所有应用",
        ].joined(separator: "。") + "。"
        button.setAccessibilityLabel(model.statusText)
        button.setAccessibilityHelp(
            "\(model.statusDetail)。\(hardwareTooltip)。"
                + (
                    model.outputMuted
                        ? "单击打开控制中心，双击解除全局静音。"
                        : "单击打开控制中心，双击静音所有应用。"
                )
        )
    }

    private func showMainWindow() {
        let shouldCenterWindow = mainWindow == nil
        if mainWindow == nil {
            let window = NSWindow(
                contentViewController: makeDashboardContentController()
            )
            window.title = "XVF 麦克风桥"
            window.styleMask = [
                .titled,
                .closable,
                .miniaturizable,
                .resizable,
            ]
            window.setContentSize(NSSize(width: 720, height: 760))
            window.minSize = NSSize(width: 640, height: 600)
            window.delegate = self
            // Swift/ARC owns this window through `mainWindow`. AppKit's
            // legacy release-on-close behavior must stay disabled; the
            // delegate below explicitly drops the hosting view and reference.
            window.isReleasedWhenClosed = false
            mainWindow = window
        }
        installDashboardContentIfNeeded()
        if mainWindow?.isMiniaturized == true {
            mainWindow?.deminiaturize(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        if shouldCenterWindow {
            mainWindow?.center()
        }
        mainWindow?.makeKeyAndOrderFront(nil)
        model.setDashboardPresentationActive(true)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow,
              closingWindow === mainWindow else {
            return
        }
        model.setDashboardPresentationActive(false)
        closingWindow.contentViewController = nil
        closingWindow.delegate = nil
        suspendedWindowFrame = nil
        mainWindow = nil
    }

    func windowDidMiniaturize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window === mainWindow else { return }
        suspendDashboardPresentation()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window === mainWindow else { return }
        updateDashboardPresentationState()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window === mainWindow else { return }
        updateDashboardPresentationState()
    }

    private func updateDashboardPresentationState() {
        guard let window = mainWindow else {
            model.setDashboardPresentationActive(false)
            return
        }
        let visible = window.isVisible
            && !window.isMiniaturized
            && !NSApp.isHidden
            && window.occlusionState.contains(.visible)
        if visible {
            installDashboardContentIfNeeded()
            model.setDashboardPresentationActive(true)
        } else {
            // A window can be temporarily occluded by another window or a
            // Space transition. Pause its periodic frame without throwing
            // away expansion and scroll state. Close, minimize, and Cmd-H use
            // the stronger suspension path below.
            model.setDashboardPresentationActive(false)
        }
    }

    private func makeDashboardContentController() -> NSViewController {
        let root = XVFNetworkMicDashboard()
            .environmentObject(model)
        return NSHostingController(rootView: root)
    }

    private func installDashboardContentIfNeeded() {
        guard let window = mainWindow,
              window.contentViewController == nil else { return }
        let frameBeforeInstalling = suspendedWindowFrame
        window.contentViewController = makeDashboardContentController()
        if let frameBeforeInstalling {
            // Installing a fresh NSHostingController can cause AppKit to
            // adopt the SwiftUI view's fitting size. Restore the user's
            // existing window geometry after the hidden hierarchy returns.
            window.setFrame(frameBeforeInstalling, display: false)
        }
        suspendedWindowFrame = nil
    }

    private func suspendDashboardPresentation() {
        model.setDashboardPresentationActive(false)
        // Releasing the HostingController guarantees that even rare VAD or
        // recovery events cannot recompute a hidden SwiftUI hierarchy.
        guard let window = mainWindow,
              window.contentViewController != nil else { return }
        suspendedWindowFrame = window.frame
        window.contentViewController = nil
    }

    private func showContextMenu(relativeTo button: NSStatusBarButton) {
        let menu = NSMenu()
        menu.addItem(
            withTitle: "打开控制中心",
            action: #selector(openDashboard),
            keyEquivalent: ""
        ).target = self
        menu.addItem(
            withTitle: model.outputMuted ? "解除全局静音" : "静音所有应用",
            action: #selector(toggleMute),
            keyEquivalent: ""
        ).target = self
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "重新连接音频链路",
            action: #selector(repair),
            keyEquivalent: ""
        ).target = self
        let codexItem = menu.addItem(
            withTitle: model.codexDiagnosisState.isCancelling
                ? "正在停止 Codex 诊断…"
                : model.codexDiagnosisState.isRunning
                    ? "取消 Codex 诊断"
                    : "使用 Codex 诊断…",
            action: #selector(toggleCodexDiagnosis),
            keyEquivalent: ""
        )
        codexItem.target = self
        codexItem.isEnabled = !model.codexDiagnosisState.isCancelling
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "退出",
            action: #selector(quit),
            keyEquivalent: ""
        ).target = self
        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: button.bounds.height + 4),
            in: button
        )
    }

    @objc private func openDashboard() {
        showMainWindow()
    }

    @objc private func toggleMute() {
        model.toggleOutputMute()
    }

    @objc private func repair() {
        model.repair()
    }

    @objc private func toggleCodexDiagnosis() {
        showMainWindow()
        if model.codexDiagnosisState.isRunning {
            model.cancelCodexDiagnosis()
        } else {
            model.requestCodexDiagnosis()
        }
    }

    @objc private func quit() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await model.cancelCodexDiagnosisAndWait()
            terminationReason = "menu-quit"
            model.stop(reason: terminationReason ?? "menu-quit")
            NSApplication.shared.terminate(nil)
        }
    }

    private func installSignalHandlers() {
        for (value, name) in [
            (SIGTERM, "SIGTERM"),
            (SIGHUP, "SIGHUP"),
            (SIGINT, "SIGINT"),
        ] {
            Darwin.signal(value, SIG_IGN)
            let source = DispatchSource.makeSignalSource(
                signal: value,
                queue: .main
            )
            source.setEventHandler { [weak self] in
                self?.terminateAfterSignal(name)
            }
            signalSources.append(source)
            source.resume()
        }
        if model.liveEvidenceEnabled {
            Darwin.signal(SIGUSR1, SIG_IGN)
            let source = DispatchSource.makeSignalSource(
                signal: SIGUSR1,
                queue: .main
            )
            source.setEventHandler { [weak self] in
                self?.model.publishLiveEvidenceSnapshot()
            }
            signalSources.append(source)
            source.resume()
        }
    }

    private func terminateAfterSignal(_ name: String) {
        guard terminationReason == nil else { return }
        terminationReason = "signal-\(name)"
        model.stop(reason: terminationReason ?? "signal")
        NSApplication.shared.terminate(nil)
    }
}

@main
struct XVFNetworkMicApp: App {
    @NSApplicationDelegateAdaptor(XVFNetworkMicAppDelegate.self)
    private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

private struct XVFNetworkMicDashboard: View {
    @EnvironmentObject private var model: XVFNetworkMicModel
    @State private var detailsExpanded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                statusHeader
                routeCard
                hardwareCard
                consumersCard
                detailsCard
                actionBar
                if model.codexDiagnosisState.isVisible {
                    codexDiagnosisCard
                }
                if let lastError = model.lastError {
                    Label(lastError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
            .padding(22)
        }
        .frame(minWidth: 640, minHeight: 600)
        .transaction { transaction in
            // Meter and DoA changes are informational snapshots. Avoid
            // spending render time interpolating between one-second samples.
            transaction.animation = nil
        }
    }

    private var statusHeader: some View {
        HStack(spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: model.statusSymbol)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 38)
                Circle()
                    .fill(model.statusColor)
                    .frame(width: 10, height: 10)
                    .overlay {
                        Circle()
                            .stroke(
                                Color(nsColor: .windowBackgroundColor),
                                lineWidth: 2
                            )
                    }
            }
            .frame(width: 44, height: 42)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.statusText)
                    .font(.title2.weight(.semibold))
                Text(model.statusDetail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if model.hasLoopbackMonitorWarning,
                   model.state == .healthyIdle || model.state == .active {
                    Label(
                        "回读检测暂停，应用收音不受影响",
                        systemImage: "info.circle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
            }
            Spacer()
            Button {
                model.toggleOutputMute()
            } label: {
                Label(
                    model.outputMuted ? "解除静音" : "静音所有应用",
                    systemImage: model.outputMuted
                        ? "mic.fill"
                        : "mic.slash.fill"
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(!model.running)
        }
    }

    private var routeCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    routeStage(
                        "XVF 四麦阵列",
                        detail: model.snapshot?.packet.senderAddress
                            ?? "等待设备",
                        indicator: model.snapshot?.packet.senderAddress != nil
                            ? .green
                            : .orange
                    )
                    Image(systemName: "arrow.right")
                        .foregroundStyle(.secondary)
                    routeStage(
                        "局域网音频",
                        detail: networkSummary,
                        indicator: networkStageColor
                    )
                    Image(systemName: "arrow.right")
                        .foregroundStyle(.secondary)
                    routeStage(
                        "虚拟麦克风",
                        detail: virtualMicrophoneSummary,
                        indicator: virtualMicrophoneStageColor
                    )
                }
                Divider()
                HStack(spacing: 18) {
                    levelView(
                        title: "网络输入",
                        level: model.snapshot?.sourceSignal.rmsDBFS
                    )
                    levelView(
                        title: "虚拟麦克风",
                        level: loopbackProbeFresh
                            ? model.snapshot?.loopback.signal.rmsDBFS
                            : nil,
                        unavailableText: loopbackProbeFresh
                            ? nil
                            : "仅回读检测暂停"
                    )
                    Spacer()
                    Label(
                        "只允许输出到虚拟双工设备",
                        systemImage: "lock.shield.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.green)
                }
                if outputRouteChanged {
                    Label(
                        "物理扬声器发生变化；XVF 输出仍被锁定到虚拟麦克风。",
                        systemImage: "speaker.wave.2.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
            }
            .padding(6)
        } label: {
            Label("音频链路", systemImage: "point.3.connected.trianglepath.dotted")
        }
    }

    private var hardwareCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("设备实时状态")
                            .font(.callout.weight(.semibold))
                        Text("状态通道与音频链路相互独立；状态中断不会影响收音")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label(
                        hardwareFreshnessText,
                        systemImage: hardwareFreshnessSymbol
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(hardwareFreshnessColor)
                }

                if model.hardwareTelemetry.packet == nil {
                    VStack(alignment: .leading, spacing: 5) {
                        Label(
                            "当前 XIAO 固件尚未发送 VAD / DoA 状态",
                            systemImage:
                                "antenna.radiowaves.left.and.right.slash"
                        )
                        .font(.callout.weight(.medium))
                        Text(
                            "更新 XIAO 固件后会自动显示，无需手动连接；"
                                + "当前音频收发与虚拟麦克风回读均正常。"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                } else {
                    LazyVGrid(
                        columns: [
                            GridItem(.adaptive(minimum: 245), spacing: 10),
                        ],
                        alignment: .leading,
                        spacing: 10
                    ) {
                        hardwareLiveMetric(
                            title: hardwareSpeechTitle,
                            value: hardwareSpeechText,
                            detail: model.hardwareSpeechMethodText,
                            systemImage: model.hardwareSpeechActive
                                ? "waveform.circle.fill"
                                : "waveform.circle",
                            verified: hardwareSpeechReadbackFresh
                        )
                        hardwareLiveMetric(
                            title: "声源追踪（DoA）",
                            value: hardwareDoADirectionText,
                            detail: hardwareDoADetailText,
                            systemImage: "location.circle",
                            verified: hardwareDoAReadbackFresh
                        )
                    }
                    Text("钟面以设备自身为基准，不是地理航向。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !hardwareSpeechReadbackFresh {
                        Label(
                            "DoA 可以独立读回；VAD 需对当前 XVF 1.0.4 "
                                + "完成静音/讲话校准后，才会标记为实时确认。",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前音频处理")
                        .font(.callout.weight(.semibold))
                    Text(
                        "按当前官方 I²S 固件的默认管线，以下处理已进入 ASR 音频；"
                            + "这里不是实时开关读回。"
                    )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LazyVGrid(
                    columns: [
                        GridItem(.adaptive(minimum: 195), spacing: 8),
                    ],
                    alignment: .leading,
                    spacing: 8
                ) {
                    hardwareCapabilityChip(
                        "四麦阵列",
                        detail: "正在采集",
                        systemImage: "circle.grid.2x2.fill",
                        tint: .green
                    )
                    hardwareCapabilityChip(
                        "Beamforming",
                        detail: "正在生成 ASR 音频",
                        systemImage: "wave.3.right",
                        tint: .green
                    )
                    hardwareCapabilityChip(
                        "AGC 自动增益",
                        detail: "当前 I²S 固件默认开启",
                        systemImage: "slider.horizontal.3",
                        tint: .green
                    )
                    hardwareCapabilityChip(
                        "Noise Suppression",
                        detail: "当前 I²S 固件默认开启",
                        systemImage: "waveform",
                        tint: .green
                    )
                    hardwareCapabilityChip(
                        "去混响",
                        detail: "当前 I²S 固件默认开启",
                        systemImage: "speaker.wave.2.fill",
                        tint: .green
                    )
                    hardwareCapabilityChip(
                        "AEC 回声消除",
                        detail: aecReferenceCardDetail,
                        systemImage: "ear",
                        tint: aecReferenceTint
                    )
                }
                Text(
                    "360° 阵列能力、双固件模式、原始能量与版本号已放入"
                        + "下方“技术信息与故障排查”。"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(6)
        } label: {
            Label("XVF 当前处理与状态", systemImage: "cpu")
        }
    }

    private var consumersCard: some View {
        GroupBox {
            VStack(spacing: 0) {
                if model.consumers.isEmpty {
                    HStack {
                        Image(systemName: "app.dashed")
                            .foregroundStyle(.secondary)
                        Text("暂未检测到其他应用正在读取虚拟麦克风")
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.vertical, 12)
                } else {
                    ForEach(Array(model.consumers.enumerated()), id: \.element.id) {
                        index,
                        consumer in
                        if index > 0 { Divider() }
                        HStack(spacing: 12) {
                            Image(nsImage: consumer.icon)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 30, height: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(consumer.name)
                                    .font(.callout.weight(.medium))
                                Text("正在读取虚拟麦克风")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Label("正在使用", systemImage: "waveform")
                                .font(.caption)
                                .foregroundStyle(.green)
                            Label(
                                "共享输入",
                                systemImage: "point.3.connected.trianglepath.dotted"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("这些应用读取同一条虚拟麦克风音频总线，当前只能全局静音。")
                        }
                        .padding(.vertical, 10)
                    }
                }
                Divider()
                Label(
                    "应用共享同一条虚拟麦克风音频总线，当前只能全局静音；闪电说仅在开始听写时出现。",
                    systemImage: "info.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
            }
            .padding(.horizontal, 6)
        } label: {
            Label("正在使用这个麦克风的应用", systemImage: "square.stack.3d.up")
        }
    }

    private var detailsCard: some View {
        DisclosureGroup("技术信息与故障排查", isExpanded: $detailsExpanded) {
            VStack(spacing: 8) {
                metricRow("设备地址", model.snapshot?.packet.senderAddress ?? "—")
                metricRow("网络包率", packetRateText)
                metricRow("本次设备启动", model.snapshot?.packet.bootID ?? "—")
                metricRow("网络输入电平", levelText(model.snapshot?.sourceSignal))
                metricRow("虚拟麦克风回读", virtualMicrophoneSummary)
                metricRow(
                    "系统默认输入",
                    "保持系统设置；由各应用单独选择"
                )
                metricRow("上次自动恢复", recoveryText)
                metricRow(
                    "当前诊断",
                    model.hasLoopbackMonitorWarning
                        ? "主音频正常；\(model.loopbackMonitorText)"
                        : model.reasonText
                )
                Divider()
                metricRow(
                    "当前处理链",
                    "四麦 · Beamforming · AGC · 降噪 · 去混响"
                )
                metricRow("阵列覆盖", "360° 四麦布局能力")
                metricRow("设备模式", "当前 I²S 16 kHz；USB 需切换固件")
                metricRow("AEC", aecReferenceText)
                Divider()
                metricRow("设备实时状态通道", hardwareFreshnessText)
                metricRow(
                    "状态协议",
                    "\(XVFHardwareTelemetryV1.defaultPort) / UDP XVM1"
                )
                metricRow(hardwareSpeechTitle, hardwareSpeechText)
                metricRow("语音判定方法", model.hardwareSpeechMethodText)
                metricRow("自动波束 DoA", hardwareDoATechnicalText)
                metricRow("自动波束语音能量", hardwareEnergyText)
                metricRow("XVF 固件读回", hardwareFirmwareText)
                metricRow("ESP 可提供的读回", hardwareCapabilitiesText)
                metricRow("处理配置读回", hardwareConfiguredFeaturesText)
                metricRow("XMOS / I²C", hardwareI2CText)
                metricRow("状态接收统计", hardwareReceiverCountersText)
                if let receiverError = model.hardwareTelemetry.receiverError {
                    metricRow("状态接收提示", receiverError)
                }
            }
            .padding(.top, 10)
        }
        .padding(12)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 10)
        )
    }

    private var actionBar: some View {
        HStack {
            Button("重新连接音频链路") {
                model.repair()
            }
            .disabled(!model.running)
            Button(
                model.codexDiagnosisState.isCancelling
                    ? "正在停止 Codex 诊断…"
                    : model.codexDiagnosisState.isRunning
                        ? "取消 Codex 诊断"
                        : "使用 Codex 诊断…"
            ) {
                if model.codexDiagnosisState.isRunning {
                    model.cancelCodexDiagnosis()
                } else {
                    model.requestCodexDiagnosis()
                }
            }
            .disabled(model.codexDiagnosisState.isCancelling)
            Button(model.loginEnabled ? "关闭登录后自动运行" : "登录后自动运行") {
                model.toggleLoginItem()
            }
            Spacer()
            if model.running {
                Button("停止服务") {
                    model.stop()
                }
            } else {
                Button("启动服务") {
                    Task { await model.start() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder
    private var codexDiagnosisCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                switch model.codexDiagnosisState {
                case .idle:
                    EmptyView()
                case .running:
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("正在请 Codex 分析当前链路…")
                                .font(.callout.weight(.medium))
                            Text("只读临时会话，最多运行 120 秒。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("取消") {
                            model.cancelCodexDiagnosis()
                        }
                    }
                case .cancelling:
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("正在安全停止 Codex 诊断…")
                                .font(.callout.weight(.medium))
                            Text("旧任务完全退出后才可再次诊断。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                case let .succeeded(result):
                    Label(
                        "Codex 诊断完成",
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.green)
                    ScrollView {
                        Text(result)
                            .font(.body)
                            .textSelection(.enabled)
                            .frame(
                                maxWidth: .infinity,
                                alignment: .leading
                            )
                            .padding(12)
                    }
                    .frame(minHeight: 120, maxHeight: 320)
                    .background(
                        Color(nsColor: .textBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                    HStack {
                        Label(
                            "没有自动修改文件、音频设置或设备状态",
                            systemImage: "lock.shield"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        Spacer()
                        Button("关闭结果") {
                            model.dismissCodexDiagnosis()
                        }
                    }
                case let .failed(message):
                    Label(
                        "Codex 诊断未完成",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.orange)
                    Text(message)
                        .font(.callout)
                        .textSelection(.enabled)
                    HStack {
                        Text("未执行任何自动修复。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("关闭") {
                            model.dismissCodexDiagnosis()
                        }
                        Button("重试") {
                            model.requestCodexDiagnosis()
                        }
                    }
                }
            }
            .padding(6)
        } label: {
            Label("Codex 链路诊断", systemImage: "stethoscope")
        }
    }

    private var networkHealthy: Bool {
        guard let snapshot = model.snapshot,
              let age = snapshot.lastPacketAgeMilliseconds else {
            return false
        }
        return age <= 1_000
            && (45...55).contains(snapshot.packet.packetsPerSecond)
    }

    private var networkStageColor: Color {
        if networkHealthy { return .green }
        if model.snapshot?.reason == .sourceOffline { return .red }
        return .orange
    }

    private var virtualMicrophoneAudioHealthy: Bool {
        guard let snapshot = model.snapshot,
              let callbackAge = snapshot.renderCallbackAgeMilliseconds else {
            return false
        }
        return snapshot.loopback.deviceAvailable
            && snapshot.render.engineRunning
            && callbackAge <= 2_000
    }

    private var loopbackProbeFresh: Bool {
        guard let snapshot = model.snapshot,
              let callbackAge = snapshot.loopbackCallbackAgeMilliseconds else {
            return false
        }
        return snapshot.loopback.deviceAvailable
            && snapshot.loopback.probeRunning
            && callbackAge <= 2_000
    }

    private var virtualMicrophoneStageColor: Color {
        guard model.snapshot?.loopback.deviceAvailable == true else {
            return .red
        }
        guard virtualMicrophoneAudioHealthy else { return .red }
        return model.hasLoopbackMonitorWarning ? .orange : .green
    }

    private var outputRouteChanged: Bool {
        model.snapshot?.warnings.contains(.defaultOutputChanged) == true
            || model.snapshot?.warnings.contains(
                .defaultSystemOutputChanged
            ) == true
    }

    private var networkSummary: String {
        guard let rate = model.snapshot?.packet.packetsPerSecond,
              rate > 0 else {
            return "等待网络音频"
        }
        return networkHealthy
            ? "网络正常"
            : String(format: "%.0f 包/秒", rate)
    }

    private var virtualMicrophoneSummary: String {
        guard model.snapshot?.loopback.deviceAvailable == true else {
            return "没有找到虚拟麦克风"
        }
        guard virtualMicrophoneAudioHealthy else {
            return "虚拟麦克风输出异常"
        }
        if loopbackProbeFresh { return "输出与回读正常" }
        return model.hasLoopbackMonitorWarning
            ? "音频正在输出 · 仅回读检测暂停"
            : "音频输出正常"
    }

    private var packetRateText: String {
        guard let rate = model.snapshot?.packet.packetsPerSecond else {
            return "—"
        }
        return String(format: "%.1f 包/秒（正常值约 50）", rate)
    }

    private var recoveryText: String {
        guard let recovery = model.snapshot?.recovery else {
            return "没有执行过"
        }
        return switch recovery.result {
        case .verified: "成功"
        case .inProgress: "正在进行"
        case .failed: "失败"
        case .suppressedByBackoff: "等待重试"
        case .circuitOpen: "自动恢复已暂时停止"
        case .neverAttempted: "没有执行过"
        }
    }

    private var hardwarePacket: XVFHardwareTelemetryPacket? {
        model.hardwareTelemetry.packet
    }

    private var hardwareIsFresh: Bool {
        model.hardwareFreshness == .fresh
    }

    private var aecReferenceClosed: Bool {
        hardwareIsFresh
            && hardwarePacket?.capabilities.contains(.aecReferenceInput) == true
            && hardwarePacket?.validity.contains(.aecReferenceState) == true
            && hardwarePacket?.flags.contains(.aecReferenceFresh) == true
    }

    private var aecReferenceText: String {
        if aecReferenceClosed {
            return model.aecReference.nonSilentPackets > 0
                ? "闭环已形成；Mac 有声播放参考已送回 XVF"
                : "闭环已形成；当前播放参考为静音"
        }
        if let failure = model.aecReference.failure {
            return "播放参考未启动：\(failure)"
        }
        if model.aecReference.captureRunning,
           model.aecReference.packetsSent > 0 {
            return "Mac 正在发送播放参考；等待 XIAO 固件确认"
        }
        return "播放参考待启动"
    }

    private var aecReferenceCardDetail: String {
        if aecReferenceClosed { return "闭环已形成" }
        if model.aecReference.failure != nil { return "播放参考未启动" }
        if model.aecReference.captureRunning { return "参考发送中 · 等待板端" }
        return "播放参考待启动"
    }

    private var aecReferenceTint: Color {
        aecReferenceClosed
            ? .green
            : (model.aecReference.captureRunning ? .blue : .orange)
    }

    private var hardwareSpeechReadbackFresh: Bool {
        hardwareIsFresh
            && hardwarePacket?.validity.contains(.speechState) == true
    }

    private var hardwareDoAReadbackFresh: Bool {
        hardwareIsFresh
            && hardwarePacket?.validity.contains(.fourBeamDoA) == true
    }

    private var hardwareEnergyReadbackFresh: Bool {
        hardwareIsFresh
            && hardwarePacket?.validity.contains(
                .fourBeamSpeechEnergy
            ) == true
    }

    private var hardwareSpeechTitle: String {
        switch hardwarePacket?.speechMethod {
        case .dedicatedXVFVAD:
            "硬件 VAD"
        case .autoBeamSpeechEnergyHysteresis:
            "语音活动（波束能量推断）"
        case .processedDoAPresence:
            "语音活动（DoA 推断）"
        case .some(XVFHardwareSpeechMethod.none), nil:
            "语音活动"
        }
    }

    private var hardwareSpeechText: String {
        guard hardwareSpeechReadbackFresh else {
            return switch model.hardwareFreshness {
            case .awaiting: "当前未发送"
            case .receiverUnavailable: "状态接收不可用"
            case .stale: "状态数据延迟"
            case .interrupted: "状态数据已中断"
            case .fresh: "当前固件尚未验证"
            }
        }
        return switch model.hardwareSpeechState {
        case .active: "检测到人声"
        case .inactive: "当前无人声"
        case .unknown: "状态未知"
        }
    }

    private var hardwareDoADirectionText: String {
        guard hardwareDoAReadbackFresh else {
            return switch model.hardwareFreshness {
            case .awaiting: "等待设备状态"
            case .receiverUnavailable: "方向接收不可用"
            case .stale, .interrupted: "方向遥测暂停"
            case .fresh: "方向未读回"
            }
        }
        if let direction = model.hardwareDoAPresentation {
            return direction.approximateClockText
        }
        return "等待有效方向"
    }

    private var hardwareDoADetailText: String {
        guard hardwareDoAReadbackFresh,
              let direction = model.hardwareDoAPresentation else {
            return "状态通道独立 · 收音不受影响"
        }
        return "\(direction.boardAzimuthText) · Mac 实时读回"
    }

    private var hardwareDoATechnicalText: String {
        guard hardwareDoAReadbackFresh else {
            return hardwareIsFresh ? "方向未读回" : "—"
        }
        return model.hardwareDoAPresentation?.technicalText
            ?? "暂无有效方向"
    }

    private var hardwareEnergyText: String {
        guard hardwareEnergyReadbackFresh,
              let energy = hardwarePacket?.autoSelectedSpeechEnergy else {
            return hardwareIsFresh ? "能量未读回" : "—"
        }
        return "\(energy)"
    }

    private var hardwareFirmwareText: String {
        hardwarePacket?.firmwareVersionText ?? "未读取"
    }

    private var hardwareFreshnessText: String {
        let ageText = model.hardwareTelemetryAgeMilliseconds.map(
            formatTelemetryAge
        )
        return switch model.hardwareFreshness {
        case .fresh:
            ageText.map { "实时 · \($0)" } ?? "实时"
        case .stale:
            ageText.map { "状态延迟 · \($0)" } ?? "状态延迟"
        case .interrupted:
            ageText.map { "状态中断 · \($0)" } ?? "状态中断"
        case .awaiting:
            "当前未发送"
        case .receiverUnavailable:
            "状态接收不可用"
        }
    }

    private var hardwareFreshnessSymbol: String {
        switch model.hardwareFreshness {
        case .fresh: "antenna.radiowaves.left.and.right"
        case .stale: "clock"
        case .interrupted, .receiverUnavailable:
            "antenna.radiowaves.left.and.right.slash"
        case .awaiting: "ellipsis.circle"
        }
    }

    private var hardwareFreshnessColor: Color {
        switch model.hardwareFreshness {
        case .fresh: .green
        case .stale, .receiverUnavailable: .orange
        case .awaiting, .interrupted: .secondary
        }
    }

    private var hardwareI2CText: String {
        guard let packet = hardwarePacket else { return "未读取" }
        var components: [String] = []
        if packet.validity.contains(.xmosStatus) {
            components.append(
                packet.lastXMOSStatus == 0
                    ? "XMOS 状态 0（成功）"
                    : "XMOS 状态 \(packet.lastXMOSStatus)"
            )
        }
        if packet.validity.contains(.i2cCounters) {
            components.append(
                "I²C \(packet.i2cTransactions) 次 / "
                    + "\(packet.i2cFailures) 失败"
            )
        }
        return components.isEmpty ? "未读取" : components.joined(separator: "；")
    }

    private var hardwareCapabilitiesText: String {
        guard let capabilities = hardwarePacket?.capabilities else {
            return "尚未收到能力声明"
        }
        var values: [String] = []
        if capabilities.contains(.firmwareVersion) {
            values.append("固件版本")
        }
        if capabilities.contains(.fourBeamDoA) {
            values.append("四波束 DoA")
        }
        if capabilities.contains(.fourBeamSpeechEnergy) {
            values.append("四波束能量")
        }
        if capabilities.contains(.dedicatedVADBoolean) {
            values.append("XVF VAD")
        }
        if capabilities.contains(.energyDerivedVAD) {
            values.append("能量 VAD")
        }
        if capabilities.contains(.processedDoAPresence) {
            values.append("处理后 DoA 语音判定")
        }
        if capabilities.contains(.aecReferenceInput) {
            values.append("AEC 播放参考")
        }
        if capabilities.contains(.muteReadback) {
            values.append("硬件静音")
        }
        if capabilities.contains(.configuredFeatureReadback) {
            values.append("处理配置")
        }
        if capabilities.contains(.i2cDiagnostics) {
            values.append("I²C 诊断")
        }
        return values.isEmpty ? "未声明" : values.joined(separator: " · ")
    }

    private var hardwareConfiguredFeaturesText: String {
        guard let packet = hardwarePacket,
              packet.validity.contains(.configuredFeatures) else {
            return "未读取"
        }
        let features = packet.configuredFeatures
        var values: [String] = []
        if features.contains(.aec) { values.append("AEC") }
        if features.contains(.agc) { values.append("AGC") }
        if features.contains(.doa) { values.append("DoA") }
        if features.contains(.beamforming) { values.append("Beamforming") }
        if features.contains(.vad) { values.append("VAD") }
        if features.contains(.noiseSuppression) { values.append("降噪") }
        if features.contains(.dereverberation) { values.append("去混响") }
        return values.isEmpty ? "读回为空" : values.joined(separator: " · ")
    }

    private var hardwareReceiverCountersText: String {
        let telemetry = model.hardwareTelemetry
        return [
            "无效 \(telemetry.invalidDatagrams)",
            "非预期来源 \(telemetry.unexpectedSenders)",
            "身份不符 \(telemetry.identityMismatches)",
            "重复 \(telemetry.duplicateDatagrams)",
            "乱序 \(telemetry.reorderedDatagrams)",
            "缺口 \(telemetry.sequenceGaps)",
        ].joined(separator: " · ")
    }

    private func formatTelemetryAge(_ milliseconds: Int) -> String {
        if milliseconds < 1_000 {
            return "\(milliseconds) ms"
        }
        return String(format: "%.1f s", Double(milliseconds) / 1_000)
    }

    private func routeStage(
        _ title: String,
        detail: String,
        indicator: Color
    ) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(indicator)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func hardwareLiveMetric(
        title: String,
        value: String,
        detail: String,
        systemImage: String,
        verified: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(verified ? Color.green : Color.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Circle()
                        .fill(verified ? Color.green : Color.secondary)
                        .frame(width: 5, height: 5)
                        .accessibilityLabel(
                            verified ? "已读回验证" : "未读取"
                        )
                }
                Text(value)
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(0.65),
            in: RoundedRectangle(cornerRadius: 9)
        )
    }

    private func hardwareCapabilityChip(
        _ title: String,
        detail: String,
        systemImage: String,
        tint: Color = .blue
    ) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 17, height: 17)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            tint.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(tint.opacity(0.16), lineWidth: 1)
        }
    }

    private func levelView(
        title: String,
        level: Double?,
        unavailableText: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let unavailableText {
                Label(unavailableText, systemImage: "eye.slash")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(height: 16)
            } else {
                HStack(spacing: 8) {
                    ProgressView(value: normalizedLevel(level))
                        .frame(width: 105)
                    Text(level.map { String(format: "%.1f dBFS", $0) } ?? "—")
                        .font(.caption.monospacedDigit())
                }
            }
        }
    }

    private func normalizedLevel(_ dBFS: Double?) -> Double {
        guard let dBFS else { return 0 }
        return min(max((dBFS + 70) / 70, 0), 1)
    }

    private func levelText(_ level: XVFSignalLevel?) -> String {
        guard let level else { return "—" }
        return String(format: "%.1f dBFS", level.rmsDBFS)
    }

    private func metricRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .lineLimit(1)
                .textSelection(.enabled)
        }
        .font(.caption)
    }
}

private extension JSONEncoder {
    static var pretty: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}
