import Darwin
import Foundation

enum XVFUDPReceiverError: Error, LocalizedError {
    case cannotCreateSocket(Int32)
    case invalidBindAddress(String)
    case cannotBind(String, UInt16, Int32)

    var errorDescription: String? {
        switch self {
        case let .cannotCreateSocket(code):
            "无法创建 UDP socket，errno=\(code)"
        case let .invalidBindAddress(address):
            "无效的绑定地址：\(address)"
        case let .cannotBind(address, port, code):
            "无法绑定 \(address):\(port)，errno=\(code)"
        }
    }
}

/// Only `quiesced` guarantees that no previously-authorized handler remains.
enum XVFUDPReceiverStopResult: Sendable, Equatable {
    case quiesced
    case timedOut
    case deferredFromHandler
}

final class XVFUDPReceiver: @unchecked Sendable {
    typealias Handler = @Sendable (Data, String) -> Void

    static let defaultStopTimeout: TimeInterval = 0.25

    private let fileDescriptor: Int32
    let boundPort: UInt16
    private let queue = DispatchQueue(
        label: "com.voicemem0.xvf-network-bridge.udp",
        qos: .userInteractive
    )
    private let queueKey = DispatchSpecificKey<Void>()
    private let handler: Handler
    private let stateLock = NSLock()
    private var source: DispatchSourceRead?
    private var generation: UInt64 = 0
    private var isStopped = false
    private var hasStarted = false
    private let cancellationGroup = DispatchGroup()

    init(
        bindAddress: String,
        port: UInt16,
        handler: @escaping Handler
    ) throws {
        let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else {
            throw XVFUDPReceiverError.cannotCreateSocket(errno)
        }
        fileDescriptor = descriptor
        self.handler = handler

        var reuse: Int32 = 1
        _ = setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_REUSEADDR,
            &reuse,
            socklen_t(MemoryLayout<Int32>.size)
        )
        let flags = fcntl(descriptor, F_GETFL)
        _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, bindAddress, &address.sin_addr) == 1 else {
            close(descriptor)
            throw XVFUDPReceiverError.invalidBindAddress(bindAddress)
        }
        let status = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(
                    descriptor,
                    $0,
                    socklen_t(MemoryLayout<sockaddr_in>.size)
                )
            }
        }
        guard status == 0 else {
            let code = errno
            close(descriptor)
            throw XVFUDPReceiverError.cannotBind(bindAddress, port, code)
        }
        var boundAddress = sockaddr_in()
        var boundAddressLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameStatus = withUnsafeMutablePointer(to: &boundAddress) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &boundAddressLength)
            }
        }
        guard nameStatus == 0 else {
            let code = errno
            close(descriptor)
            throw XVFUDPReceiverError.cannotBind(bindAddress, port, code)
        }
        boundPort = UInt16(bigEndian: boundAddress.sin_port)
        queue.setSpecific(key: queueKey, value: ())
    }

    func start() {
        stateLock.lock()
        guard source == nil, !isStopped else {
            stateLock.unlock()
            return
        }
        generation &+= 1
        hasStarted = true
        let activeGeneration = generation
        cancellationGroup.enter()
        let readSource = DispatchSource.makeReadSource(
            fileDescriptor: fileDescriptor,
            queue: queue
        )
        readSource.setEventHandler { [weak self] in
            self?.receiveAvailable(generation: activeGeneration)
        }
        let cancellationGroup = cancellationGroup
        readSource.setCancelHandler { [fileDescriptor] in
            // recvfrom and cancellation are serialized on `queue`; closing
            // here prevents descriptor reuse while a read event still owns it.
            close(fileDescriptor)
            cancellationGroup.leave()
        }
        source = readSource
        readSource.resume()
        stateLock.unlock()
    }

    @discardableResult
    func stop() -> XVFUDPReceiverStopResult {
        stop(timeout: Self.defaultStopTimeout)
    }

    /// Prevents new handler calls immediately, then waits at most `timeout`
    /// for an already-running handler. A timed-out handler may still finish,
    /// but the generation guard prevents another handler from starting.
    @discardableResult
    func stop(timeout: TimeInterval) -> XVFUDPReceiverStopResult {
        stateLock.lock()
        guard !isStopped else {
            let waitForCancellation = hasStarted
            stateLock.unlock()
            guard waitForCancellation else { return .quiesced }
            guard DispatchQueue.getSpecific(key: queueKey) == nil else {
                return .deferredFromHandler
            }
            return waitForCancellationCompletion(timeout: timeout)
        }
        isStopped = true
        generation &+= 1
        guard let currentSource = source else {
            stateLock.unlock()
            close(fileDescriptor)
            return .quiesced
        }
        source = nil
        stateLock.unlock()

        currentSource.cancel()
        guard DispatchQueue.getSpecific(key: queueKey) == nil else {
            return .deferredFromHandler
        }
        return waitForCancellationCompletion(timeout: timeout)
    }

    deinit {
        stateLock.lock()
        guard !isStopped else {
            stateLock.unlock()
            return
        }
        isStopped = true
        generation &+= 1
        let currentSource = source
        source = nil
        stateLock.unlock()

        if let currentSource {
            currentSource.cancel()
        } else {
            close(fileDescriptor)
        }
    }

    private func receiveAvailable(generation: UInt64) {
        var storage = [UInt8](repeating: 0, count: 2_048)
        while isActive(generation: generation) {
            var sender = sockaddr_in()
            var senderLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = storage.withUnsafeMutableBytes { bytes in
                withUnsafeMutablePointer(to: &sender) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(
                            fileDescriptor,
                            bytes.baseAddress,
                            bytes.count,
                            0,
                            $0,
                            &senderLength
                        )
                    }
                }
            }
            if count < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                }
                return
            }
            if count == 0 {
                return
            }
            guard isActive(generation: generation) else { return }
            var addressBuffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var senderAddress = sender.sin_addr
            let text = inet_ntop(
                AF_INET,
                &senderAddress,
                &addressBuffer,
                socklen_t(INET_ADDRSTRLEN)
            )
            let senderText = text.map { String(cString: $0) } ?? "unknown"
            // This final generation check makes pending read events
            // cancellable. If the handler itself blocks, stop reports a
            // timeout instead of closing the descriptor under recvfrom.
            guard isActive(generation: generation) else { return }
            handler(Data(storage.prefix(count)), senderText)
        }
    }

    private func waitForCancellationCompletion(
        timeout: TimeInterval
    ) -> XVFUDPReceiverStopResult {
        let boundedTimeout = max(0, timeout)
        let result = cancellationGroup.wait(
            timeout: .now() + boundedTimeout
        )
        return result == .success ? .quiesced : .timedOut
    }

    private func isActive(generation: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return !isStopped && self.generation == generation
    }
}
