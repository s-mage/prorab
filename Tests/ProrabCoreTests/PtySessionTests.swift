import Darwin
import Foundation
import Testing
@testable import ProrabCore

private final class LockedTestState: @unchecked Sendable {
    private let lock = NSLock()
    private var output = Data()
    private var exitCodeValue: Int32?
    private var readySignaled = false

    func append(_ data: Data, readyMarker: String? = nil, onReady: (() -> Void)? = nil) {
        lock.lock()
        output.append(data)
        let shouldSignal: Bool
        if let readyMarker, !readySignaled {
            let text = String(decoding: output, as: UTF8.self)
            if text.contains(readyMarker) {
                readySignaled = true
                shouldSignal = true
            } else {
                shouldSignal = false
            }
        } else {
            shouldSignal = false
        }
        lock.unlock()

        if shouldSignal {
            onReady?()
        }
    }

    func setExitCode(_ code: Int32) {
        lock.lock()
        exitCodeValue = code
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: output, as: UTF8.self)
    }

    var exitCode: Int32? {
        lock.lock()
        defer { lock.unlock() }
        return exitCodeValue
    }
}

@Suite("PtySession")
struct PtySessionTests {
    @Test("Captures stdout output and zero exit code")
    func runsSimpleCommand() throws {
        let state = LockedTestState()
        let exited = DispatchSemaphore(value: 0)

        let session = try PtySession(
            configuration: .init(
                command: "printf 'hello-pty\\n'",
                workingDirectory: "/tmp",
                shell: "/bin/sh"
            ),
            onOutput: { chunk in
                state.append(chunk)
            },
            onExit: { code in
                state.setExitCode(code)
                exited.signal()
            }
        )

        #expect(exited.wait(timeout: .now() + 5) == .success)
        #expect(state.exitCode == 0)

        usleep(50_000)
        #expect(state.text.contains("hello-pty"))
        _ = session
    }

    @Test("Supports interactive stdin round-trip and non-zero exit code")
    func interactiveRoundTripAndExitCode() throws {
        let state = LockedTestState()
        let ready = DispatchSemaphore(value: 0)
        let exited = DispatchSemaphore(value: 0)

        let session = try PtySession(
            configuration: .init(
                command: "printf 'READY\\n'; read line; printf 'GOT:%s\\n' \"$line\"; exit 42",
                workingDirectory: "/tmp",
                shell: "/bin/sh"
            ),
            onOutput: { chunk in
                state.append(chunk, readyMarker: "READY") {
                    ready.signal()
                }
            },
            onExit: { code in
                state.setExitCode(code)
                exited.signal()
            }
        )

        #expect(ready.wait(timeout: .now() + 5) == .success)
        session.write(Data("prorab-rocks\r".utf8))
        #expect(exited.wait(timeout: .now() + 5) == .success)
        #expect(state.exitCode == 42)

        usleep(50_000)
        #expect(state.text.contains("GOT:prorab-rocks"))
    }

    @Test("Stopping a session terminates the entire process group with zero orphans")
    func terminatesProcessGroup() throws {
        let pidFile = "/tmp/prorab-test-child-\(UUID().uuidString).pid"
        defer { try? FileManager.default.removeItem(atPath: pidFile) }

        let exited = DispatchSemaphore(value: 0)
        let session = try PtySession(
            configuration: .init(
                command: "sleep 30 & echo $! > \(pidFile); wait",
                workingDirectory: "/tmp",
                shell: "/bin/sh"
            ),
            onOutput: { _ in },
            onExit: { _ in exited.signal() }
        )

        let deadline = Date().addingTimeInterval(3)
        var grandchildPid: pid_t = 0
        while Date() < deadline {
            if let content = try? String(contentsOfFile: pidFile, encoding: .utf8),
               let parsed = Int32(content.trimmingCharacters(in: .whitespacesAndNewlines)),
               parsed > 0
            {
                grandchildPid = parsed
                break
            }
            usleep(20_000)
        }
        #expect(grandchildPid > 0)

        session.terminateSynchronously(graceSeconds: 0.4)
        #expect(exited.wait(timeout: .now() + 3) == .success)

        usleep(50_000)
        let alive = kill(grandchildPid, 0)
        #expect(alive != 0 && errno == ESRCH)
    }

    @Test("Detects interactive (~ICANON) and password (~ECHO) PTY input modes and clears on resume")
    func detectsPtyInputModesAndResume() throws {
        final class ModeRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var modes: [PtyInputMode] = []

            func append(_ mode: PtyInputMode) {
                lock.lock()
                modes.append(mode)
                lock.unlock()
            }

            var latest: PtyInputMode {
                lock.lock()
                defer { lock.unlock() }
                return modes.last ?? .normal
            }
        }

        let recorder = ModeRecorder()
        let exited = DispatchSemaphore(value: 0)

        // 1) Switch to raw/interactive mode (~ICANON), wait for a key,
        // 2) Restore cooked mode with ~ECHO (password prompt), wait for a line,
        // 3) Restore cooked + ECHO mode and pause briefly so `.normal` is observed before exit.
        let script = """
        stty -icanon -echo
        dd bs=1 count=1 >/dev/null 2>&1
        stty icanon -echo
        read pw
        stty icanon echo
        sleep 0.4
        """

        let session = try PtySession(
            configuration: .init(
                command: script,
                workingDirectory: "/tmp",
                shell: "/bin/sh"
            ),
            onOutput: { _ in },
            onExit: { _ in exited.signal() },
            onInputModeChange: { mode in
                recorder.append(mode)
            }
        )

        func waitUntil(_ expected: PtyInputMode, timeout: TimeInterval = 3.0) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if recorder.latest == expected { return true }
                usleep(25_000)
            }
            return recorder.latest == expected
        }

        #expect(waitUntil(.interactive))
        session.write(Data("x".utf8))

        #expect(waitUntil(.password))
        session.write(Data("secret\r".utf8))

        #expect(waitUntil(.normal))
        #expect(exited.wait(timeout: .now() + 5) == .success)
    }
}
