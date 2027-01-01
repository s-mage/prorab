import Foundation
import Testing
@testable import ProrabCore

@Suite("OSC 7501 Program Status")
struct ProgramStatusTests {
    @Test("Store enforces full replacement, subtree clear, app inheritance, and priority")
    func storeSemantics() {
        var store = ProgramStatusStore()

        // Root record sets app="deploy"
        store.apply(ProgramStatusReport(state: .working, progress: 25, id: "", app: "deploy", message: "Starting"))
        #expect(store.record(for: "")?.app == "deploy")
        #expect(store.record(for: "")?.progress == 25)

        // Full replacement: omitted progress & message are gone
        store.apply(ProgramStatusReport(state: .working, id: "", app: "deploy"))
        #expect(store.record(for: "")?.progress == nil)
        #expect(store.record(for: "")?.message == "")

        // Child records inherit app from nearest ancestor
        store.apply(ProgramStatusReport(state: .working, progress: 50, id: "us-east", message: "Deploying"))
        store.apply(ProgramStatusReport(state: .blocked, kind: .permission, id: "us-east/db", message: "Approve migration?"))
        store.apply(ProgramStatusReport(state: .error, id: "eu-west", app: "terraform", message: "Timeout"))

        #expect(store.record(for: "us-east")?.app == "deploy")
        #expect(store.record(for: "us-east/db")?.app == "deploy")
        #expect(store.record(for: "eu-west")?.app == "terraform")

        // Priority: blocked > error > working > done > idle
        #expect(store.summaryRecord?.id == "us-east/db")
        #expect(store.summaryRecord?.state == .blocked)
        #expect(store.summaryRecord?.kind == .permission)
        #expect(store.summaryRecord?.app == "deploy")

        // Subtree clear removes "us-east" and "us-east/db" without touching "eu-west" or root
        store.apply(ProgramStatusReport(state: .clear, id: "us-east"))
        #expect(store.record(for: "us-east") == nil)
        #expect(store.record(for: "us-east/db") == nil)
        #expect(store.record(for: "eu-west") != nil)
        #expect(store.summaryRecord?.id == "eu-west")
        #expect(store.summaryRecord?.state == .error)

        // Empty-id clear removes everything
        store.apply(ProgramStatusReport(state: .clear, id: ""))
        #expect(store.isEmpty)
        #expect(store.summaryRecord == nil)
    }

    @Test("Store strips BiDi/invisible formatting characters and enforces LRU record cap")
    func sanitizerAndRetentionCap() {
        let dirty = "\u{202E}evil\u{2066} text\u{200B}\u{FEFF}\t\n"
        #expect(ProgramStatusSanitizer.sanitize(dirty) == "evil text")

        var store = ProgramStatusStore(maxRecords: 64)
        for index in 0..<70 {
            store.apply(ProgramStatusReport(state: .working, id: "task-\(index)", message: "Step \(index)"))
        }

        #expect(store.count == 64)
        #expect(store.record(for: "task-0") == nil)
        #expect(store.record(for: "task-5") == nil)
        #expect(store.record(for: "task-6") != nil)
        #expect(store.record(for: "task-69") != nil)
    }

    @Test("Lifecycle cleanup removes working/blocked/idle while preserving done and error")
    func lifecycleCleanup() {
        var store = ProgramStatusStore()
        store.apply(ProgramStatusReport(state: .working, id: "a"))
        store.apply(ProgramStatusReport(state: .blocked, kind: .question, id: "b"))
        store.apply(ProgramStatusReport(state: .idle, id: "c"))
        store.apply(ProgramStatusReport(state: .done, id: "d", message: "Built"))
        store.apply(ProgramStatusReport(state: .error, id: "e", message: "Failed"))

        store.handleProcessExitOrPromptStart()

        #expect(store.record(for: "a") == nil)
        #expect(store.record(for: "b") == nil)
        #expect(store.record(for: "c") == nil)
        #expect(store.record(for: "d")?.state == .done)
        #expect(store.record(for: "e")?.state == .error)
        #expect(store.summaryRecord?.id == "e")

        // Acknowledging done drops done but leaves error visible
        store.acknowledgeDone()
        #expect(store.record(for: "d") == nil)
        #expect(store.record(for: "e")?.state == .error)
    }

