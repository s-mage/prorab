import Foundation
import Testing
@testable import ProrabCore

@Suite("MultiPaneLayout")
struct MultiPaneLayoutTests {
    @Test("Computes balanced desktop grid for 1 through 6 panes")
    func desktopGridShapes() {
        let g1 = TerminalGridLayout.compute(paneCount: 1, availableWidth: 1200, availableHeight: 800)
        #expect(g1.rows == [[0]])
        #expect(g1.needsVerticalScroll == false)

        let g2 = TerminalGridLayout.compute(paneCount: 2, availableWidth: 1200, availableHeight: 800)
        #expect(g2.rows == [[0, 1]])
        #expect(g2.needsVerticalScroll == false)

        let g3 = TerminalGridLayout.compute(paneCount: 3, availableWidth: 1200, availableHeight: 800)
        #expect(g3.rows == [[0, 1], [2]])
        #expect(g3.needsVerticalScroll == false)

        let g4 = TerminalGridLayout.compute(paneCount: 4, availableWidth: 1200, availableHeight: 800)
        #expect(g4.rows == [[0, 1], [2, 3]])
        #expect(g4.needsVerticalScroll == false)

        let g5 = TerminalGridLayout.compute(paneCount: 5, availableWidth: 1200, availableHeight: 800)
        #expect(g5.rows == [[0, 1, 2], [3, 4]])
        #expect(g5.needsVerticalScroll == false)

        let g6 = TerminalGridLayout.compute(paneCount: 6, availableWidth: 1200, availableHeight: 800)
        #expect(g6.rows == [[0, 1, 2], [3, 4, 5]])
        #expect(g6.needsVerticalScroll == false)
    }

    @Test("Clamps columns and enables vertical scrolling on narrow/short windows")
    func narrowWindowClampsAndScrolls() {
        // 600px wide fits only 1 column of >= 360px
        let narrow = TerminalGridLayout.compute(paneCount: 4, availableWidth: 600, availableHeight: 500)
        #expect(narrow.rows == [[0], [1], [2], [3]])
        #expect(narrow.needsVerticalScroll == true)
        #expect(narrow.rowHeight == 220)
    }

    @MainActor
    @Test("Manages ephemeral active slots, Cmd+Click append, project open, and non-destructive hide")
    func activeSlotInteractionsAndPersistence() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prorab-multipane-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let p1URL = dir.appendingPathComponent("Procfile.one")
        let p2URL = dir.appendingPathComponent("Procfile.two")
        try "web: sleep 30\njs: sleep 30\ncss: sleep 30\n".write(to: p1URL, atomically: true, encoding: .utf8)
        try "api: sleep 30\nworker: sleep 30\n".write(to: p2URL, atomically: true, encoding: .utf8)

        let store = SavedProjectsStore(storageURL: dir.appendingPathComponent("projects.json"))
        let state = WorkspaceState(store: store, spawnsProcesses: true, shell: "/bin/sh", logsDirectory: nil)
        defer { state.stopAllProcessesSynchronously() }

        let proj1 = try #require(state.addProject(url: p1URL))
        let proj2 = try #require(state.addProject(url: p2URL))
        state.runAllProjects()

        let web = ProcessSelection(projectID: proj1.id, entryID: "web")
        let js = ProcessSelection(projectID: proj1.id, entryID: "js")
        let css = ProcessSelection(projectID: proj1.id, entryID: "css")
        let api = ProcessSelection(projectID: proj2.id, entryID: "api")

        // Initial run opens first tab of first project.
        #expect(state.activeProcesses == [web])
        #expect(state.focusedProcess == web)

        // Cmd+Click appends `js` alongside `web` and focuses `js`.
        state.activateProcess(js, additive: true)
        #expect(state.activeProcesses == [web, js])
        #expect(state.focusedProcess == js)

        // Plain click on `css` replaces the focused slot (`js`), keeping `web` untouched.
        state.activateProcess(css, additive: false)
        #expect(state.activeProcesses == [web, css])
        #expect(state.focusedProcess == css)

