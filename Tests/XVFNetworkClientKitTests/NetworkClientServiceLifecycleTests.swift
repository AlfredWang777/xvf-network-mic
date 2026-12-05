import Foundation
import Testing
import XVFNetworkBridgeCore
@testable import XVFNetworkClientKit

@Suite("XVF network client service lifecycle")
struct NetworkClientServiceLifecycleTests {
    @Test("snapshot delivery is ordered and bounded for a slow handler")
    func snapshotDeliveryIsBounded() {
        let delivery = XVFSnapshotDelivery()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let delivered = DispatchSemaphore(value: 0)
        let observations = SnapshotObservations()
        delivery.setHandler { snapshot in
            let count = observations.append(snapshot.observedUptime)
            if count == 1 {
                entered.signal()
                release.wait()
            } else {
                delivered.signal()
            }
        }

        delivery.submit(snapshot(at: 1))
        #expect(entered.wait(timeout: .now() + 1) == .success)
        for uptime in 2...100 {
            delivery.submit(snapshot(at: TimeInterval(uptime)))
        }
        release.signal()
        #expect(delivered.wait(timeout: .now() + 1) == .success)
        delivery.setHandler(nil)

        #expect(observations.values == [1, 100])
    }

    @Test("snapshot callback can stop, restart, and replace itself")
    func snapshotCallbackIsReentrant() throws {
        let clock = ManualClock(50)
        let firstRuntime = FakeRuntime(
            health: healthyRuntime(at: 50, callback: 50)
        )
        let restartedRuntime = FakeRuntime(
            health: healthyRuntime(at: 50, callback: 50)
        )
        let factory = FakeDataPlaneFactory([
            dataPlane(
                firstRuntime,
                FakeReceiver(),
                FakeLoopback(health: healthyLoopback(callback: 50))
            ),
            dataPlane(
                restartedRuntime,
                FakeReceiver(),
                FakeLoopback(health: healthyLoopback(callback: 50))
            ),
        ])
        let service = fakeService(clock: clock, factory: factory)
        let callbackFinished = DispatchSemaphore(value: 0)
        let callbackState = ReentrantCallbackState()
        service.setSnapshotHandler { [service] _ in
            guard callbackState.claim() else { return }
            service.stop()
            do {
                try service.start()
            } catch {
                callbackState.record(error)
            }
            service.setSnapshotHandler(nil)
            callbackFinished.signal()
        }
        defer {
            service.setSnapshotHandler(nil)
            service.stop()
        }

        try service.start()
        #expect(callbackFinished.wait(timeout: .now() + 2) == .success)
        #expect(callbackState.failure == nil)
        service.evaluateHealthNow()
        #expect(factory.makeCount == 2)
        #expect(restartedRuntime.startCount == 1)
        #expect(service.snapshot()?.packet.senderAddress == "127.0.0.1")
        #expect(service.snapshot()?.state != .stopped)
    }

    @Test("route-loss service recovery rebuilds and verifies only the graph")
    func routeLossRecoversOutputGraph() throws {
        let clock = ManualClock(80)
        let runtime = FakeRuntime(
            health: degradedRuntime(
                at: 80,
                failure: "安全停止音频：输出设备不再是配置的虚拟麦克风"
            )
        )
        let receiver = FakeReceiver()
        let loopback = FakeLoopback(health: healthyLoopback(callback: 80))
        let factory = FakeDataPlaneFactory([
            dataPlane(runtime, receiver, loopback),
        ])
        let service = fakeService(clock: clock, factory: factory)
        defer { service.stop() }

        try service.start()
        let recovering = try #require(service.snapshot())
        #expect(runtime.rebuildCount == 1)
        #expect(factory.makeCount == 1)
        #expect(receiver.startCount == 1)
        #expect(receiver.stopCount == 0)
        #expect(recovering.recovery.action == .rebuildOutputGraph)
        #expect(recovering.recovery.result == .inProgress)
        #expect(recovering.state == .recovering)

        clock.set(80.1)
        runtime.setHealth(healthyRuntime(at: 80.1, callback: 80.1))
        service.evaluateHealthNow()
        let verified = try #require(service.snapshot())
        #expect(verified.recovery.action == .rebuildOutputGraph)
        #expect(verified.recovery.result == .verified)
        #expect(verified.state == .healthyIdle)
        #expect(factory.makeCount == 1)
        #expect(receiver.stopCount == 0)
    }

