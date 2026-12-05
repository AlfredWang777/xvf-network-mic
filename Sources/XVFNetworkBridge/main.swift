import Darwin
import Foundation
import XVFNetworkBridgeCore
import XVFNetworkClientKit

private final class JSONPrinter: @unchecked Sendable {
    private let lock = NSLock()

    func print<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        guard let text = String(data: data, encoding: .utf8) else { return }
        lock.lock()
        Swift.print(text)
        fflush(stdout)
        lock.unlock()
    }
}

private func run() throws {
    let printer = JSONPrinter()
    let options: XVFBridgeOptions
    do {
        options = try XVFBridgeOptions.parse(
            Array(CommandLine.arguments.dropFirst())
        )
    } catch XVFBridgeOptionError.helpRequested {
        print(XVFBridgeOptions.usage)
        return
    }

    if options.listDevices {
        try printer.print(XVFAudioDevices.availableOutputs())
        return
    }

    let defaultsBefore = try XVFAudioDevices.defaultOutputUIDs()
    let outputDevice: XVFOutputDevice?
    if options.dryRun {
        outputDevice = nil
    } else {
        outputDevice = try XVFAudioDevices.resolveOutput(
            query: options.outputDevice
        )
    }
    let service = XVFNetworkClientService(
        configuration: XVFNetworkClientConfiguration(
            bindAddress: options.bindAddress,
            port: options.port,
            senderAddress: options.senderAddress,
            deviceID: options.deviceID,
            outputDeviceUID: outputDevice?.uid ?? options.outputDevice,
            jitterMilliseconds: options.jitterMilliseconds,
            metricsInterval: options.metricsInterval,
            dryRun: options.dryRun,
        )
    )

    let startup: [String: String] = [
        "bind": "\(options.bindAddress):\(options.port)",
        "mode": options.dryRun ? "dry-run" : "virtual-microphone",
        "output_device": outputDevice?.name ?? "simulated-48k",
        "output_uid": outputDevice?.uid ?? "none",
        "output_sample_rate": String(
            format: "%.0f",
            outputDevice?.sampleRate ?? 48_000
        ),
        "default_output_before": defaultsBefore.output,
        "default_system_output_before": defaultsBefore.system,
    ]
    let completion = DispatchSemaphore(value: 0)
    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    signal(SIGHUP, SIG_IGN)
    signal(SIGUSR1, SIG_IGN)
    let signalQueue = DispatchQueue(
        label: "com.voicemem0.xvf-network-bridge.signal"
    )
    let interrupt = DispatchSource.makeSignalSource(
        signal: SIGINT,
        queue: signalQueue
    )
    interrupt.setEventHandler { completion.signal() }
    interrupt.resume()
    let terminate = DispatchSource.makeSignalSource(
        signal: SIGTERM,
        queue: signalQueue
    )
    terminate.setEventHandler { completion.signal() }
    terminate.resume()
    let hangup = DispatchSource.makeSignalSource(
        signal: SIGHUP,
        queue: signalQueue
    )
    hangup.setEventHandler { completion.signal() }
    hangup.resume()
    let metricsRequest = DispatchSource.makeSignalSource(
        signal: SIGUSR1,
        queue: signalQueue
    )
    metricsRequest.setEventHandler {
        if let metrics = service.finalBridgeMetrics() {
            try? printer.print(metrics)
        }
    }
    metricsRequest.resume()
    try service.start()
    // Startup JSON doubles as the harness readiness boundary: the receiver is
    // bound and all control signal sources are active before it is emitted.
    try printer.print(startup)
    if let duration = options.duration {
        DispatchQueue.global().asyncAfter(deadline: .now() + duration) {
            completion.signal()
        }
    }

    completion.wait()
    metricsRequest.cancel()
    hangup.cancel()
    terminate.cancel()
    interrupt.cancel()
    let finalMetrics = service.finalBridgeMetrics()
    let failure = service.failureDescription()
    service.stop()
    let defaultsAfter = try XVFAudioDevices.defaultOutputUIDs()
    guard defaultsBefore == defaultsAfter else {
        throw XVFAudioDeviceError.cannotReadProperty(
            "Bridge 运行期间系统默认输出发生变化"
        )
    }
    if let failure {
        throw XVFAudioDeviceError.cannotReadProperty(failure)
    }
    if let finalMetrics {
        try printer.print(finalMetrics)
    }
}

do {
    try run()
} catch {
    fputs("XVFNetworkBridge: \(error.localizedDescription)\n", stderr)
    exit(EXIT_FAILURE)
}