    @Test("libghostty-vt answers OSC 7501 capability query and decodes reports")
    func ghosttyOsc7501CapabilityAndParsing() throws {
        let engine = try GhosttyTerminalEngine(cols: 80, rows: 24)
        let lock = NSLock()
        nonisolated(unsafe) var replies = Data()
        nonisolated(unsafe) var reports: [ProgramStatusReport] = []

        engine.setWritePtyHandler { data in
            lock.lock()
            replies.append(data)
            lock.unlock()
        }
        engine.setProgramStatusHandler { report in
            lock.lock()
            reports.append(report)
            lock.unlock()
        }

        // 1. Capability query: ESC ] 7501 ; ? ESC \
        engine.feed(Data("\u{1B}]7501;?\u{1B}\\".utf8))

        lock.lock()
        let capabilityReply = String(decoding: replies, as: UTF8.self)
        lock.unlock()
        #expect(capabilityReply == "\u{1B}]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth\u{1B}\\")

        // 2. Blocked permission report with base64 message ("Apply?" = QXBwbHk/)
        engine.feed(Data("\u{1B}]7501;state=blocked:kind=permission:app=terraform:msg=QXBwbHk/\u{1B}\\".utf8))

        // 3. Working report with progress and id/title ("Web" = V2Vi)
        engine.feed(Data("\u{1B}]7501;state=working:progress=42:id=build/web:title=V2Vi\u{1B}\\".utf8))

        // 4. Full reset (RIS, ESC c) triggers CLEAR with empty id
        engine.feed(Data("\u{1B}c".utf8))

        lock.lock()
        let captured = reports
        lock.unlock()

        #expect(captured.count == 3)
        #expect(captured[0] == ProgramStatusReport(
            state: .blocked,
            kind: .permission,
            progress: nil,
            id: "",
            app: "terraform",
            title: "",
            message: "Apply?"
        ))
        #expect(captured[1] == ProgramStatusReport(
            state: .working,
            kind: .none,
            progress: 42,
            id: "build/web",
            app: "",
            title: "Web",
            message: ""
        ))
        #expect(captured[2].state == .clear)
        #expect(captured[2].id == "")
    }

    @Test("Live ProcessSession surfaces OSC 7501 blocked/error states in WorkspaceState and Cmd+E")
    @MainActor
    func liveSessionOsc7501Integration() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prorab-osc7501-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logsDir = tempDir.appendingPathComponent("logs", isDirectory: true)
        let procfileURL = tempDir.appendingPathComponent("Procfile")

        // Process 1: healthy sleeper; Process 2: emits OSC 7501 blocked -> error -> clear while staying alive.
        // Base64: "Apply?" -> QXBwbHk/ , "Deploy failed" -> RGVwbG95IGZhaWxlZA==
        let oscScript = """
        printf '\\033]7501;state=blocked:kind=permission:app=terraform:msg=QXBwbHk/\\033\\\\'; \
        sleep 10
        """
        let procfile = """
        web: sleep 10
        deploy: \(oscScript)
        """
        try procfile.write(to: procfileURL, atomically: true, encoding: .utf8)

        let workspace = WorkspaceState(spawnsProcesses: true, shell: "/bin/sh", logsDirectory: logsDir)
        let project = try #require(workspace.addProject(url: procfileURL))
        workspace.runProject(id: project.id)
        defer { workspace.stopAllProcessesSynchronously() }

        let deploySelection = ProcessSelection(projectID: project.id, entryID: "deploy")
        let deploySession = try #require(workspace.session(for: deploySelection))

        // Wait for live PTY to emit the OSC 7501 blocked state
        let reachedBlocked = await waitUntil(timeoutSeconds: 3.0) {
            deploySession.status == .needsAttention(kind: .permission)
        }
        #expect(reachedBlocked)
        #expect(deploySession.programStatus?.app == "terraform")
        #expect(deploySession.programStatus?.message == "Apply?")
        #expect(workspace.unhealthyProcesses == [deploySelection])

        // Cmd+E (`focusNextUnhealthyProcess`) jumps straight to the blocked pane
        let jumped = workspace.focusNextUnhealthyProcess()
        #expect(jumped == deploySelection)
        #expect(workspace.focusedProcess == deploySelection)

        // Feed OSC 7501 error directly and verify status + lastErrorExcerpt
        deploySession.terminal.feed(Data("\u{1B}]7501;state=error:msg=RGVwbG95IGZhaWxlZA==\u{1B}\\".utf8))
        let reachedError = await waitUntil(timeoutSeconds: 2.0) {
            deploySession.status == .programError
        }
        #expect(reachedError)
        #expect(deploySession.lastErrorExcerpt == "Deploy failed")

        // Feed OSC 7501 clear and verify clean recovery to running
        deploySession.terminal.feed(Data("\u{1B}]7501;state=clear\u{1B}\\".utf8))
        let cleared = await waitUntil(timeoutSeconds: 2.0) {
            deploySession.status == .running
        }
        #expect(cleared)
        #expect(deploySession.programStatus == nil)
        #expect(deploySession.lastErrorExcerpt == nil)
    }

    @MainActor
    private func waitUntil(timeoutSeconds: TimeInterval, condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    @Test("libghostty-vt decodes OSC 9;4 progress bar reports across all states")
    func decodesOsc94ProgressReports() throws {
        final class ProgressLog: @unchecked Sendable {
            private let lock = NSLock()
            private var entries: [TerminalProgress?] = []
            func append(_ item: TerminalProgress?) {
                lock.lock()
                entries.append(item)
                lock.unlock()
            }
            var snapshot: [TerminalProgress?] {
                lock.lock()
                defer { lock.unlock() }
                return entries
            }
        }

        let engine = try GhosttyTerminalEngine(cols: 80, rows: 24)
        let log = ProgressLog()
        engine.setProgressReportHandler { progress in
            log.append(progress)
        }

        // 1=set (42%), 4=pause (50%), 2=error (75%), 3=indeterminate, 0=remove
        let payload = [
            "\u{1B}]9;4;1;42\u{07}",
            "\u{1B}]9;4;4;50\u{1B}\\",
            "\u{1B}]9;4;2;75\u{07}",
            "\u{1B}]9;4;3\u{07}",
            "\u{1B}]9;4;0\u{07}",
        ].joined()
        engine.feed(Data(payload.utf8))

        let received = log.snapshot
        #expect(received.count == 5)
        #expect(received[0] == TerminalProgress(state: .set, progress: 42))
        #expect(received[1] == TerminalProgress(state: .pause, progress: 50))
        #expect(received[2] == TerminalProgress(state: .error, progress: 75))
        #expect(received[3] == TerminalProgress(state: .indeterminate, progress: nil))
        #expect(received[4] == nil)
    }

    @MainActor
    @Test("Live ProcessSession surfaces OSC 9;4 progress and clears on remove or exit")
    func liveSessionOsc94ProgressLifecycle() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prorab-osc94-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let procfileURL = dir.appendingPathComponent("Procfile")
        try "build: printf '\\033]9;4;1;65\\007'; read _; printf '\\033]9;4;4;60\\007'; read _; printf '\\033]9;4;2;80\\007'; read _; printf '\\033]9;4;0\\007'; sleep 10\n"
            .write(to: procfileURL, atomically: true, encoding: .utf8)

        let workspace = WorkspaceState(spawnsProcesses: true, shell: "/bin/sh", logsDirectory: nil)
        defer { workspace.stopAllProcessesSynchronously() }

        let project = try #require(workspace.addProject(url: procfileURL))
        workspace.runProject(id: project.id)
        let sel = ProcessSelection(projectID: project.id, entryID: "build")
        let session = try #require(workspace.session(for: sel))

        let sawProgress = await waitUntil(timeoutSeconds: 3.0) {
            session.terminalProgress == TerminalProgress(state: .set, progress: 65) && session.status == .running
        }
        #expect(sawProgress)

        session.sendPaste("\n")
        let sawPaused = await waitUntil(timeoutSeconds: 3.0) {
            session.terminalProgress == TerminalProgress(state: .pause, progress: 60)
                && session.status == .needsAttention(kind: .none)
        }
        #expect(sawPaused)

        session.sendPaste("\n")
        let sawError = await waitUntil(timeoutSeconds: 3.0) {
            session.terminalProgress == TerminalProgress(state: .error, progress: 80)
                && session.status == .programError
        }
        #expect(sawError)

        session.sendPaste("\n")
        let sawCleared = await waitUntil(timeoutSeconds: 3.0) {
            session.terminalProgress == nil && session.status == .running
        }
        #expect(sawCleared)
    }
}
