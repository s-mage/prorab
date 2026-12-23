import Foundation
import Testing
@testable import VilicusCore

@MainActor
@Test func addDeduplicatesAndRemovesProjects() {
    let state = WorkspaceState()
    let procfileURL = URL(fileURLWithPath: "/tmp/demo-app/Procfile")
    let duplicateURL = URL(fileURLWithPath: "/tmp/demo-app/../demo-app/Procfile")

    let first = state.addProject(url: procfileURL)
    let duplicate = state.addProject(url: duplicateURL)

    #expect(first != nil)
    #expect(duplicate == nil)
    #expect(state.projects.count == 1)
    #expect(first?.displayName == "demo-app")

    let devURL = URL(fileURLWithPath: "/tmp/demo-app/Procfile.dev")
    let dev = state.addProject(url: devURL)
    #expect(dev?.displayName == "demo-app")
    #expect(state.projects.count == 2)

    if let id = first?.id {
        state.removeProject(id: id)
    }
    #expect(state.projects.count == 1)
    #expect(state.projects.first?.fileName == "Procfile.dev")
    #expect(state.lastRemovedProject?.project.id == first?.id)

    state.undoLastRemoval()
    #expect(state.projects.count == 2)
    #expect(state.projects.first?.id == first?.id)
    #expect(state.lastRemovedProject == nil)
}

@MainActor
@Test func runProjectSpawnsLiveInteractiveTerminalSessions() async throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("vilicus-live-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let procfileURL = dir.appendingPathComponent("Procfile.dev")
    try "echoer: printf 'BOOT_OK\\n'; read x; printf 'REPLY:%s\\n' \"$x\"\n".write(
        to: procfileURL,
        atomically: true,
        encoding: .utf8
    )

    let state = WorkspaceState(spawnsProcesses: true, shell: "/bin/sh", logsDirectory: dir)
    defer { state.stopAllProcessesSynchronously() }

    let project = try #require(state.addProject(url: procfileURL))
    state.runProject(id: project.id)

    let selection = try #require(state.selectedProcess)
    let session = try #require(state.session(for: selection))

    // Wait for BOOT_OK to appear in libghostty-vt's rendered snapshot.
    let deadline1 = Date().addingTimeInterval(4)
    var sawBoot = false
    while Date() < deadline1 {
        let text = session.snapshot().grid
            .map { row in row.map { $0.text.isEmpty ? " " : $0.text }.joined() }
            .joined(separator: "\n")
        if text.contains("BOOT_OK") {
            sawBoot = true
            break
        }
        try await Task.sleep(for: .milliseconds(25))
    }
    #expect(sawBoot == true)

    // Type input into the live terminal via paste/key encoding and verify output + exit.
    session.sendPaste("hello-vilicus\n")

    let deadline2 = Date().addingTimeInterval(4)
    var sawReply = false
    while Date() < deadline2 {
        let text = session.snapshot().grid
            .map { row in row.map { $0.text.isEmpty ? " " : $0.text }.joined() }
            .joined(separator: "\n")
        if text.contains("REPLY:hello-vilicus") && !session.isRunning {
            sawReply = true
            break
        }
        try await Task.sleep(for: .milliseconds(25))
    }
    #expect(sawReply == true)
    #expect(session.status == .exited(code: 0))
    #expect(session.logFileURL != nil)
}

