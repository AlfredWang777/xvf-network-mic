import Darwin
import Foundation
import Testing
@testable import XVFNetworkMicApp

@Suite("XVF Codex diagnostic runner")
struct XVFCodexDiagnosticRunnerTests {
    @Test("passes JSON on stdin with isolated fixed arguments and removes workspace")
    func successfulIsolatedRun() async throws {
        let harness = try FakeCodexHarness(
            body: """
            arguments=" $* "
            case "$arguments" in *" --ephemeral "*) ;; *) exit 71 ;; esac
            case "$arguments" in *" --sandbox read-only "*) ;; *) exit 72 ;; esac
            case "$arguments" in *" --ignore-user-config "*) ;; *) exit 73 ;; esac
            case "$arguments" in *" --ignore-rules "*) ;; *) exit 74 ;; esac
            case "$arguments" in *" -c web_search=disabled "*) ;; *) exit 75 ;; esac
            case "$arguments" in *" -c features.apps=false "*) ;; *) exit 76 ;; esac
            case "$arguments" in *" --color never "*) ;; *) exit 77 ;; esac
            case "$arguments" in *" --skip-git-repo-check "*) ;; *) exit 78 ;; esac
            case "$arguments" in *" -C "*) ;; *) exit 79 ;; esac
            payload="$(cat)"
            [ "$payload" = '{"schema":"test"}' ] || exit 80
            printf '%s' "$PWD"
            """
        )
        defer { harness.remove() }
        let runner = harness.runner(timeout: 2)

        let result = await runner.run(
            redactedJSON: Data(#"{"schema":"test"}"#.utf8)
        )

        guard case let .success(workspacePath) = result else {
            Issue.record("expected success, received \(result)")
            return
        }
        #expect(workspacePath.contains("xvf-codex-diagnostic-"))
        #expect(!FileManager.default.fileExists(atPath: workspacePath))
    }

    @Test("timeout includes a child that never reads a full stdin pipe")
    func blockedInputTimesOut() async throws {
        let harness = try FakeCodexHarness(
            body: "while :; do :; done"
        )
        defer { harness.remove() }
        let runner = harness.runner(timeout: 0.2)
        let payloadString =
            #"{"blob":""#
            + String(repeating: "a", count: 500_000)
            + #""}"#
        let payload = Data(payloadString.utf8)
        let clock = ContinuousClock()
        let start = clock.now

        let result = await runner.run(redactedJSON: payload)

        let elapsed = start.duration(to: clock.now)
        guard case let .failure(failure) = result else {
            Issue.record("expected timeout, received \(result)")
            return
        }
        #expect(failure.code == .timedOut)
        #expect(elapsed < .seconds(3))
    }

    @Test("an active diagnosis can be cancelled")
    func cancellationStopsChild() async throws {
        let harness = try FakeCodexHarness(
            body: "while :; do :; done"
        )
        defer { harness.remove() }
        let runner = harness.runner(timeout: 10)
        let task = Task {
            await runner.run(redactedJSON: Data(#"{"schema":"test"}"#.utf8))
        }
        try await Task.sleep(for: .milliseconds(100))

        await runner.cancel()
        let result = await task.value

        guard case let .failure(failure) = result else {
            Issue.record("expected cancellation, received \(result)")
            return
        }
        #expect(failure.code == .cancelled)
    }

    @Test("a second run is rejected while the first is active")
    func singleInstanceGuard() async throws {
        let harness = try FakeCodexHarness(
            body: "while :; do :; done"
        )
        defer { harness.remove() }
        let runner = harness.runner(timeout: 10)
        let first = Task {
            await runner.run(redactedJSON: Data(#"{"run":1}"#.utf8))
        }
        try await Task.sleep(for: .milliseconds(100))

        let second = await runner.run(
            redactedJSON: Data(#"{"run":2}"#.utf8)
        )
        guard case let .failure(failure) = second else {
            Issue.record("expected already-running failure, received \(second)")
            await runner.cancel()
            _ = await first.value
            return
        }
        #expect(failure.code == .alreadyRunning)

        await runner.cancel()
        _ = await first.value
    }
}

private struct FakeCodexHarness {
    let rootURL: URL
    let executableURL: URL

    init(body: String) throws {
        rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
            "xvf-codex-runner-tests-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: rootURL,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: 0o700)]
        )
        executableURL = rootURL.appendingPathComponent("fake-codex")
        let script = "#!/bin/sh\n\(body)\n"
        try Data(script.utf8).write(to: executableURL)
        guard Darwin.chmod(executableURL.path, 0o700) == 0 else {
            throw POSIXError(.EACCES)
        }
    }

    func runner(timeout: TimeInterval) -> XVFCodexDiagnosticRunner {
        XVFCodexDiagnosticRunner(
            testingExecutableURL: executableURL,
            timeout: timeout,
            temporaryDirectoryURL: rootURL
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}