        // Plain click on already-active `web` focuses `web` without duplicating or closing `css`.
        state.activateProcess(web, additive: false)
        #expect(state.activeProcesses == [web, css])
        #expect(state.focusedProcess == web)

        // Click project header opens all processes of proj1.
        state.activateProject(id: proj1.id, additive: false)
        #expect(state.activeProcesses == [web, js, css])

        // Cmd+Click proj2 header appends proj2's tabs.
        state.activateProject(id: proj2.id, additive: true)
        #expect(state.activeProcesses.count == 5)
        #expect(state.isPaneActive(api) == true)

        // Deactivate single pane (`js`) hides it WITHOUT killing the process!
        state.deactivateProcess(js)
        #expect(state.isPaneActive(js) == false)
        #expect(state.status(for: js) == .running)

        // Deactivate project (`proj1`) hides all proj1 panes WITHOUT killing their processes!
        state.toggleProjectPanes(id: proj1.id)
        #expect(state.hasActivePane(in: proj1.id) == false)
        #expect(state.hasRunningProcess(in: proj1.id) == true)
        #expect(state.activeProcesses.allSatisfy { $0.projectID == proj2.id })

        // Clicking proj1 again toggles all proj1 panes back open.
        state.toggleProjectPanes(id: proj1.id)
        #expect(state.activeProcesses == [web, js, css])