    @Test("sample-rate fallback records and verifies a service rebuild")
    func sampleRateFallbackUsesServiceVerification() throws {
        let clock = ManualClock(100)
        let oldRuntime = FakeRuntime(
            health: degradedRuntime(at: 100),
            rebuildOutcome: .sampleRateChanged
        )
        let oldReceiver = FakeReceiver()
        let oldLoopback = FakeLoopback(health: healthyLoopback(callback: 100))
        let replacementRuntime = FakeRuntime(
            health: healthyRuntime(at: 100, callback: nil)
        )
        let replacementReceiver = FakeReceiver()
        let replacementLoopback = FakeLoopback(
            health: XVFLoopbackHealth(
                deviceAvailable: true,
                deviceUID: "virtual.microphone.test",
                probeRunning: false
            )
        )
        let factory = FakeDataPlaneFactory([
            dataPlane(oldRuntime, oldReceiver, oldLoopback),
            dataPlane(
                replacementRuntime,
                replacementReceiver,
                replacementLoopback
            ),
        ])
        let service = fakeService(clock: clock, factory: factory)
        defer { service.stop() }

        try service.start()
        let fallback = try #require(service.snapshot())
        #expect(factory.makeCount == 2)
        #expect(oldRuntime.rebuildCount == 1)
        #expect(oldRuntime.stopCount == 1)
        #expect(oldReceiver.stopCount == 1)
        #expect(fallback.recovery.action == .rebuildClientService)
        #expect(fallback.recovery.result == .inProgress)
        #expect(fallback.state == .recovering)

        clock.set(100.1)
        replacementRuntime.setHealth(
            healthyRuntime(at: 100.1, callback: 100.1)
        )
        service.evaluateHealthNow()
        let missingLoopback = try #require(service.snapshot())
        #expect(missingLoopback.recovery.action == .rebuildClientService)
        #expect(missingLoopback.recovery.result == .inProgress)
        #expect(missingLoopback.state == .recovering)

        clock.set(100.2)
        replacementRuntime.setHealth(
            healthyRuntime(at: 100.2, callback: 100.2)
        )
        replacementLoopback.setHealth(healthyLoopback(callback: 100.2))
        service.evaluateHealthNow()
        let verified = try #require(service.snapshot())
        #expect(verified.recovery.action == .rebuildClientService)
        #expect(verified.recovery.result == .verified)
        #expect(verified.state == .healthyIdle)
    }

    @Test("a timed-out UDP stop defers replacement binding until retry")
    func timedOutReceiverDefersServiceReplacement() throws {
        let clock = ManualClock(150)
        let oldRuntime = FakeRuntime(
            health: degradedRuntime(at: 150),
            rebuildOutcome: .sampleRateChanged
        )
        let oldReceiver = FakeReceiver(
            stopResults: [.timedOut, .quiesced]
        )
        let replacementRuntime = FakeRuntime(
            health: healthyRuntime(at: 151, callback: nil)
        )
        let replacementReceiver = FakeReceiver()
        let replacementLoopback = FakeLoopback(
            health: healthyLoopback(callback: 151)
        )
        let factory = FakeDataPlaneFactory([
            dataPlane(
                oldRuntime,
                oldReceiver,
                FakeLoopback(health: healthyLoopback(callback: 150))
            ),
            dataPlane(
                replacementRuntime,
                replacementReceiver,
                replacementLoopback
            ),
        ])
        let service = fakeService(
            clock: clock,
            factory: factory,
            recoveryConfiguration: XVFRecoveryConfiguration(
                backoffSeconds: [1],
                maximumAttemptsPerWindow: 5
            )
        )
        defer { service.stop() }

        try service.start()
        let failed = try #require(service.snapshot())
        #expect(factory.makeCount == 1)
        #expect(oldReceiver.stopCount == 1)
        #expect(replacementReceiver.startCount == 0)
        #expect(failed.recovery.action == .rebuildClientService)
        #expect(failed.recovery.result == .failed)
        #expect(failed.recovery.retryAfterUptime == 151)
        #expect(service.failureDescription()?.contains("UDP 接收器") == true)

        clock.set(150.5)
        service.evaluateHealthNow()
        #expect(factory.makeCount == 1)
        #expect(oldReceiver.stopCount == 1)
        #expect(
            service.snapshot()?.recovery.result == .suppressedByBackoff
        )

