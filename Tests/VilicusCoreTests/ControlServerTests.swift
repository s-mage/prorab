import Darwin
import Foundation
import Testing
@testable import VilicusCore

@Suite("ControlServer")
struct ControlServerTests {
    @Test("Socket permissions are 0600, stale sockets are cleaned, and active sockets are protected")
    func socketLifecycleAndPermissions() throws {
        let shortID = UUID().uuidString.prefix(8)
        let socketURL = URL(fileURLWithPath: "/tmp/vilicus-ctl-\(shortID).sock")
        defer { _ = unlink(socketURL.path) }

        // Plant a stale file at the socket path to verify stale cleanup.
        FileManager.default.createFile(atPath: socketURL.path, contents: Data())

        let workspace = MainActor.assumeIsolatedIfNeeded {
            WorkspaceState(spawnsProcesses: false)
        }
        let server = ControlServer(workspace: workspace, socketURL: socketURL)
        try server.start()
        defer { server.stop() }

        let attrs = try FileManager.default.attributesOfItem(atPath: socketURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        // A second server must refuse to clobber an active socket.
        let competing = ControlServer(workspace: workspace, socketURL: socketURL)
        #expect(throws: ControlServerError.self) {
            try competing.start()
        }

        // Stopping unlinks the socket file cleanly.
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: socketURL.path))

        // Client gets a clean appNotRunning error when stopped.
        let client = ControlClient(socketURL: socketURL)
        #expect(throws: ControlClientError.self) {
            _ = try client.send(ControlRequest(method: .status))
        }
    }

    @Test("Exposes status, logs, cwd matching, OSC 7501 attention/error, and lifecycle over Unix socket")
    func endToEndControlRequests() async throws {
        let shortID = UUID().uuidString.prefix(8)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vilicus-ctl-\(shortID)", isDirectory: true)
        let projectDir = tempDir.appendingPathComponent("demo-app", isDirectory: true)
        let subDir = projectDir.appendingPathComponent("src/nested", isDirectory: true)
        let logsDir = tempDir.appendingPathComponent("logs", isDirectory: true)
        let socketURL = URL(fileURLWithPath: "/tmp/vilicus-e2e-\(shortID).sock")

        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        defer {
            _ = unlink(socketURL.path)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let procfileURL = projectDir.appendingPathComponent("Procfile")
        // Base64: "Apply?" -> QXBwbHk/
        let procfile = """
        worker: echo "worker-boot-ok"; sleep 10
        prompt: printf '\\033]7501;state=blocked:kind=permission:app=terraform:msg=QXBwbHk/\\033\\\\'; echo "waiting"; sleep 10
        """
        try procfile.write(to: procfileURL, atomically: true, encoding: .utf8)

        let workspace = await MainActor.run {
            WorkspaceState(spawnsProcesses: true, shell: "/bin/sh", logsDirectory: logsDir)
        }
        let server = ControlServer(workspace: workspace, socketURL: socketURL)
        try server.start()
        defer {
            server.stop()
            Task { @MainActor in
                workspace.stopAllProcessesSynchronously()
            }
        }

        let client = ControlClient(socketURL: socketURL)

        // 1. start <procfile-path> registers and launches the project in one step!
        let startResponse = try client.send(ControlRequest(
            method: .start,
            cwd: tempDir.path,
            procfilePath: "demo-app/Procfile",
            waitSeconds: 3.0
        ))
        #expect(startResponse.ok == true)
        #expect(startResponse.status?.projects.count == 1)
        #expect(startResponse.status?.projects.first?.name == "demo-app")
        #expect(startResponse.status?.projects.first?.processes.count == 2)

        // Because `prompt` emits OSC 7501 blocked, waitSeconds exits early with unhealthyCount >= 1.
        let promptProc = startResponse.status?.projects.first?.processes.first(where: { $0.name == "prompt" })
        #expect(promptProc?.state == "needs_attention")
        #expect(promptProc?.isUnhealthy == true)
        #expect(promptProc?.programStatus?.kind == "permission")
        #expect(promptProc?.programStatus?.message == "Apply?")

        // 2. status from a nested subdirectory auto-matches `demo-app`
        let statusResponse = try client.send(ControlRequest(method: .status, cwd: subDir.path))
        #expect(statusResponse.ok == true)
        #expect(statusResponse.status?.projects.map(\.name) == ["demo-app"])
        #expect(statusResponse.status?.runningCount == 2)
        #expect(statusResponse.status?.unhealthyCount == 1)

        // 3. check reports healthy == false while `prompt` is blocked
        let checkBlocked = try client.send(ControlRequest(method: .check, cwd: subDir.path))
        #expect(checkBlocked.ok == true)
        #expect(checkBlocked.healthy == false)

        // 4. logs returns ANSI-stripped lines for `worker`
        // Wait briefly so worker prints "worker-boot-ok"
        var workerLogs: [String] = []
        for _ in 0..<20 {
            let logsResponse = try client.send(ControlRequest(
                method: .logs,
                cwd: subDir.path,
                process: "worker",
                lines: 20
            ))
            #expect(logsResponse.ok == true)
            workerLogs = logsResponse.logs?.lines ?? []
            if workerLogs.contains(where: { $0.contains("worker-boot-ok") }) {
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(workerLogs.contains(where: { $0.contains("worker-boot-ok") }))

        // 5. stop `prompt` and check -> now healthy == true (worker running, prompt cleanly stopped)
        let stopPrompt = try client.send(ControlRequest(
            method: .stop,
            cwd: subDir.path,
            process: "prompt"
        ))
        #expect(stopPrompt.ok == true)

        let checkHealthy = try client.send(ControlRequest(
            method: .check,
            cwd: subDir.path,
            waitSeconds: 2.0
        ))
        #expect(checkHealthy.ok == true)
        #expect(checkHealthy.healthy == true)

        // 6. Edit Procfile (remove `prompt`, add `api`) and restart <procfile-path>
        let updatedProcfile = """
        worker: echo "worker-v2"; sleep 10
        api: echo "api-ready"; sleep 10
        """
        try updatedProcfile.write(to: procfileURL, atomically: true, encoding: .utf8)

        let restartResponse = try client.send(ControlRequest(
            method: .restart,
            cwd: projectDir.path,
            procfilePath: procfileURL.path,
            waitSeconds: 0.4
        ))
        #expect(restartResponse.ok == true)
        #expect(restartResponse.healthy == true)
        let names = restartResponse.status?.projects.first?.processes.map(\.name)
        #expect(names == ["worker", "api"])

        // Cleanly stop all processes before returning
        await MainActor.run {
            workspace.stopAllProcessesSynchronously()
        }
    }

    @Test("Lifecycle commands refuse unmatched cwd without --project, --all, or Procfile path")
    func rejectsUnmatchedLifecycleWithoutExplicitTarget() async throws {
        let shortID = UUID().uuidString.prefix(8)
        let socketURL = URL(fileURLWithPath: "/tmp/vilicus-unmatched-\(shortID).sock")
        defer { _ = unlink(socketURL.path) }

        let workspace = await MainActor.run {
            WorkspaceState(spawnsProcesses: false)
        }
        let server = ControlServer(workspace: workspace, socketURL: socketURL)
        try server.start()
        defer { server.stop() }

        let client = ControlClient(socketURL: socketURL)
        let response = try client.send(ControlRequest(method: .restart, cwd: "/tmp/nonexistent-dir"))
        #expect(response.ok == false)
        #expect(response.error?.contains("No registered Vilicus project matches") == true)
    }
}

private extension MainActor {
    static func assumeIsolatedIfNeeded<T: Sendable>(_ operation: @MainActor () -> T) -> T {
        if Thread.isMainThread {
            return MainActor.assumeIsolated(operation)
        }
        var result: T!
        DispatchQueue.main.sync {
            result = MainActor.assumeIsolated(operation)
        }
        return result
    }
}