@MainActor
@Test func stopRestartAndFullReloadManageProcessLifecycle() async throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("vilicus-lifecycle-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let procfileURL = dir.appendingPathComponent("Procfile")
    try "a: sleep 30\nb: sleep 30\n".write(to: procfileURL, atomically: true, encoding: .utf8)

    let state = WorkspaceState(spawnsProcesses: true, shell: "/bin/sh", logsDirectory: nil)
    defer { state.stopAllProcessesSynchronously() }

    let project = try #require(state.addProject(url: procfileURL))
    state.runProject(id: project.id)

    let selA = ProcessSelection(projectID: project.id, entryID: "a")
    let selB = ProcessSelection(projectID: project.id, entryID: "b")
    #expect(state.status(for: selA) == .running)
    #expect(state.status(for: selB) == .running)
    #expect(state.allProcessesRunning(in: project.id) == true)

    // Step 6: stop single tab cleanly -> immediately enters .stopping, then finishes as .stopped (not .exited(130))
    state.stopProcess(selection: selA)
    #expect(state.status(for: selA) == .stopping)
    let stopDeadline = Date().addingTimeInterval(3)
    while Date() < stopDeadline && state.status(for: selA) != .stopped {
        try await Task.sleep(for: .milliseconds(25))
    }
    #expect(state.status(for: selA) == .stopped)
    #expect(state.status(for: selB) == .running)

    // Restart single tab -> back to .running
    state.restartProcess(selection: selA)
    #expect(state.status(for: selA) == .running)

    // Step 7: Full Reload — edit Procfile: keep `a`, remove `b`, add `c`
    try "a: sleep 30\nc: sleep 30\n".write(to: procfileURL, atomically: true, encoding: .utf8)
    state.reloadProject(id: project.id)

    let selC = ProcessSelection(projectID: project.id, entryID: "c")
    #expect(state.loadedProcesses[project.id]?.map(\.name) == ["a", "c"])
    #expect(state.session(for: selB) == nil)
    #expect(state.status(for: selA) == .running)
    #expect(state.status(for: selC) == .running)

    // Stop Project stops every tab in the project while preserving loaded tabs
    state.stopProject(id: project.id)
    let stopAllDeadline = Date().addingTimeInterval(3)
    while Date() < stopAllDeadline && state.hasRunningProcess(in: project.id) {
        try await Task.sleep(for: .milliseconds(25))
    }
    #expect(state.hasRunningProcess(in: project.id) == false)
    #expect(state.loadedProcesses[project.id]?.count == 2)

    // Start All / Stop All across projects
    state.runAllProjects()
    #expect(state.hasAnyRunningProcess == true)
    #expect(state.allProjectsRunning == true)

    state.stopAllProjects()
    let stopEverythingDeadline = Date().addingTimeInterval(3)
    while Date() < stopEverythingDeadline && state.hasAnyRunningProcess {
        try await Task.sleep(for: .milliseconds(25))
    }
    #expect(state.hasAnyRunningProcess == false)
    #expect(state.allProjectsRunning == false)
}

@MainActor
@Test func launchAndAddParseProcfilesWithoutStartingProcesses() throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("vilicus-preload-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let procfileURL = dir.appendingPathComponent("Procfile.dev")
    try "web: bin/rails s\njs: bun run build --watch\ncss: bun run build:css --watch\n".write(
        to: procfileURL,
        atomically: true,
        encoding: .utf8
    )

    let store = SavedProjectsStore(storageURL: dir.appendingPathComponent("projects.json"))
    let first = WorkspaceState(store: store, spawnsProcesses: true, logsDirectory: nil)
    let project = try #require(first.addProject(url: procfileURL))

    // Immediately listed without spawning anything.
    #expect(first.loadedProcesses[project.id]?.map(\.name) == ["web", "js", "css"])
    #expect(first.sessions.isEmpty)
    #expect(first.hasAnyRunningProcess == false)
    #expect(first.activeProcesses.isEmpty)

    // Simulated relaunch from saved store also lists processes without running them.
    let relaunched = WorkspaceState(store: store, spawnsProcesses: true, logsDirectory: nil)
    let reloadedProject = try #require(relaunched.projects.first)
    #expect(relaunched.loadedProcesses[reloadedProject.id]?.map(\.name) == ["web", "js", "css"])
    #expect(relaunched.sessions.isEmpty)
    #expect(relaunched.hasAnyRunningProcess == false)
    #expect(relaunched.activeProcesses.isEmpty)

    // Opening a never-started tab creates an idle session (not running) ready for Enter-to-start.
    let webSelection = ProcessSelection(projectID: reloadedProject.id, entryID: "web")
    relaunched.activateProcess(webSelection)
    let idleSession = try #require(relaunched.session(for: webSelection))
    #expect(idleSession.status == .stopped)
    #expect(relaunched.hasAnyRunningProcess == false)
    #expect(relaunched.allActivePanesShareOneProject == true)
}