        clock.set(151)
        service.evaluateHealthNow()
        let retrying = try #require(service.snapshot())
        #expect(oldReceiver.stopCount == 2)
        #expect(factory.makeCount == 2)
        #expect(replacementReceiver.startCount == 1)
        #expect(retrying.recovery.action == .rebuildClientService)
        #expect(retrying.recovery.result == .inProgress)
        #expect(retrying.state == .recovering)
        #expect(service.failureDescription() == nil)

        clock.set(151.1)
        replacementRuntime.setHealth(
            healthyRuntime(at: 151.1, callback: 151.1)
        )
        replacementLoopback.setHealth(healthyLoopback(callback: 151.1))
        service.evaluateHealthNow()
        #expect(service.snapshot()?.recovery.result == .verified)
    }

    @Test("service recovery obeys backoff before retrying")
    func serviceRecoveryUsesBackoff() throws {
        let clock = ManualClock(200)
        let runtime = FakeRuntime(
            health: degradedRuntime(at: 200),
            rebuildOutcome: .failure
        )
        let factory = FakeDataPlaneFactory([
            dataPlane(
                runtime,
                FakeReceiver(),
                FakeLoopback(health: healthyLoopback(callback: 200))
            ),
        ])
        let service = fakeService(
            clock: clock,
            factory: factory,
            recoveryConfiguration: XVFRecoveryConfiguration(
                backoffSeconds: [1],
                maximumAttemptsPerWindow: 5
            )
        )
        defer { service.stop() }

        try service.start()
        #expect(runtime.rebuildCount == 1)
        #expect(service.snapshot()?.recovery.result == .failed)

        clock.set(200.5)
        runtime.setHealth(degradedRuntime(at: 200.5))
        service.evaluateHealthNow()
        let suppressed = try #require(service.snapshot())
        #expect(runtime.rebuildCount == 1)
        #expect(suppressed.recovery.result == .suppressedByBackoff)
        #expect(suppressed.recovery.attempts == 1)

        clock.set(201)
        runtime.setHealth(degradedRuntime(at: 201))
        service.evaluateHealthNow()
        let retried = try #require(service.snapshot())
        #expect(runtime.rebuildCount == 2)
        #expect(retried.recovery.result == .failed)
        #expect(retried.recovery.attempts == 2)
    }

    @Test("verified probe recovery starts the next incident with fresh history")
    func verifiedProbeRecoveryClearsHistory() throws {
        let clock = ManualClock(0)
        let loopback = FakeLoopback(
            health: XVFLoopbackHealth(
                deviceAvailable: true,
                deviceUID: "virtual.microphone.test",
                probeRunning: false
            )
        )
        let runtime = FakeRuntime(
            health: healthyRuntime(at: 0, callback: 0)
        )
        let factory = FakeDataPlaneFactory([
            dataPlane(
                runtime,
                FakeReceiver(),
                loopback
            ),
        ])
        let service = fakeService(
            clock: clock,
            factory: factory,
            probeRecoveryConfiguration: XVFRecoveryConfiguration(
                backoffSeconds: [0],
                maximumAttemptsPerWindow: 1,
                attemptWindowSeconds: 60,
                circuitOpenSeconds: 30
            )
        )
        defer { service.stop() }

        try service.start()
        clock.set(2)
        runtime.setHealth(healthyRuntime(at: 2, callback: 2))
        service.evaluateHealthNow()
        #expect(loopback.restartCount == 1)

        clock.set(2.1)
        runtime.setHealth(healthyRuntime(at: 2.1, callback: 2.1))
        loopback.setHealth(healthyLoopback(callback: 2.1))
        service.evaluateHealthNow()
        #expect(service.snapshot()?.recovery.result == .verified)

        clock.set(2.2)
        runtime.setHealth(healthyRuntime(at: 2.2, callback: 2.2))
        loopback.setHealth(
            XVFLoopbackHealth(
                deviceAvailable: true,
                deviceUID: "virtual.microphone.test",
                probeRunning: false
            )
        )
        service.evaluateHealthNow()
        #expect(loopback.restartCount == 2)
        #expect(service.snapshot()?.state == .healthyIdle)
    }

    private func fakeService(
        clock: ManualClock,
        factory: FakeDataPlaneFactory,
        recoveryConfiguration: XVFRecoveryConfiguration = .init(),
        probeRecoveryConfiguration: XVFRecoveryConfiguration = .init(
            backoffSeconds: [1, 2, 4, 8, 30],
            maximumAttemptsPerWindow: 5,
            attemptWindowSeconds: 60,
            circuitOpenSeconds: 30
        )
    ) -> XVFNetworkClientService {
        XVFNetworkClientService(
            configuration: XVFNetworkClientConfiguration(dryRun: false),
            dependencies: XVFNetworkClientServiceDependencies(
                now: { clock.now },
                defaultOutputUIDs: {
                    ("virtual.microphone.test", "virtual.microphone.test")
                },
                defaultInputUID: { "virtual.microphone.test" },
                dataPlaneFactory: { _, _ in
                    try factory.make()
                },
                healthTimerInterval: nil,
                recoveryConfiguration: recoveryConfiguration,
                probeRecoveryConfiguration: probeRecoveryConfiguration,
                probeStartupGrace: 2,
                healthObservationsToCommit: 1,
                metadataReceiverEnabled: false
            )
        )
    }

    private func dataPlane(
        _ runtime: FakeRuntime,
        _ receiver: FakeReceiver,
        _ loopback: FakeLoopback
    ) -> XVFNetworkClientDataPlane {
        XVFNetworkClientDataPlane(
            runtime: runtime,
            receiver: receiver,
            loopback: loopback,
            invalidate: {}
        )
    }

    private func snapshot(at uptime: TimeInterval) -> XVFHealthSnapshot {
        XVFHealthSnapshot(
            observedUptime: uptime,
            state: .healthyIdle,
            reason: .none,
            packet: .init(),
            sourceSignal: .init(),
            render: .init(),
            loopback: .init(),
            routing: .init()
        )
    }

    private func degradedRuntime(
        at now: TimeInterval,
        failure: String = "renderer stopped"
    ) -> XVFRuntimeHealthObservation {
        XVFRuntimeHealthObservation(
            packet: XVFPacketHealth(
                senderAddress: "127.0.0.1",
                lastPacketUptime: now,
                packetsPerSecond: 50
            ),
            sourceSignal: .init(),
            render: XVFRenderHealth(engineRunning: false),
            rendererRestarts: 0,
            rendererRestartFailures: 0,
            failure: failure
        )
    }

    private func healthyRuntime(
        at now: TimeInterval,
        callback: TimeInterval?
    ) -> XVFRuntimeHealthObservation {
        XVFRuntimeHealthObservation(
            packet: XVFPacketHealth(
                senderAddress: "127.0.0.1",
                lastPacketUptime: now,
                packetsPerSecond: 50
            ),
            sourceSignal: .init(),
            render: XVFRenderHealth(
                engineRunning: true,
                lastCallbackUptime: callback
            ),
            rendererRestarts: 0,
            rendererRestartFailures: 0,
            failure: nil
        )
    }

    private func healthyLoopback(
        callback: TimeInterval
    ) -> XVFLoopbackHealth {
        XVFLoopbackHealth(
            deviceAvailable: true,
            deviceUID: "virtual.microphone.test",
            probeRunning: true,
            signal: XVFSignalLevel(lastCallbackUptime: callback)
        )
    }

}