        // Active pane layout is ephemeral: a fresh WorkspaceState from the same store starts empty.
        let reloaded = WorkspaceState(store: store, spawnsProcesses: false, logsDirectory: nil)
        #expect(reloaded.projects.count == 2)
        #expect(reloaded.activeProcesses.isEmpty)
        #expect(reloaded.focusedProcess == nil)
    }

    @MainActor
    @Test("Cycles open panes, jumps by index, jumps to unhealthy processes, and zooms font size")
    func hotkeyNavigationAndZoom() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prorab-hotkeys-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let procfileURL = dir.appendingPathComponent("Procfile")
        try "ok: sleep 30\nfail1: exit 1\nfail2: exit 2\n".write(to: procfileURL, atomically: true, encoding: .utf8)

        let state = WorkspaceState(spawnsProcesses: true, shell: "/bin/sh", logsDirectory: nil)
        defer { state.stopAllProcessesSynchronously() }

        let project = try #require(state.addProject(url: procfileURL))
        state.runProject(id: project.id)
        state.activateProject(id: project.id)

        let ok = ProcessSelection(projectID: project.id, entryID: "ok")
        let fail1 = ProcessSelection(projectID: project.id, entryID: "fail1")
        let fail2 = ProcessSelection(projectID: project.id, entryID: "fail2")

        // Pane cycling (Cmd+] / Cmd+[) and direct index jump (Cmd+1..9)
        #expect(state.focusedProcess == ok)
        state.focusAdjacentPane(offset: 1)
        #expect(state.focusedProcess == fail1)
        state.focusAdjacentPane(offset: -1)
        #expect(state.focusedProcess == ok)
        state.focusAdjacentPane(offset: -1)
        #expect(state.focusedProcess == fail2)
        state.focusPane(at: 1)
        #expect(state.focusedProcess == fail1)
        state.focusLastPane()
        #expect(state.focusedProcess == fail2)

        // Wait for fail1 and fail2 to exit non-zero, then verify Cmd+Shift+E jump cycling.
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline && state.unhealthyProcesses.count < 2 {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(state.unhealthyProcesses == [fail1, fail2])

        state.deactivateAllPanes()
        #expect(state.focusNextUnhealthyProcess() == fail1)
        #expect(state.focusedProcess == fail1)
        #expect(state.focusNextUnhealthyProcess() == fail2)
        #expect(state.focusedProcess == fail2)
        #expect(state.focusNextUnhealthyProcess() == fail1)

        // Font zoom clamping (Cmd+= / Cmd+- / Cmd+0)
        #expect(state.terminalFontSize == WorkspaceState.defaultTerminalFontSize)
        state.increaseTerminalFontSize()
        #expect(state.terminalFontSize == WorkspaceState.defaultTerminalFontSize + 1.0)
        state.resetTerminalFontSize()
        #expect(state.terminalFontSize == WorkspaceState.defaultTerminalFontSize)
        for _ in 0..<40 { state.decreaseTerminalFontSize() }
        #expect(state.terminalFontSize == WorkspaceState.minTerminalFontSize)
        for _ in 0..<40 { state.increaseTerminalFontSize() }
        #expect(state.terminalFontSize == WorkspaceState.maxTerminalFontSize)
    }

    @MainActor
    @Test("Undoes accidental tab replacement and walks through interleaved project and tab history")
    func multiStepUndoRedoAcrossProjectsAndTabs() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prorab-undo-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let projAURL = dir.appendingPathComponent("Procfile.alpha")
        let projBURL = dir.appendingPathComponent("Procfile.beta")
        try "web: sleep 30\njs: sleep 30\ncss: sleep 30\ntg: sleep 30\n".write(to: projAURL, atomically: true, encoding: .utf8)
        try "api: sleep 30\nworker: sleep 30\njobs: sleep 30\n".write(to: projBURL, atomically: true, encoding: .utf8)

        let store = SavedProjectsStore(storageURL: dir.appendingPathComponent("projects.json"))
        let state = WorkspaceState(store: store, spawnsProcesses: true, shell: "/bin/sh", logsDirectory: nil)
        defer { state.stopAllProcessesSynchronously() }

        let projA = try #require(state.addProject(url: projAURL))
        state.runProject(id: projA.id)

        let web = ProcessSelection(projectID: projA.id, entryID: "web")
        let js = ProcessSelection(projectID: projA.id, entryID: "js")
        let css = ProcessSelection(projectID: projA.id, entryID: "css")
        let tg = ProcessSelection(projectID: projA.id, entryID: "tg")

        // Build multi-pane layout [web, js, css] with `js` focused.
        state.activateProcess(js, additive: true)
        state.activateProcess(css, additive: true)
        state.focusProcess(js)
        #expect(state.activeProcesses == [web, js, css])
        #expect(state.focusedProcess == js)

        // Primary use case: user meant Cmd+Click `tg` but plain-clicked `tg`, replacing `js`.
        state.activateProcess(tg, additive: false)
        #expect(state.activeProcesses == [web, tg, css])
        #expect(state.focusedProcess == tg)
        #expect(state.undoMenuTitle == "Undo Switch Tab")

        // Cmd+Z restores [web, js, css] with `js` focused while keeping processes running.
        #expect(state.undo() == true)
        #expect(state.activeProcesses == [web, js, css])
        #expect(state.focusedProcess == js)
        #expect(state.status(for: js) == .running)
        #expect(state.status(for: tg) == .running)
        #expect(state.redoMenuTitle == "Redo Switch Tab")

        // No-op click on already-focused tab must not clear redoStack or push a duplicate entry.
        state.activateProcess(js, additive: false)
        #expect(state.canRedo == true)

        // Now user does what they meant: Cmd+Click `tg` appends alongside [web, js, css].
        state.activateProcess(tg, additive: true)
        #expect(state.activeProcesses == [web, js, css, tg])
        #expect(state.focusedProcess == tg)
        #expect(state.canRedo == false)

        // Interleaved history: add project B, remove project A, and mess around with B's tabs.
        let projB = try #require(state.addProject(url: projBURL))
        let api = ProcessSelection(projectID: projB.id, entryID: "api")
        let worker = ProcessSelection(projectID: projB.id, entryID: "worker")
        let jobs = ProcessSelection(projectID: projB.id, entryID: "jobs")

        state.removeProject(id: projA.id)
        #expect(state.projects.map(\.id) == [projB.id])
        #expect(state.activeProcesses.isEmpty)
        #expect(state.lastRemovedProject?.project.id == projA.id)

        state.activateProcess(api, additive: false)
        state.activateProcess(worker, additive: true)
        state.activateProcess(jobs, additive: false) // replaces `worker`
        state.deactivateProcess(api) // closes `api`, leaving `[jobs]`
        #expect(state.activeProcesses == [jobs])
        #expect(state.focusedProcess == jobs)

        // Walk back step-by-step across tabs, project removal, and project addition.
        #expect(state.undo() == true) // Undo Close Pane -> [api, jobs]
        #expect(state.activeProcesses == [api, jobs])
        #expect(state.focusedProcess == jobs)

        #expect(state.undo() == true) // Undo Switch Tab -> [api, worker]
        #expect(state.activeProcesses == [api, worker])
        #expect(state.focusedProcess == worker)

        #expect(state.undo() == true) // Undo Open Tab -> [api]
        #expect(state.activeProcesses == [api])
        #expect(state.focusedProcess == api)

        #expect(state.undo() == true) // Undo Open Tab -> []
        #expect(state.activeProcesses.isEmpty)
        #expect(state.focusedProcess == nil)

        #expect(state.undo() == true) // Undo Remove alpha -> [projA, projB] & [web, js, css, tg]
        #expect(state.projects.map(\.id) == [projA.id, projB.id])
        #expect(state.activeProcesses == [web, js, css, tg])
        #expect(state.focusedProcess == tg)
        #expect(state.lastRemovedProject == nil)
        #expect(try store.load().map(\.id) == [projA.id, projB.id])

        #expect(state.undo() == true) // Undo Add Project beta -> [projA]
        #expect(state.projects.map(\.id) == [projA.id])
        #expect(state.activeProcesses == [web, js, css, tg])
        #expect(try store.load().map(\.id) == [projA.id])

        // Redo walks back forward through project add, project remove, and tab changes.
        #expect(state.redo() == true) // Redo Add Project beta
        #expect(state.projects.map(\.id) == [projA.id, projB.id])

        #expect(state.redo() == true) // Redo Remove alpha
        #expect(state.projects.map(\.id) == [projB.id])
        #expect(state.activeProcesses.isEmpty)

        #expect(state.redo() == true) // Redo Open Tab api
        #expect(state.activeProcesses == [api])
    }

    @MainActor
    @Test("Tab undo preserves reloaded Procfile entries and filters removed entries cleanly")
    func tabUndoAfterProcfileReload() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prorab-undo-reload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let procfileURL = dir.appendingPathComponent("Procfile")
        try "web: echo web\njs: echo js\n".write(to: procfileURL, atomically: true, encoding: .utf8)

        let state = WorkspaceState(spawnsProcesses: false, logsDirectory: nil)
        let proj = try #require(state.addProject(url: procfileURL))
        let web = ProcessSelection(projectID: proj.id, entryID: "web")
        let js = ProcessSelection(projectID: proj.id, entryID: "js")
        let css = ProcessSelection(projectID: proj.id, entryID: "css")

        state.activateProcess(web)
        state.activateProcess(js, additive: true)
        #expect(state.activeProcesses == [web, js])

        // Edit Procfile to replace `js` with `css` and reload.
        try "web: echo web\ncss: echo css\n".write(to: procfileURL, atomically: true, encoding: .utf8)
        state.reloadProject(id: proj.id)
        #expect(state.loadedProcesses[proj.id]?.map(\.name) == ["web", "css"])
        #expect(state.activeProcesses == [web])

        // Mistaken plain-click on `css` replaces `web`, then undo restores `[web]` without reverting Procfile.
        state.activateProcess(css, additive: false)
        #expect(state.activeProcesses == [css])

        #expect(state.undo() == true)
        #expect(state.activeProcesses == [web])
        #expect(state.loadedProcesses[proj.id]?.map(\.name) == ["web", "css"])

        // Banner undoLastRemoval also still works even if user navigated tabs after removal.
        let otherURL = dir.appendingPathComponent("Procfile.other")
        try "worker: echo w\n".write(to: otherURL, atomically: true, encoding: .utf8)
        let other = try #require(state.addProject(url: otherURL))
        let worker = ProcessSelection(projectID: other.id, entryID: "worker")

        state.removeProject(id: proj.id)
        state.activateProcess(worker)
        state.undoLastRemoval()
        #expect(state.projects.map(\.id) == [proj.id, other.id])
        #expect(state.lastRemovedProject == nil)
    }
}
