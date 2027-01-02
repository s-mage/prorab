import Darwin
import Foundation
import Testing
@testable import ProrabCore

@Suite("SdNotify")
struct SdNotifyTests {
    @Test("Parses sd_notify(3) datagram key-value pairs cleanly")
    func parsesDatagramPayloads() {
        let ready = SdNotifyMessage.parse("READY=1\nSTATUS=Puma 8.2.1: 0/5 threads\n")
        #expect(ready.ready == true)
        #expect(ready.reloading == false)
        #expect(ready.stopping == false)
        #expect(ready.status == "Puma 8.2.1: 0/5 threads")

        let reloading = SdNotifyMessage.parse("RELOADING=1\r\nSTATUS=Reloading config\r\n")
        #expect(reloading.reloading == true)
        #expect(reloading.status == "Reloading config")

        let stopping = SdNotifyMessage.parse("STOPPING=1\nERRNO=11\nWATCHDOG=1\n")
        #expect(stopping.stopping == true)
        #expect(stopping.errnoCode == 11)
        #expect(stopping.watchdog == true)

        let unknown = SdNotifyMessage.parse("MAINPID=1234\n")
        #expect(unknown.isEmpty == true)
    }

    @MainActor
    @Test("Learned sd_notify capability persists across restarts and clears when command changes")
    func persistsLearnedSdNotifyAcrossRestartsAndClearsOnCommandChange() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prorab-sdnotify-persist-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeURL = dir.appendingPathComponent("projects.json")
        let store = SavedProjectsStore(storageURL: storeURL)

        let daemonScript = dir.appendingPathComponent("daemon.py")
        try """
        import os, socket, sys, time

        sock_path = os.environ.get('NOTIFY_SOCKET')
        assert sock_path, 'NOTIFY_SOCKET missing'

        def notify(payload):
            s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
            s.sendto(payload.encode('utf-8'), sock_path)
            s.close()

        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.bind(('127.0.0.1', 0))
        srv.listen(1)
        sys.stdin.readline()
        notify('READY=1\\nSTATUS=Ready after warm-up')
        time.sleep(10)
        """.write(to: daemonScript, atomically: true, encoding: .utf8)

        let procfileURL = dir.appendingPathComponent("Procfile")
        try "web: python3 daemon.py\n".write(to: procfileURL, atomically: true, encoding: .utf8)

