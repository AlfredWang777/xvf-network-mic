import Foundation
import XVFNetworkClientKit

struct XVFBridgeOptions {
    var listDevices = false
    var bindAddress = "0.0.0.0"
    var port: UInt16 = 12_345
    var senderAddress: String?
    var deviceID: UInt64?
    var outputDevice = XVFAudioDevices.loopbackDeviceUID
    var jitterMilliseconds = 160
    var metricsInterval: TimeInterval = 5
    var duration: TimeInterval?
    var dryRun = false

    static func parse(_ arguments: [String]) throws -> Self {
        var options = Self()
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            func value() throws -> String {
                guard index + 1 < arguments.count else {
                    throw XVFBridgeOptionError.missingValue(argument)
                }
                index += 1
                return arguments[index]
            }
            switch argument {
            case "--help", "-h":
                throw XVFBridgeOptionError.helpRequested
            case "--list-devices":
                options.listDevices = true
            case "--bind":
                options.bindAddress = try value()
            case "--port":
                let raw = try value()
                guard let parsed = UInt16(raw), parsed > 0 else {
                    throw XVFBridgeOptionError.invalidValue(argument, raw)
                }
                options.port = parsed
            case "--sender":
                options.senderAddress = try value()
            case "--device-id":
                let raw = try value()
                    .replacingOccurrences(of: ":", with: "")
                    .lowercased()
                guard let parsed = UInt64(raw, radix: 16),
                      parsed <= 0x0000_FFFF_FFFF_FFFF else {
                    throw XVFBridgeOptionError.invalidValue(argument, raw)
                }
                options.deviceID = parsed
            case "--output-device":
                options.outputDevice = try value()
            case "--jitter-ms":
                let raw = try value()
                guard let parsed = Int(raw),
                      (80...500).contains(parsed),
                      parsed.isMultiple(of: 20) else {
                    throw XVFBridgeOptionError.invalidValue(argument, raw)
                }
                options.jitterMilliseconds = parsed
            case "--metrics-interval":
                let raw = try value()
                guard let parsed = TimeInterval(raw), parsed >= 1 else {
                    throw XVFBridgeOptionError.invalidValue(argument, raw)
                }
                options.metricsInterval = parsed
            case "--duration":
                let raw = try value()
                guard let parsed = TimeInterval(raw), parsed > 0 else {
                    throw XVFBridgeOptionError.invalidValue(argument, raw)
                }
                options.duration = parsed
            case "--dry-run":
                options.dryRun = true
            default:
                throw XVFBridgeOptionError.unknownOption(argument)
            }
            index += 1
        }
        return options
    }

    static let usage = """
    XVFNetworkBridge

      --list-devices
      --bind <local IPv4>             默认 0.0.0.0
      --port <1...65535>              默认 12345
      --sender <ESP IPv4>             可选发送端白名单
      --device-id <12 hex digits>     可选设备白名单
      --output-device <Core Audio UID> 默认 XVF 网络麦克风 Loopback UID
      --jitter-ms <80...500, 20倍数>  默认 160（本机 10 分钟实测）
      --metrics-interval <seconds>    默认 5
      --duration <seconds>            可选限时运行
      --dry-run                       不打开 Core Audio，模拟 48 kHz 消费
    """
}

enum XVFBridgeOptionError: Error, LocalizedError {
    case helpRequested
    case missingValue(String)
    case invalidValue(String, String)
    case unknownOption(String)

    var errorDescription: String? {
        switch self {
        case .helpRequested:
            Self.helpText
        case let .missingValue(option):
            "\(option) 缺少参数\n\(Self.helpText)"
        case let .invalidValue(option, value):
            "\(option) 参数无效：\(value)\n\(Self.helpText)"
        case let .unknownOption(option):
            "未知参数：\(option)\n\(Self.helpText)"
        }
    }

    private static let helpText = XVFBridgeOptions.usage
}