private final class SnapshotObservations: @unchecked Sendable {
    private let lock = NSLock()
    private var uptimes: [TimeInterval] = []

    var values: [TimeInterval] {
        lock.withLock { uptimes }
    }

    func append(_ uptime: TimeInterval) -> Int {
        lock.withLock {
            uptimes.append(uptime)
            return uptimes.count
        }
    }
}

private final class ReentrantCallbackState: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    private var errorDescription: String?

    var failure: String? {
        lock.withLock { errorDescription }
    }

    func claim() -> Bool {
        lock.withLock {
            guard !claimed else { return false }
            claimed = true
            return true
        }
    }

    func record(_ error: any Error) {
        lock.withLock {
            errorDescription = error.localizedDescription
        }
    }
}

private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval

    init(_ value: TimeInterval) {
        self.value = value
    }

    var now: TimeInterval {
        lock.withLock { value }
    }

    func set(_ value: TimeInterval) {
        lock.withLock {
            self.value = value
        }
    }
}

private final class FakeDataPlaneFactory: @unchecked Sendable {
    private enum FactoryError: Error {
        case exhausted
    }

    private let lock = NSLock()
    private let dataPlanes: [XVFNetworkClientDataPlane]
    private var nextIndex = 0

    init(_ dataPlanes: [XVFNetworkClientDataPlane]) {
        self.dataPlanes = dataPlanes
    }