        func waitUntil(timeout: Double = 3.0, _ predicate: @MainActor () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if predicate() { return true }
                try? await Task.sleep(for: .milliseconds(25))
            }
            return predicate()
        }

        // Run 1: cold start does not know this process speaks sd_notify until READY=1 arrives.
        let ws1 = WorkspaceState(store: store, spawnsProcesses: true, shell: "/bin/sh", logsDirectory: nil)
        let project1 = try #require(ws1.addProject(url: procfileURL))
        ws1.runProject(id: project1.id)
        let sel1 = ProcessSelection(projectID: project1.id, entryID: "web")
        let session1 = try #require(ws1.session(for: sel1))

        #expect(session1.knownSdNotify == false)
        #expect(await waitUntil { !session1.listeningPorts().isEmpty })

        // Trigger READY=1 -> learns sd_notify and persists it into projects.json.
        session1.sendPaste("\n")
        #expect(await waitUntil { session1.sdNotifyState == .ready && session1.knownSdNotify })
        let savedAfterLearn = try store.loadRecord()
        #expect(savedAfterLearn.sdNotifyProcesses[project1.procfilePath] == ["web"])
        ws1.stopAllProcessesSynchronously()

        // Run 2 (simulated Prorab restart): starts in `starting` state and ignores early port bind until READY=1.
        let ws2 = WorkspaceState(store: store, spawnsProcesses: true, shell: "/bin/sh", logsDirectory: nil)
        defer { ws2.stopAllProcessesSynchronously() }
        let project2 = try #require(ws2.projects.first)
        ws2.runProject(id: project2.id)
        let sel2 = ProcessSelection(projectID: project2.id, entryID: "web")
        let session2 = try #require(ws2.session(for: sel2))

        #expect(session2.knownSdNotify == true)
        #expect(session2.isStarting == true)
        #expect(await waitUntil { !session2.listeningPorts().isEmpty })
        // Still waiting for READY=1 despite the bound TCP listening port.
        #expect(session2.isStarting == true)
        #expect(session2.isReady() == false)

        session2.sendPaste("\n")
        #expect(await waitUntil { session2.sdNotifyState == .ready })
        #expect(session2.isStarting == false)
        #expect(session2.isReady(listeningPorts: []) == true)

        // Changing the Procfile command clears the remembered sd_notify capability.
        try "web: sleep 10\n".write(to: procfileURL, atomically: true, encoding: .utf8)
        ws2.reloadProject(id: project2.id)
        let session3 = try #require(ws2.session(for: sel2))
        #expect(session3.knownSdNotify == false)
        let savedAfterChange = try store.loadRecord()
        #expect(savedAfterChange.sdNotifyProcesses[project2.procfilePath] == nil)
    }

    @MainActor
    @Test("Live ProcessSession exposes NOTIFY_SOCKET and tracks READY, RELOADING, STOPPING, and STATUS")
    func liveSessionTracksSdNotifyLifecycle() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prorab-sdnotify-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let daemonScript = dir.appendingPathComponent("daemon.py")
        try """
        import os, socket, sys, time

        sock_path = os.environ.get('NOTIFY_SOCKET')
        assert sock_path, 'NOTIFY_SOCKET missing'

        def notify(payload):
            s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
            s.sendto(payload.encode('utf-8'), sock_path)
            s.close()

        notify('STATUS=Booting workers')
        sys.stdin.readline()
        notify('READY=1\\nSTATUS=Serving 5 threads')
        sys.stdin.readline()
        notify('RELOADING=1\\nSTATUS=Phased restart')
        sys.stdin.readline()
        notify('STOPPING=1\\nSTATUS=Draining requests')
        time.sleep(10)
        """.write(to: daemonScript, atomically: true, encoding: .utf8)

        let procfileURL = dir.appendingPathComponent("Procfile")
        try "web: python3 daemon.py\n".write(to: procfileURL, atomically: true, encoding: .utf8)

        let workspace = WorkspaceState(spawnsProcesses: true, shell: "/bin/sh", logsDirectory: nil)
        defer { workspace.stopAllProcessesSynchronously() }

        let project = try #require(workspace.addProject(url: procfileURL))
        workspace.runProject(id: project.id)
        let sel = ProcessSelection(projectID: project.id, entryID: "web")
        let session = try #require(workspace.session(for: sel))

        func waitUntil(timeout: Double = 3.0, _ predicate: @MainActor () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if predicate() { return true }
                try? await Task.sleep(for: .milliseconds(25))
            }
            return predicate()
        }

        // Initial STATUS before READY=1 -> hasReceivedSdNotify is true, stays starting until READY=1.
        #expect(await waitUntil { session.hasReceivedSdNotify && session.sdNotifyStatus == "Booting workers" })
        #expect(session.isStarting == true)
        #expect(session.sdNotifyState == nil)
        #expect(session.isReady(listeningPorts: [3000]) == false)

        // READY=1 -> authoritative ready state clears isStarting immediately.
        session.sendPaste("\n")
        #expect(await waitUntil { session.sdNotifyState == .ready && session.sdNotifyStatus == "Serving 5 threads" })
        #expect(session.isStarting == false)
        #expect(session.isReady(listeningPorts: []) == true)

        // RELOADING=1 -> no longer ready while reloading.
        session.sendPaste("\n")
        #expect(await waitUntil { session.sdNotifyState == .reloading && session.sdNotifyStatus == "Phased restart" })
        #expect(session.isReady(listeningPorts: [3000]) == false)

        // STOPPING=1 -> surfaces as .stopping.
        session.sendPaste("\n")
        #expect(await waitUntil { session.sdNotifyState == .stopping && session.status == .stopping })
    }

    @Test("CLI start --wait waits through early port bind until sd_notify READY=1 arrives and returns early")
    func cliWaitHonorsSdNotifyReadiness() async throws {
        let shortID = UUID().uuidString.prefix(8)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prorab-sdcli-\(shortID)", isDirectory: true)
        let projectDir = tempDir.appendingPathComponent("puma-app", isDirectory: true)
        let logsDir = tempDir.appendingPathComponent("logs", isDirectory: true)
        let socketURL = URL(fileURLWithPath: "/tmp/prorab-sdcli-\(shortID).sock")

        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        defer {
            _ = unlink(socketURL.path)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Binds a TCP port immediately and sends STATUS=Booting, then sends READY=1 after 0.7s.
        let serverScript = projectDir.appendingPathComponent("server.py")
        try """
        import os, socket, time

        notify_path = os.environ['NOTIFY_SOCKET']
        def notify(msg):
            s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
            s.sendto(msg.encode('utf-8'), notify_path)
            s.close()

        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.bind(('127.0.0.1', 0))
        srv.listen(1)
        notify('STATUS=Booting workers')
        time.sleep(0.7)
        notify('READY=1\\nSTATUS=Puma ready: 5 threads')
        time.sleep(20)
        """.write(to: serverScript, atomically: true, encoding: .utf8)

        let procfileURL = projectDir.appendingPathComponent("Procfile.dev")
        try "web: python3 server.py\n".write(to: procfileURL, atomically: true, encoding: .utf8)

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

        let startTime = Date()
        let result = ProrabCLIRunner.run(
            arguments: ["start", "Procfile.dev", "--wait", "8s", "--json"],
            cwd: projectDir.path,
            defaultSocketURL: socketURL
        )
        let elapsed = Date().timeIntervalSince(startTime)

        #expect(result.exitCode == 0)
        // Waited for READY=1 (~0.7s), did NOT return at 0.35s on early port bind, and returned far before 8s!
        #expect(elapsed >= 0.65)
        #expect(elapsed < 5.0)

        let decoded = try JSONDecoder().decode(ControlResponse.self, from: Data(result.stdout.utf8))
        let web = try #require(decoded.status?.projects.first?.processes.first)
        #expect(web.sdNotifyState == "ready")
        #expect(web.sdNotifyStatus == "Puma ready: 5 threads")

        let textStatus = ProrabCLIRunner.run(
            arguments: ["status"],
            cwd: projectDir.path,
            defaultSocketURL: socketURL
        )
        #expect(textStatus.exitCode == 0)
        #expect(textStatus.stdout.contains("Puma ready: 5 threads"))

        await MainActor.run {
            workspace.stopAllProcessesSynchronously()
        }
    }
}
