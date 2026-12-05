import Darwin
import Foundation

enum XVFCodexDiagnosticResult: Sendable, Equatable {
    case success(String)
    case failure(XVFCodexDiagnosticFailure)
}

struct XVFCodexDiagnosticFailure: Error, Sendable, Equatable {
    enum Code: String, Sendable {
        case alreadyRunning
        case invalidPayload
        case codexNotFound
        case isolatedWorkspaceUnavailable
        case launchFailed
        case inputWriteFailed
        case timedOut
        case cancelled
        case authenticationRequired
        case networkUnavailable
        case rateLimited
        case incompatibleCLI
        case commandFailed
        case emptyResponse
    }

    let code: Code
    let message: String
    let exitCode: Int32?

    init(
        _ code: Code,
        message: String,
        exitCode: Int32? = nil
    ) {
        self.code = code
        self.message = message
        self.exitCode = exitCode
    }
}

/// Runs one isolated, read-only Codex diagnosis at a time.
///
/// The caller is responsible for constructing a redacted JSON object. The
/// runner does not pass the repository path, user rules, user configuration,
/// API-key environment variables, or diagnostic input as a command argument.
actor XVFCodexDiagnosticRunner {
    private static let defaultTimeout: TimeInterval = 120
    private static let defaultMaximumInputBytes = 512 * 1_024
    private static let defaultMaximumOutputBytes = 256 * 1_024

    private static let prompt = """
    你是 XVF 麦克风桥 App 的只读故障诊断助手。唯一允许使用的证据是本请求 \
    <stdin> 区块中的脱敏 JSON。

    严格遵守：
    1. 不调用任何工具，不执行命令，不读取文件或目录，不使用网页搜索、连接器或\
    其他外部数据源，不修改任何内容。
    2. 不猜测 JSON 没有提供的状态；证据不足时明确说明。
    3. 不复述不必要的地址、设备标识或其他隐私字段，不输出任何密钥或凭据。
    4. 只用简洁中文回答，依次给出“诊断结论”“关键证据”“建议操作”。
    5. 建议必须安全、可逆；不要声称已经执行了任何操作。
    """

    private var activeCancellation: XVFCodexDiagnosticCancellation?
    private let executableURLOverride: URL?
    private let timeout: TimeInterval
    private let maximumInputBytes: Int
    private let maximumOutputBytes: Int
    private let temporaryDirectoryURL: URL

    init() {
        executableURLOverride = nil
        timeout = Self.defaultTimeout
        maximumInputBytes = Self.defaultMaximumInputBytes
        maximumOutputBytes = Self.defaultMaximumOutputBytes
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
    }

    init(
        testingExecutableURL: URL,
        timeout: TimeInterval,
        temporaryDirectoryURL: URL
    ) {
        executableURLOverride = testingExecutableURL
        self.timeout = max(0.05, min(timeout, Self.defaultTimeout))
        maximumInputBytes = Self.defaultMaximumInputBytes
        maximumOutputBytes = Self.defaultMaximumOutputBytes
        self.temporaryDirectoryURL = temporaryDirectoryURL
    }

    func run(redactedJSON: Data) async -> XVFCodexDiagnosticResult {
        guard activeCancellation == nil else {
            return .failure(
                .init(
                    .alreadyRunning,
                    message: "已有一次诊断正在运行，请等待完成或先取消。"
                )
            )
        }
        guard Self.isValidDiagnosticJSON(
            redactedJSON,
            maximumBytes: maximumInputBytes
        ) else {
            return .failure(
                .init(
                    .invalidPayload,
                    message: "诊断数据不是有效的脱敏 JSON，未启动 Codex。"
                )
            )
        }
        guard let executableURL =
            executableURLOverride ?? Self.resolveCodexExecutable() else {
            return .failure(
                .init(
                    .codexNotFound,
                    message: "没有找到 Codex CLI，请先确认 Codex 已安装。"
                )
            )
        }

        let cancellation = XVFCodexDiagnosticCancellation()
        activeCancellation = cancellation
        let executionTimeout = timeout
        let executionMaximumOutputBytes = maximumOutputBytes
        let executionTemporaryDirectoryURL = temporaryDirectoryURL
        defer {
            if activeCancellation === cancellation {
                activeCancellation = nil
            }
        }

        return await withTaskCancellationHandler {
            await Task.detached(priority: .utility) {
                Self.execute(
                    executableURL: executableURL,
                    redactedJSON: redactedJSON,
                    cancellation: cancellation,
                    timeout: executionTimeout,
                    maximumOutputBytes: executionMaximumOutputBytes,
                    temporaryDirectoryURL: executionTemporaryDirectoryURL
                )
            }.value
        } onCancel: {
            cancellation.cancel()
        }
    }

    func cancel() {
        activeCancellation?.cancel()
    }

    private nonisolated static func execute(
        executableURL: URL,
        redactedJSON: Data,
        cancellation: XVFCodexDiagnosticCancellation,
        timeout: TimeInterval,
        maximumOutputBytes: Int,
        temporaryDirectoryURL: URL
    ) -> XVFCodexDiagnosticResult {
        let fileManager = FileManager.default
        let workspaceURL = temporaryDirectoryURL.appendingPathComponent(
            "xvf-codex-diagnostic-\(UUID().uuidString)",
            isDirectory: true
        )

        do {
            try fileManager.createDirectory(
                at: workspaceURL,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: NSNumber(value: 0o700)]
            )
        } catch {
            return .failure(
                .init(
                    .isolatedWorkspaceUnavailable,
                    message: "无法建立隔离的诊断空间，未启动 Codex。"
                )
            )
        }
        defer {
            try? fileManager.removeItem(at: workspaceURL)
        }

        let process = Process()
        process.executableURL = executableURL
        process.currentDirectoryURL = workspaceURL
        process.arguments = [
            "--ask-for-approval", "never",
            "exec",
            "--ephemeral",
            "--sandbox", "read-only",
            "--ignore-user-config",
            "--ignore-rules",
            "-c", "web_search=disabled",
            "-c", "features.apps=false",
            "--color", "never",
            "--skip-git-repo-check",
            "-C", workspaceURL.path,
            prompt,
        ]
        process.environment = allowlistedEnvironment()

        let inputPipe = Pipe()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        guard let inputWriter = XVFCodexDiagnosticInputWriter(
            handle: inputPipe.fileHandleForWriting,
            data: redactedJSON
        ) else {
            return .failure(
                .init(
                    .inputWriteFailed,
                    message: "无法建立有界诊断输入通道，未启动 Codex。"
                )
            )
        }
        defer {
            inputWriter.close()
        }
        let outputBuffer = XVFCodexDiagnosticTailBuffer(
            capacity: maximumOutputBytes
        )
        let errorBuffer = XVFCodexDiagnosticTailBuffer(
            capacity: maximumOutputBytes
        )
        let outputFinished = DispatchSemaphore(value: 0)
        let errorFinished = DispatchSemaphore(value: 0)
        let processFinished = DispatchSemaphore(value: 0)

        installDrain(
            on: outputPipe.fileHandleForReading,
            into: outputBuffer,
            finished: outputFinished
        )
        installDrain(
            on: errorPipe.fileHandleForReading,
            into: errorBuffer,
            finished: errorFinished
        )
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        process.terminationHandler = { _ in
            processFinished.signal()
        }

        if cancellation.isCancelled {
            clearDrainHandlers(outputPipe: outputPipe, errorPipe: errorPipe)
            return .failure(
                .init(.cancelled, message: "诊断已取消。")
            )
        }

        let deadline: DispatchTime
        do {
            try process.run()
            deadline = DispatchTime.now() + timeout
            cancellation.attach(process)
        } catch {
            clearDrainHandlers(outputPipe: outputPipe, errorPipe: errorPipe)
            return .failure(
                .init(
                    .launchFailed,
                    message: "Codex CLI 启动失败，请确认安装状态后重试。"
                )
            )
        }

        try? inputPipe.fileHandleForReading.close()
        try? outputPipe.fileHandleForWriting.close()
        try? errorPipe.fileHandleForWriting.close()

        var timedOut = false
        var cancelled = false
        var inputWriteFailed = false
        while true {
            if cancellation.isCancelled {
                cancelled = true
                inputWriter.close()
                terminate(process, processFinished: processFinished)
                break
            }
            if DispatchTime.now() >= deadline {
                timedOut = true
                inputWriter.close()
                terminate(process, processFinished: processFinished)
                break
            }

            switch inputWriter.writeAvailable() {
            case .complete:
                inputWriter.close()
            case .wouldBlock:
                break
            case .failed:
                inputWriteFailed = true
                inputWriter.close()
                terminate(process, processFinished: processFinished)
                break
            }
            if inputWriteFailed {
                break
            }

            if processFinished.wait(
                timeout: .now() + .milliseconds(20)
            ) == .success {
                break
            }
        }
        inputWriter.close()
        cancellation.detach(process)

        finishDrains(
            outputPipe: outputPipe,
            errorPipe: errorPipe,
            outputFinished: outputFinished,
            errorFinished: errorFinished
        )

        if cancelled || cancellation.isCancelled {
            return .failure(
                .init(.cancelled, message: "诊断已取消。")
            )
        }
        if timedOut {
            return .failure(
                .init(
                    .timedOut,
                    message: timeoutMessage(timeout)
                )
            )
        }
        if inputWriteFailed {
            return .failure(
                .init(
                    .inputWriteFailed,
                    message: "无法把脱敏诊断数据交给 Codex，诊断已停止。"
                )
            )
        }

        let terminationStatus = process.terminationStatus
        if terminationStatus != 0 {
            return .failure(
                classifyFailure(
                    standardError: errorBuffer.data,
                    exitCode: terminationStatus
                )
            )
        }

        let response = String(
            decoding: outputBuffer.data,
            as: UTF8.self
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !response.isEmpty else {
            return .failure(
                .init(
                    .emptyResponse,
                    message: "Codex 已结束，但没有返回可显示的诊断结果。"
                )
            )
        }
        return .success(response)
    }

    private nonisolated static func isValidDiagnosticJSON(
        _ data: Data,
        maximumBytes: Int
    ) -> Bool {
        guard !data.isEmpty, data.count <= maximumBytes else {
            return false
        }
        guard let value = try? JSONSerialization.jsonObject(with: data) else {
            return false
        }
        return value is [String: Any] || value is [Any]
    }

    private nonisolated static func resolveCodexExecutable() -> URL? {
        let environment = ProcessInfo.processInfo.environment
        let home = environment["HOME"]
        var candidates = [
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "/usr/bin/codex",
        ]

        if let home, !home.isEmpty {
            candidates.append(contentsOf: [
                "\(home)/.local/bin/codex",
                "\(home)/.codex/bin/codex",
                "\(home)/.npm-global/bin/codex",
                "\(home)/.volta/bin/codex",
                "\(home)/.bun/bin/codex",
            ])
        }
        if let path = environment["PATH"] {
            candidates.append(
                contentsOf: path.split(separator: ":").map {
                    String($0) + "/codex"
                }
            )
        }

        var visited = Set<String>()
        for candidate in candidates where visited.insert(candidate).inserted {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
    }

    private nonisolated static func allowlistedEnvironment()
        -> [String: String] {
        let source = ProcessInfo.processInfo.environment
        let allowedKeys = [
            "HOME",
            "USER",
            "LOGNAME",
            "PATH",
            "TMPDIR",
            "LANG",
            "LC_ALL",
            "LC_CTYPE",
            "TZ",
            "CODEX_HOME",
            "SSL_CERT_FILE",
            "SSL_CERT_DIR",
        ]
        var environment = allowedKeys.reduce(into: [String: String]()) {
            result,
            key in
            if let value = source[key] {
                result[key] = value
            }
        }
        if environment["PATH"] == nil {
            environment["PATH"] =
                "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        }
        environment["NO_COLOR"] = "1"
        return environment
    }

    private nonisolated static func classifyFailure(
        standardError: Data,
        exitCode: Int32
    ) -> XVFCodexDiagnosticFailure {
        // Never return raw stderr: a CLI failure may echo part of stdin.
        let stderr = String(decoding: standardError, as: UTF8.self).lowercased()
        if containsAny(
            stderr,
            [
                "not logged in",
                "authentication",
                "unauthorized",
                "credentials",
                "please login",
                "please log in",
                "401",
            ]
        ) {
            return .init(
                .authenticationRequired,
                message: "Codex 尚未登录或登录状态已失效，请先在终端完成登录。",
                exitCode: exitCode
            )
        }
        if containsAny(
            stderr,
            [
                "rate limit",
                "rate_limit",
                "too many requests",
                "quota",
                "429",
            ]
        ) {
            return .init(
                .rateLimited,
                message: "Codex 服务当前限流，请稍后再试。",
                exitCode: exitCode
            )
        }
        if containsAny(
            stderr,
            [
                "network",
                "connection",
                "failed to send request",
                "dns",
                "timed out",
                "timeout",
            ]
        ) {
            return .init(
                .networkUnavailable,
                message: "Codex 当前无法连接服务，请检查网络后重试。",
                exitCode: exitCode
            )
        }
        if containsAny(
            stderr,
            [
                "unexpected argument",
                "unrecognized option",
                "unknown option",
            ]
        ) {
            return .init(
                .incompatibleCLI,
                message: "本机 Codex CLI 版本不兼容，请升级后重试。",
                exitCode: exitCode
            )
        }
        return .init(
            .commandFailed,
            message: "Codex 诊断未能完成，请确认 Codex 可用后重试。",
            exitCode: exitCode
        )
    }

    private nonisolated static func containsAny(
        _ value: String,
        _ needles: [String]
    ) -> Bool {
        needles.contains { value.contains($0) }
    }

    private nonisolated static func timeoutMessage(
        _ timeout: TimeInterval
    ) -> String {
        let seconds = Int(timeout.rounded(.up))
        return "Codex 诊断超过 \(seconds) 秒，已自动停止。"
    }

    private nonisolated static func installDrain(
        on handle: FileHandle,
        into buffer: XVFCodexDiagnosticTailBuffer,
        finished: DispatchSemaphore
    ) {
        let completion = XVFCodexDiagnosticDrainCompletion(
            finished: finished
        )
        handle.readabilityHandler = { readable in
            let data = readable.availableData
            guard !data.isEmpty else {
                readable.readabilityHandler = nil
                completion.finish()
                return
            }
            buffer.append(data)
        }
    }

    private nonisolated static func terminate(
        _ process: Process,
        processFinished: DispatchSemaphore
    ) {
        if process.isRunning {
            process.terminate()
        }
        if processFinished.wait(timeout: .now() + 2) == .timedOut,
           process.isRunning {
            Darwin.kill(process.processIdentifier, SIGKILL)
            _ = processFinished.wait(timeout: .now() + 2)
        }
    }

    private nonisolated static func finishDrains(
        outputPipe: Pipe,
        errorPipe: Pipe,
        outputFinished: DispatchSemaphore,
        errorFinished: DispatchSemaphore
    ) {
        _ = outputFinished.wait(timeout: .now() + 2)
        _ = errorFinished.wait(timeout: .now() + 2)
        clearDrainHandlers(outputPipe: outputPipe, errorPipe: errorPipe)
    }

    private nonisolated static func clearDrainHandlers(
        outputPipe: Pipe,
        errorPipe: Pipe
    ) {
        outputPipe.fileHandleForReading.readabilityHandler = nil
        errorPipe.fileHandleForReading.readabilityHandler = nil
    }
}

private final class XVFCodexDiagnosticInputWriter: @unchecked Sendable {
    enum WriteResult {
        case complete
        case wouldBlock
        case failed
    }

    private let handle: FileHandle
    private let data: Data
    private let descriptor: Int32
    private var offset = 0
    private var closed = false

    init?(handle: FileHandle, data: Data) {
        self.handle = handle
        self.data = data
        descriptor = handle.fileDescriptor

        let flags = Darwin.fcntl(descriptor, F_GETFL)
        guard flags >= 0,
              Darwin.fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0,
              Darwin.fcntl(descriptor, F_SETNOSIGPIPE, 1) == 0 else {
            try? handle.close()
            return nil
        }
    }

    func writeAvailable() -> WriteResult {
        guard !closed else { return .complete }
        guard offset < data.count else { return .complete }

        let written = data.withUnsafeBytes { bytes -> Int in
            guard let baseAddress = bytes.baseAddress else { return 0 }
            return Darwin.write(
                descriptor,
                baseAddress.advanced(by: offset),
                data.count - offset
            )
        }
        if written > 0 {
            offset += written
            return offset == data.count ? .complete : .wouldBlock
        }
        if written == 0 {
            return .wouldBlock
        }
        if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
            return .wouldBlock
        }
        return .failed
    }

    func close() {
        guard !closed else { return }
        closed = true
        try? handle.close()
    }
}

private final class XVFCodexDiagnosticCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private weak var process: Process?

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func attach(_ process: Process) {
        let shouldTerminate = lock.withLock {
            self.process = process
            return cancelled
        }
        if shouldTerminate, process.isRunning {
            process.terminate()
        }
    }

    func detach(_ process: Process) {
        lock.withLock {
            if self.process === process {
                self.process = nil
            }
        }
    }

    func cancel() {
        let process = lock.withLock {
            cancelled = true
            return self.process
        }
        if let process, process.isRunning {
            process.terminate()
        }
    }
}

private final class XVFCodexDiagnosticDrainCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private let finished: DispatchSemaphore
    private var didFinish = false

    init(finished: DispatchSemaphore) {
        self.finished = finished
    }

    func finish() {
        let shouldSignal = lock.withLock {
            guard !didFinish else { return false }
            didFinish = true
            return true
        }
        if shouldSignal {
            finished.signal()
        }
    }
}

private final class XVFCodexDiagnosticTailBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let capacity: Int
    private var storage = Data()

    init(capacity: Int) {
        self.capacity = max(1_024, min(capacity, 4 * 1_024 * 1_024))
        storage.reserveCapacity(self.capacity)
    }

    func append(_ data: Data) {
        lock.withLock {
            if data.count >= capacity {
                storage = data.suffix(capacity)
                return
            }
            let overflow = storage.count + data.count - capacity
            if overflow > 0 {
                storage.removeFirst(overflow)
            }
            storage.append(data)
        }
    }

    var data: Data {
        lock.withLock { storage }
    }
}