    var makeCount: Int {
        lock.withLock { nextIndex }
    }

    func make() throws -> XVFNetworkClientDataPlane {
        try lock.withLock {
            guard nextIndex < dataPlanes.count else {
                throw FactoryError.exhausted
            }
            defer { nextIndex += 1 }
            return dataPlanes[nextIndex]
        }
    }
}

private final class FakeRuntime: XVFBridgeRuntimeServicing, @unchecked Sendable {
    enum RebuildOutcome: Sendable {
        case success
        case sampleRateChanged
        case failure
    }

    private enum RuntimeError: Error {
        case rebuildFailed
    }

    private let lock = NSLock()
    private let rebuildOutcome: RebuildOutcome
    private var health: XVFRuntimeHealthObservation
    private var starts = 0
    private var stops = 0
    private var rebuilds = 0

    init(
        health: XVFRuntimeHealthObservation,
        rebuildOutcome: RebuildOutcome = .success
    ) {
        self.health = health
        self.rebuildOutcome = rebuildOutcome
    }

    var startCount: Int {
        lock.withLock { starts }
    }

    var stopCount: Int {
        lock.withLock { stops }
    }

    var rebuildCount: Int {
        lock.withLock { rebuilds }
    }

    func setHealth(_ health: XVFRuntimeHealthObservation) {
        lock.withLock {
            self.health = health
        }
    }

    func start(metricsInterval _: TimeInterval) {
        lock.withLock { starts += 1 }
    }

    func stop() {
        lock.withLock { stops += 1 }
    }

    func setMuted(_: Bool) {}

    func healthObservation() -> XVFRuntimeHealthObservation {
        lock.withLock { health }
    }

    func rebuildOutputGraph() throws {
        lock.withLock { rebuilds += 1 }
        switch rebuildOutcome {
        case .success:
            return
        case .sampleRateChanged:
            throw XVFAudioDeviceError.outputSampleRateChanged(
                expected: 48_000,
                actual: 44_100
            )
        case .failure:
            throw RuntimeError.rebuildFailed
        }
    }

    func finalMetrics() -> XVFBridgeMetrics {
        XVFBridgeMetrics(
            senderAddress: nil,
            invalidDatagrams: 0,
            unexpectedSenders: 0,
            jitter: .init(),
            audio: .empty
        )
    }

    func failureDescription() -> String? {
        healthObservation().failure
    }
}

private final class FakeReceiver: XVFUDPReceiving, @unchecked Sendable {
    private let lock = NSLock()
    private let stopResults: [XVFUDPReceiverStopResult]
    private var starts = 0
    private var stops = 0

    init(stopResults: [XVFUDPReceiverStopResult] = [.quiesced]) {
        self.stopResults = stopResults.isEmpty ? [.quiesced] : stopResults
    }

    var startCount: Int {
        lock.withLock { starts }
    }

    var stopCount: Int {
        lock.withLock { stops }
    }

    func start() {
        lock.withLock { starts += 1 }
    }

    func stop() -> XVFUDPReceiverStopResult {
        lock.withLock {
            let result = stopResults[min(stops, stopResults.count - 1)]
            stops += 1
            return result
        }
    }
}

private final class FakeLoopback: XVFLoopbackMonitoring, @unchecked Sendable {
    private let lock = NSLock()
    private var health: XVFLoopbackHealth
    private var restarts = 0

    init(health: XVFLoopbackHealth) {
        self.health = health
    }

    func setHealth(_ health: XVFLoopbackHealth) {
        lock.withLock {
            self.health = health
        }
    }

    var restartCount: Int {
        lock.withLock { restarts }
    }

    func start() throws {}
    func restart() throws {
        lock.withLock { restarts += 1 }
    }
    func stop() {}

    func snapshot() -> XVFLoopbackHealth {
        lock.withLock { health }
    }
}

private extension NSLock {
    func withLock<T>(_ operation: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try operation()
    }
}
