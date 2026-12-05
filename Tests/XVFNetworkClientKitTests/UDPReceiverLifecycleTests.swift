import Darwin
import Foundation
import Testing
@testable import XVFNetworkClientKit

@Suite("XVF UDP receiver lifecycle")
struct UDPReceiverLifecycleTests {
    @Test("stop is bounded and suppresses new handlers under sustained traffic")
    func stopIsBoundedUnderSustainedTraffic() throws {
        let callbackEntered = DispatchSemaphore(value: 0)
        let releaseCallback = DispatchSemaphore(value: 0)
        let state = ReceiverCallbackState()
        let receiver = try XVFUDPReceiver(
            bindAddress: "127.0.0.1",
            port: 0
        ) { _, _ in
            let count = state.recordCallback()
            if count == 1 {
                callbackEntered.signal()
                releaseCallback.wait()
            }
        }
        let flooder = try UDPFlooder(port: receiver.boundPort)
        defer {
            releaseCallback.signal()
            flooder.stop()
            receiver.stop()
        }

        receiver.start()
        flooder.start()
        let entered = callbackEntered.wait(timeout: .now() + .seconds(1))
        #expect(entered == .success)
        guard entered == .success else { return }

        let startedAt = ProcessInfo.processInfo.systemUptime
        let stopResult = receiver.stop()
        let stopDuration = ProcessInfo.processInfo.systemUptime - startedAt
        #expect(stopResult == .timedOut)
        #expect(stopDuration < 0.75)

        let callbacksAtStop = state.callbackCount
        #expect(state.callbackCount == callbacksAtStop)
        #expect(callbacksAtStop == 1)

        releaseCallback.signal()
        #expect(receiver.stop(timeout: 1) == .quiesced)
        #expect(state.callbackCount == callbacksAtStop)

        flooder.stop()
        let replacement = try XVFUDPReceiver(
            bindAddress: "127.0.0.1",
            port: receiver.boundPort
        ) { _, _ in }
        replacement.start()
        replacement.stop()
    }

}

private final class ReceiverCallbackState: @unchecked Sendable {
    private let lock = NSLock()
    private var callbacks = 0

    var callbackCount: Int {
        lock.withLock { callbacks }
    }

    func recordCallback() -> Int {
        lock.withLock {
            callbacks += 1
            return callbacks
        }
    }
}

private final class UDPFlooder: @unchecked Sendable {
    private let port: UInt16
    private let descriptor: Int32
    private let queue = DispatchQueue(
        label: "com.voicemem0.tests.udp-flooder",
        qos: .userInitiated
    )
    private let group = DispatchGroup()
    private let lock = NSLock()
    private var running = false
    private var started = false

    init(port: UInt16) throws {
        let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else {
            throw POSIXError(.ENOTSOCK)
        }
        self.port = port
        self.descriptor = descriptor
    }

    func start() {
        lock.lock()
        guard !started else {
            lock.unlock()
            return
        }
        started = true
        running = true
        lock.unlock()

        group.enter()
        queue.async { [self] in
            defer { group.leave() }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
            let payload = [UInt8](repeating: 0x5a, count: 64)

            while isRunning {
                payload.withUnsafeBytes { bytes in
                    withUnsafePointer(to: &address) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            _ = sendto(
                                descriptor,
                                bytes.baseAddress,
                                bytes.count,
                                0,
                                $0,
                                socklen_t(MemoryLayout<sockaddr_in>.size)
                            )
                        }
                    }
                }
                usleep(100)
            }
        }
    }

    func stop() {
        lock.lock()
        let shouldWait = started && running
        running = false
        lock.unlock()
        guard shouldWait else { return }
        group.wait()
        close(descriptor)
    }

    private var isRunning: Bool {
        lock.withLock { running }
    }
}

private extension NSLock {
    func withLock<T>(_ operation: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try operation()
    }
}
