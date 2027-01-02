import Foundation
import Observation

/// Identifies a specific parsed process tab inside a project.
public struct ProcessSelection: Hashable, Sendable {
    public let projectID: UUID
    public let entryID: String

    public init(projectID: UUID, entryID: String) {
        self.projectID = projectID
        self.entryID = entryID
    }
}

/// Snapshot kept so removing a project is immediately reversible (Undo).
public struct RemovedProjectSnapshot: Equatable, Sendable {
    public let project: ProjectEntry
    public let index: Int
    public let loadedProcesses: [ProcfileEntry]?
    public let parseIssues: [ProcfileIssue]?
    public let loadError: String?
    public let previousSelection: ProcessSelection?
}

/// Central observable state shared by SwiftUI views.
/// Observation framework reference:
/// https://developer.apple.com/documentation/observation
@Observable
@MainActor
public final class WorkspaceState {
    public private(set) var projects: [ProjectEntry] = []
    public private(set) var loadedProcesses: [UUID: [ProcfileEntry]] = [:]
    public private(set) var sessions: [ProcessSelection: ProcessSession] = [:]
    public private(set) var parseIssues: [UUID: [ProcfileIssue]] = [:]
    public private(set) var loadErrors: [UUID: String] = [:]
    public private(set) var lastRemovedProject: RemovedProjectSnapshot?

    /// Ephemeral ordered list of currently visible terminal panes (never persisted across restarts).
    public private(set) var activeProcesses: [ProcessSelection] = []

    /// Currently focused terminal pane (receives keyboard focus and is replaced by plain sidebar click).
    public var focusedProcess: ProcessSelection? {
        didSet {
            if let focusedProcess, focusedProcess != oldValue {
                sessions[focusedProcess]?.acknowledgeProgramStatus()
            }
        }
    }

    /// Monotonic counter bumped whenever the user explicitly activates or focuses a pane so the
    /// mounted `TerminalNSView` reliably claims AppKit keyboard focus even if already selected.
    public private(set) var focusRequestToken: UInt64 = 0

    private struct WorkspaceHistoryEntry: Equatable {
        let actionName: String
        let projects: [ProjectEntry]
        let loadedProcesses: [UUID: [ProcfileEntry]]
        let parseIssues: [UUID: [ProcfileIssue]]
        let loadErrors: [UUID: String]
        let activeProcesses: [ProcessSelection]
        let focusedProcess: ProcessSelection?
    }

    private static let maxHistoryCount = 100
    private var undoStack: [WorkspaceHistoryEntry] = []
    private var redoStack: [WorkspaceHistoryEntry] = []
    private var isApplyingHistory = false

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoActionName: String? { undoStack.last?.actionName }
    public var redoActionName: String? { redoStack.last?.actionName }

    public var undoMenuTitle: String {
        if let name = undoActionName {
            return "Undo \(name)"
        }
        return "Undo"
    }

    public var redoMenuTitle: String {
        if let name = redoActionName {
            return "Redo \(name)"
        }
        return "Redo"
    }

    /// Terminal font size shared across panes (`Cmd+=` / `Cmd+-` / `Cmd+0`).
    public static let defaultTerminalFontSize: Double = 12.5
    public static let minTerminalFontSize: Double = 9.0
    public static let maxTerminalFontSize: Double = 28.0
    public private(set) var terminalFontSize: Double = WorkspaceState.defaultTerminalFontSize

    /// Active light/dark color scheme synced from macOS appearance; drives terminal themes live.
    public private(set) var colorScheme: TerminalColorScheme = .light

    public var terminalTheme: TerminalTheme {
        TerminalTheme.defaultTheme(for: colorScheme)
    }

    /// Backwards-compatible alias for the focused pane. Setting it opens/focuses that single slot.
    public var selectedProcess: ProcessSelection? {
        get { focusedProcess }
        set {
            if let newValue {
                activateProcess(newValue, additive: false)
            } else {
                deactivateAllPanes()
            }
        }
    }

    public var storageError: String?

    private let store: SavedProjectsStore?
    private let spawnsProcesses: Bool
    private let shell: String
    private let logsDirectory: URL?
    /// Per-Procfile set of process entry IDs learned to speak `sd_notify(3)`, persisted via `SavedProjectsStore`.
    private var sdNotifyProcessesByProcfile: [String: Set<String>] = [:]

    public init(
        store: SavedProjectsStore? = nil,
        projects: [ProjectEntry] = [],
        spawnsProcesses: Bool = true,
        shell: String = PtySession.defaultShell(),
        logsDirectory: URL? = RollingLogWriter.defaultLogsDirectory,
        colorScheme: TerminalColorScheme = .light
    ) {
        self.store = store
        self.spawnsProcesses = spawnsProcesses
        self.shell = shell
        self.logsDirectory = logsDirectory
        self.colorScheme = colorScheme
        if let store, projects.isEmpty {
            do {
                let record = try store.loadRecord()
                self.projects = record.projects
                self.sdNotifyProcessesByProcfile = record.sdNotifyProcesses.mapValues(Set.init)
            } catch {
                self.projects = []
                self.storageError = "Could not load saved projects: \(error.localizedDescription)"
            }
        } else {
            self.projects = projects
        }

        // Parse existing Procfiles on launch so all processes are listed right away without running them.
        loadAllProjectDefinitions()
    }

    // MARK: - Project List

    /// Adds a Procfile URL unless an entry with the same standardized path is already present.
    @discardableResult
    public func addProject(url: URL) -> ProjectEntry? {
        var added: ProjectEntry?
        recordUndoableChange(actionName: "Add Project") {
            if let entry = appendIfUnique(url: url) {
                added = entry
                lastRemovedProject = nil
                loadProjectDefinition(id: entry.id)
                persist()
            }
        }
        return added
    }

    public func addProjects(urls: [URL]) {
        guard !urls.isEmpty else { return }
        let label = urls.count == 1 ? "Add Project" : "Add Projects"
        recordUndoableChange(actionName: label) {
            var addedIDs: [UUID] = []
            for url in urls {
                if let entry = appendIfUnique(url: url) {
                    addedIDs.append(entry.id)
                }
            }
            if !addedIDs.isEmpty {
                lastRemovedProject = nil
                for id in addedIDs {
                    loadProjectDefinition(id: id)
                }
                persist()
            }
        }
    }

    /// Reads and parses a project's Procfile so its process tabs appear in the sidebar without
    /// launching any commands or altering active panes.
    public func loadProjectDefinition(id: UUID) {
        guard let project = projects.first(where: { $0.id == id }) else { return }
        guard project.fileExists else { return }

        do {
            let result = try ProcfileParser.parse(contentsOf: project.procfileURL)
            loadedProcesses[id] = result.entries
            parseIssues[id] = result.issues
            loadErrors[id] = nil
        } catch {
            loadErrors[id] = "Failed to read \(project.fileName): \(error.localizedDescription)"
        }
    }

    public func loadAllProjectDefinitions() {
        for project in projects {
            loadProjectDefinition(id: project.id)
        }
    }

    public func removeProject(id: UUID) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else {
            return
        }
        let projectName = projects[index].displayName
        recordUndoableChange(actionName: "Remove \(projectName)") {
            let project = projects.remove(at: index)
            let savedSelection = selectedProcess?.projectID == id ? selectedProcess : nil
            lastRemovedProject = RemovedProjectSnapshot(
                project: project,
                index: index,
                loadedProcesses: loadedProcesses[id],
                parseIssues: parseIssues[id],
                loadError: loadErrors[id],
                previousSelection: savedSelection
            )

            teardownProjectSessions(id: id)
            loadedProcesses[id] = nil
            parseIssues[id] = nil
            loadErrors[id] = nil
            deactivateProject(id: id)
            persist()
        }
    }

    /// Walks back one step across workspace project and tab/pane history (`Cmd+Z`).
    @discardableResult
    public func undo() -> Bool {
        guard let target = undoStack.popLast() else { return false }
        let current = captureHistoryState(actionName: target.actionName)
        redoStack.append(current)
        if redoStack.count > Self.maxHistoryCount {
            redoStack.removeFirst(redoStack.count - Self.maxHistoryCount)
        }

        isApplyingHistory = true
        applyHistoryEntry(target)
        isApplyingHistory = false
        focusRequestToken &+= 1
        return true
    }

    /// Re-applies one undone step across workspace project and tab/pane history (`Cmd+Shift+Z`).
    @discardableResult
    public func redo() -> Bool {
        guard let target = redoStack.popLast() else { return false }
        let current = captureHistoryState(actionName: target.actionName)
        undoStack.append(current)
        if undoStack.count > Self.maxHistoryCount {
            undoStack.removeFirst(undoStack.count - Self.maxHistoryCount)
        }

        isApplyingHistory = true
        applyHistoryEntry(target)
        isApplyingHistory = false
        focusRequestToken &+= 1
        return true
    }

    /// Restores the most recently removed project (used by the inline Undo banner).
    /// Delegates to `undo()` when that removal is at the top of the undo stack so history stays linear.
    public func undoLastRemoval() {
        guard let snapshot = lastRemovedProject else { return }

        if let top = undoStack.last,
           top.projects.contains(where: { $0.id == snapshot.project.id }),
           !projects.contains(where: { $0.id == snapshot.project.id })
        {
            _ = undo()
            return
        }

        recordUndoableChange(actionName: "Restore \(snapshot.project.displayName)") {
            lastRemovedProject = nil

            let insertIndex = min(snapshot.index, projects.count)
            if !projects.contains(where: { $0.procfilePath == snapshot.project.procfilePath }) {
                projects.insert(snapshot.project, at: insertIndex)
            }
            if let processes = snapshot.loadedProcesses {
                loadedProcesses[snapshot.project.id] = processes
            }
            if let issues = snapshot.parseIssues {
                parseIssues[snapshot.project.id] = issues
            }
            if let error = snapshot.loadError {
                loadErrors[snapshot.project.id] = error
            }
            if activeProcesses.isEmpty, let previous = snapshot.previousSelection {
                activateProcess(previous, additive: false)
            }
            persist()
        }
    }

    public func dismissUndoBanner() {
        lastRemovedProject = nil
    }

    /// Switches all existing and future terminal sessions to match the active macOS appearance.
    public func setColorScheme(_ newScheme: TerminalColorScheme) {
        guard newScheme != colorScheme else { return }
        colorScheme = newScheme
        let theme = terminalTheme
        for session in sessions.values {
            session.setTheme(theme)
        }
    }

    // MARK: - Project Lifecycle (Run / Stop / Reload & Restart)

    /// Re-reads the project's Procfile from disk, syncs its tabs, and starts any stopped or new
    /// processes (leaving already-running unchanged processes untouched).
    public func runProject(id: UUID) {
        syncProjectFromDisk(id: id, restartUnchanged: false)
    }

    public func runAllProjects() {
        for project in projects {
            runProject(id: project.id)
        }
    }

    public func stopAllProjects() {
        for project in projects {
            stopProject(id: project.id)
        }
    }

    /// Gracefully stops all running processes in the project while keeping tabs & scrollback visible.
    public func stopProject(id: UUID) {
        for (selection, session) in sessions where selection.projectID == id {
            if session.isRunning {
                session.stop()
            }
        }
    }

    /// Re-reads the `Procfile` from disk, stops & removes deleted processes, updates changed commands,
    /// and restarts every process in the project inside a brand-new login shell session.
    public func restartProject(id: UUID) {
        syncProjectFromDisk(id: id, restartUnchanged: true)
    }

    /// Alias kept for callers/tests referencing full reload — re-reads Procfile and restarts all tabs.
    public func reloadProject(id: UUID) {
        syncProjectFromDisk(id: id, restartUnchanged: true)
    }

    private func syncProjectFromDisk(id: UUID, restartUnchanged: Bool) {
        guard let project = projects.first(where: { $0.id == id }) else { return }

        do {
            let result = try ProcfileParser.parse(contentsOf: project.procfileURL)
            let previousEntriesByID = Dictionary(
                uniqueKeysWithValues: (loadedProcesses[id] ?? []).map { ($0.id, $0) }
            )
            let newIDs = Set(result.entries.map(\.id))

            // 1. Stop and remove sessions for processes removed from the Procfile.
            var sdNotifyChanged = false
            for (selection, session) in sessions where selection.projectID == id && !newIDs.contains(selection.entryID) {
                session.stop()
                session.closeLog()
                sessions[selection] = nil
            }
            if var known = sdNotifyProcessesByProcfile[project.procfilePath] {
                let filtered = known.intersection(newIDs)
                if filtered != known {
                    known = filtered
                    sdNotifyProcessesByProcfile[project.procfilePath] = known.isEmpty ? nil : known
                    sdNotifyChanged = true
                }
            }

            loadedProcesses[id] = result.entries
            parseIssues[id] = result.issues
            loadErrors[id] = nil

            // Clear remembered sd_notify capability if an entry's command changed.
            for entry in result.entries {
                if let oldEntry = previousEntriesByID[entry.id], oldEntry.command != entry.command {
                    if clearKnownSdNotify(procfilePath: project.procfilePath, entryID: entry.id, shouldPersist: false) {
                        sdNotifyChanged = true
                    }
                }
            }
            if sdNotifyChanged {
                persist()
            }

            // 2. Start new entries, replace changed entries, and optionally restart unchanged ones.
            if spawnsProcesses {
                for entry in result.entries {
                    let selection = ProcessSelection(projectID: id, entryID: entry.id)
                    let oldEntry = previousEntriesByID[entry.id]

                    if let existingSession = sessions[selection] {
                        if oldEntry?.command != entry.command {
                            existingSession.stop()
                            existingSession.closeLog()
                            sessions[selection] = nil
                            createAndStartSession(project: project, entry: entry)
                        } else if restartUnchanged {
                            existingSession.restart(shell: shell)
                        } else if !existingSession.isRunning {
                            existingSession.start(shell: shell)
                        }
                    } else {
                        createAndStartSession(project: project, entry: entry)
                    }
                }
            }

            ensureSelection(in: id, entries: result.entries)
        } catch {
            loadErrors[id] = "Failed to read \(project.fileName): \(error.localizedDescription)"
        }
    }

    // MARK: - Per-Tab Lifecycle (Step 6)

    public func stopProcess(selection: ProcessSelection) {
        sessions[selection]?.stop()
    }

    public func restartProcess(selection: ProcessSelection) {
        guard let project = projects.first(where: { $0.id == selection.projectID }),
              let entry = loadedProcesses[project.id]?.first(where: { $0.id == selection.entryID })
        else {
            return
        }

        if let existing = sessions[selection] {
            existing.restart(shell: shell)
        } else if spawnsProcesses {
            createAndStartSession(project: project, entry: entry)
        }
    }

    // MARK: - Ephemeral Multi-Pane Layout (Step 9)

    /// Opens a process tab in the active pane grid.
    /// - `additive == false` (plain click): focuses the pane if already visible, otherwise replaces
    ///   the focused slot (or opens as the sole pane when none are active).
    /// - `additive == true` (`Cmd+Click`): appends the pane alongside existing active panes and focuses it.
    public func activateProcess(_ selection: ProcessSelection, additive: Bool = false) {
        let actionName: String
        if activeProcesses.contains(selection) {
            actionName = "Focus Pane"
        } else if additive || activeProcesses.isEmpty {
            actionName = "Open Tab"
        } else {
            actionName = "Switch Tab"
        }

        recordUndoableChange(actionName: actionName) {
            ensureIdleSessionIfNeeded(for: selection)

            if activeProcesses.contains(selection) {
                focusedProcess = selection
                return
            }

            if additive || activeProcesses.isEmpty {
                activeProcesses.append(selection)
                focusedProcess = selection
                return
            }

            if let focused = focusedProcess, let index = activeProcesses.firstIndex(of: focused) {
                activeProcesses[index] = selection
            } else {
                activeProcesses = [selection]
            }
            focusedProcess = selection
        }
        focusRequestToken &+= 1
    }

    /// Moves focus to an already-active pane (or activates it if not yet visible).
    public func focusProcess(_ selection: ProcessSelection) {
        if activeProcesses.contains(selection) {
            recordUndoableChange(actionName: "Focus Pane") {
                focusedProcess = selection
            }
            focusRequestToken &+= 1
        } else {
            activateProcess(selection, additive: false)
        }
    }

    /// Opens all loaded processes in a project in the active pane grid.
    /// - `additive == false` (plain click on project header): replaces the grid with all tabs in that project.
    /// - `additive == true` (`Cmd+Click` on project header): appends any not-yet-active tabs from that project.
    public func activateProject(id: UUID, additive: Bool = false) {
        guard let entries = loadedProcesses[id], !entries.isEmpty else { return }
        let projectSelections = entries.map { ProcessSelection(projectID: id, entryID: $0.id) }

        recordUndoableChange(actionName: "Open Project Panes") {
            for sel in projectSelections {
                ensureIdleSessionIfNeeded(for: sel)
            }

            if additive {
                for sel in projectSelections where !activeProcesses.contains(sel) {
                    activeProcesses.append(sel)
                }
                if focusedProcess == nil || !activeProcesses.contains(focusedProcess!) {
                    focusedProcess = projectSelections.first
                }
            } else {
                activeProcesses = projectSelections
                if let current = focusedProcess, projectSelections.contains(current) {
                    focusedProcess = current
                } else {
                    focusedProcess = projectSelections.first
                }
            }
        }
        focusRequestToken &+= 1
    }

    /// Toggles all panes of a project: hides them if any are currently visible, otherwise opens all of them.
    public func toggleProjectPanes(id: UUID, additive: Bool = false) {
        if hasActivePane(in: id) && !additive {
            deactivateProject(id: id)
        } else {
            activateProject(id: id, additive: additive)
        }
    }

    /// Hides an active pane without stopping its underlying process.
    public func deactivateProcess(_ selection: ProcessSelection) {
        guard let index = activeProcesses.firstIndex(of: selection) else { return }
        recordUndoableChange(actionName: "Close Pane") {
            activeProcesses.remove(at: index)

            if focusedProcess == selection {
                if activeProcesses.isEmpty {
                    focusedProcess = nil
                } else {
                    let nextIndex = min(index, activeProcesses.count - 1)
                    focusedProcess = activeProcesses[nextIndex]
                }
            }
        }
    }

    /// Hides all active panes belonging to a project without stopping its processes.
    public func deactivateProject(id: UUID) {
        recordUndoableChange(actionName: "Close Project Panes") {
            activeProcesses.removeAll { $0.projectID == id }
            if let focused = focusedProcess, !activeProcesses.contains(focused) {
                focusedProcess = activeProcesses.first
            }
        }
    }

    /// Hides all active panes without stopping any running processes.
    public func deactivateAllPanes() {
        recordUndoableChange(actionName: "Close All Panes") {
            activeProcesses.removeAll()
            focusedProcess = nil
        }
    }

    public func isPaneActive(_ selection: ProcessSelection) -> Bool {
        activeProcesses.contains(selection)
    }

    public func hasActivePane(in projectID: UUID) -> Bool {
        activeProcesses.contains { $0.projectID == projectID }
    }

    /// True when all currently open panes belong to the same project (so headers don't need to repeat the project name).
    public var allActivePanesShareOneProject: Bool {
        guard let firstProject = activeProcesses.first?.projectID else { return true }
        return activeProcesses.allSatisfy { $0.projectID == firstProject }
    }

    public var focusedProjectID: UUID? {
        focusedProcess?.projectID
    }

    /// Moves focus forward or backward through currently open panes (wrapping around).
    public func focusAdjacentPane(offset: Int) {
        guard !activeProcesses.isEmpty else { return }
        recordUndoableChange(actionName: "Focus Pane") {
            guard let focused = focusedProcess, let current = activeProcesses.firstIndex(of: focused) else {
                focusedProcess = activeProcesses.first
                return
            }
            let count = activeProcesses.count
            let next = ((current + offset) % count + count) % count
            focusedProcess = activeProcesses[next]
        }
        focusRequestToken &+= 1
    }

    /// Focuses the 0-based open pane slot (used by `Cmd+1`...`Cmd+8`).
    public func focusPane(at index: Int) {
        guard activeProcesses.indices.contains(index) else { return }
        recordUndoableChange(actionName: "Focus Pane") {
            focusedProcess = activeProcesses[index]
        }
        focusRequestToken &+= 1
    }

    /// Focuses the last open pane (used by `Cmd+9`, matching macOS browsers and terminals).
    public func focusLastPane() {
        guard let last = activeProcesses.last else { return }
        recordUndoableChange(actionName: "Focus Pane") {
            focusedProcess = last
        }
        focusRequestToken &+= 1
    }

    /// All processes currently needing attention (`ERR[n]`, OSC 7501 `blocked`/`error`,
    /// or non-zero `EXITED[code]`) in sidebar display order.
    public var unhealthyProcesses: [ProcessSelection] {
        var result: [ProcessSelection] = []
        for project in projects {
            for entry in loadedProcesses[project.id] ?? [] {
                let selection = ProcessSelection(projectID: project.id, entryID: entry.id)
                if status(for: selection).isUnhealthy {
                    result.append(selection)
                }
            }
        }
        return result
    }

    /// Cycles focus to the next unhealthy process (`ERR[n]` or non-zero `EXITED[code]`),
    /// opening its pane if it is not already visible.
    @discardableResult
    public func focusNextUnhealthyProcess() -> ProcessSelection? {
        let unhealthy = unhealthyProcesses
        guard !unhealthy.isEmpty else { return nil }

        let target: ProcessSelection
        if let focused = focusedProcess, let index = unhealthy.firstIndex(of: focused) {
            target = unhealthy[(index + 1) % unhealthy.count]
        } else {
            target = unhealthy[0]
        }

        activateProcess(target, additive: false)
        return target
    }

    public func increaseTerminalFontSize() {
        terminalFontSize = min(Self.maxTerminalFontSize, terminalFontSize + 1.0)
    }

    public func decreaseTerminalFontSize() {
        terminalFontSize = max(Self.minTerminalFontSize, terminalFontSize - 1.0)
    }

    public func resetTerminalFontSize() {
        terminalFontSize = Self.defaultTerminalFontSize
    }

    public func details(for selection: ProcessSelection) -> (project: ProjectEntry, entry: ProcfileEntry)? {
        guard let project = projects.first(where: { $0.id == selection.projectID }),
              let entry = loadedProcesses[project.id]?.first(where: { $0.id == selection.entryID })
        else {
            return nil
        }
        return (project, entry)
    }

    // MARK: - Queries & Shutdown

    public func session(for selection: ProcessSelection) -> ProcessSession? {
        sessions[selection]
    }

    public func status(for selection: ProcessSelection) -> ProcessStatus {
        sessions[selection]?.status ?? .stopped
    }

    public var hasAnyRunningProcess: Bool {
        sessions.values.contains(where: \.isRunning)
    }

    public var allProjectsRunning: Bool {
        !projects.isEmpty && projects.allSatisfy { allProcessesRunning(in: $0.id) }
    }

    public func hasRunningProcess(in projectID: UUID) -> Bool {
        sessions.contains { key, session in
            key.projectID == projectID && session.isRunning
        }
    }

    public func allProcessesRunning(in projectID: UUID) -> Bool {
        guard let entries = loadedProcesses[projectID], !entries.isEmpty else {
            return false
        }
        return entries.allSatisfy { entry in
            sessions[ProcessSelection(projectID: projectID, entryID: entry.id)]?.isRunning == true
        }
    }

    public func selectedDetails() -> (project: ProjectEntry, entry: ProcfileEntry)? {
        guard let focusedProcess else { return nil }
        return details(for: focusedProcess)
    }

    /// Synchronously stops every running process group across all projects.
    /// Called from `applicationWillTerminate` so quitting Prorab leaves zero orphan processes.
    public func stopAllProcessesSynchronously() {
        for session in sessions.values {
            session.stopSynchronously()
            session.closeLog()
        }
        sessions.removeAll()
    }

    // MARK: - History Helpers

    private func captureHistoryState(actionName: String) -> WorkspaceHistoryEntry {
        WorkspaceHistoryEntry(
            actionName: actionName,
            projects: projects,
            loadedProcesses: loadedProcesses,
            parseIssues: parseIssues,
            loadErrors: loadErrors,
            activeProcesses: activeProcesses,
            focusedProcess: focusedProcess
        )
    }

    private func recordUndoableChange(actionName: String, _ mutation: () -> Void) {
        guard !isApplyingHistory else {
            mutation()
            return
        }

        let before = captureHistoryState(actionName: actionName)
        let beforeProjects = projects
        let beforeActive = activeProcesses
        let beforeFocused = focusedProcess

        isApplyingHistory = true
        mutation()
        isApplyingHistory = false

        let changed = (projects != beforeProjects)
            || (activeProcesses != beforeActive)
            || (focusedProcess != beforeFocused)
        guard changed else { return }

        undoStack.append(before)
        if undoStack.count > Self.maxHistoryCount {
            undoStack.removeFirst(undoStack.count - Self.maxHistoryCount)
        }
        redoStack.removeAll()
    }

    private func applyHistoryEntry(_ target: WorkspaceHistoryEntry) {
        let previousProjectIDs = Set(projects.map(\.id))
        let targetProjectIDs = Set(target.projects.map(\.id))
        let projectsChanged = (projects != target.projects)

        if projectsChanged {
            let removedIDs = previousProjectIDs.subtracting(targetProjectIDs)
            for id in removedIDs {
                teardownProjectSessions(id: id)
                loadedProcesses[id] = nil
                parseIssues[id] = nil
                loadErrors[id] = nil
            }

            projects = target.projects

            let addedIDs = targetProjectIDs.subtracting(previousProjectIDs)
            for id in addedIDs {
                if let processes = target.loadedProcesses[id] {
                    loadedProcesses[id] = processes
                } else {
                    loadProjectDefinition(id: id)
                }
                parseIssues[id] = target.parseIssues[id]
                loadErrors[id] = target.loadErrors[id]
            }

            if let removed = lastRemovedProject, targetProjectIDs.contains(removed.project.id) {
                lastRemovedProject = nil
            }

            persist()
        }

        let validActive = target.activeProcesses.filter { selection in
            guard targetProjectIDs.contains(selection.projectID) else { return false }
            if let entries = loadedProcesses[selection.projectID] {
                return entries.contains { $0.id == selection.entryID }
            }
            return false
        }

        for selection in validActive {
            ensureIdleSessionIfNeeded(for: selection)
        }

        activeProcesses = validActive
        if let targetFocused = target.focusedProcess, validActive.contains(targetFocused) {
            focusedProcess = targetFocused
        } else {
            focusedProcess = validActive.first
        }
    }

    // MARK: - Private Helpers

    /// Ensures an idle `ProcessSession` exists when opening a never-started tab as an active pane
    /// so `TerminalNSView` mounts immediately and pressing `Enter` starts the process uniformly.
    private func ensureIdleSessionIfNeeded(for selection: ProcessSelection) {
        guard spawnsProcesses, sessions[selection] == nil else { return }
        guard let (project, entry) = details(for: selection) else { return }
        do {
            let procfilePath = project.procfilePath
            let entryID = entry.id
            let session = try ProcessSession(
                id: selection,
                projectName: project.displayName,
                entry: entry,
                workingDirectory: project.workingDirectory,
                logsDirectory: logsDirectory,
                theme: terminalTheme,
                knownSdNotify: isKnownSdNotify(procfilePath: procfilePath, entryID: entryID),
                onLearnSdNotify: { [weak self] in
                    self?.markKnownSdNotify(procfilePath: procfilePath, entryID: entryID)
                }
            )
            session.showNotRunningHint()
            sessions[selection] = session
        } catch {
            loadErrors[project.id] = "Failed to initialize terminal for \(entry.name): \(error.localizedDescription)"
        }
    }

    private func createAndStartSession(project: ProjectEntry, entry: ProcfileEntry) {
        let selection = ProcessSelection(projectID: project.id, entryID: entry.id)
        do {
            let procfilePath = project.procfilePath
            let entryID = entry.id
            let session = try ProcessSession(
                id: selection,
                projectName: project.displayName,
                entry: entry,
                workingDirectory: project.workingDirectory,
                logsDirectory: logsDirectory,
                theme: terminalTheme,
                knownSdNotify: isKnownSdNotify(procfilePath: procfilePath, entryID: entryID),
                onLearnSdNotify: { [weak self] in
                    self?.markKnownSdNotify(procfilePath: procfilePath, entryID: entryID)
                }
            )
            sessions[selection] = session
            session.start(shell: shell)
        } catch {
            loadErrors[project.id] = "Failed to initialize terminal for \(entry.name): \(error.localizedDescription)"
        }
    }

    private func isKnownSdNotify(procfilePath: String, entryID: String) -> Bool {
        sdNotifyProcessesByProcfile[procfilePath]?.contains(entryID) == true
    }

    private func markKnownSdNotify(procfilePath: String, entryID: String) {
        var set = sdNotifyProcessesByProcfile[procfilePath] ?? []
        guard set.insert(entryID).inserted else { return }
        sdNotifyProcessesByProcfile[procfilePath] = set
        persist()
    }

    @discardableResult
    private func clearKnownSdNotify(procfilePath: String, entryID: String, shouldPersist: Bool = true) -> Bool {
        guard var set = sdNotifyProcessesByProcfile[procfilePath], set.remove(entryID) != nil else {
            return false
        }
        sdNotifyProcessesByProcfile[procfilePath] = set.isEmpty ? nil : set
        if shouldPersist {
            persist()
        }
        return true
    }

    private func teardownProjectSessions(id: UUID) {
        let matchingKeys = sessions.keys.filter { $0.projectID == id }
        for key in matchingKeys {
            sessions[key]?.stop()
            sessions[key]?.closeLog()
            sessions[key] = nil
        }
    }

    private func ensureSelection(in projectID: UUID, entries: [ProcfileEntry]) {
        let validIDs = Set(entries.map(\.id))

        // Prune any active panes from this project whose entries were removed from the Procfile.
        activeProcesses.removeAll { sel in
            sel.projectID == projectID && !validIDs.contains(sel.entryID)
        }

        if let focused = focusedProcess, !activeProcesses.contains(focused) {
            focusedProcess = activeProcesses.first
        }

        if activeProcesses.isEmpty, let first = entries.first {
            let selection = ProcessSelection(projectID: projectID, entryID: first.id)
            activeProcesses = [selection]
            focusedProcess = selection
        }
    }

    private func appendIfUnique(url: URL) -> ProjectEntry? {
        let standardized = url.standardizedFileURL.path
        if projects.contains(where: { $0.procfilePath == standardized }) {
            return nil
        }
        let entry = ProjectEntry(procfilePath: standardized)
        projects.append(entry)
        return entry
    }

    private func persist() {
        guard let store else { return }
        do {
            let activePaths = Set(projects.map(\.procfilePath))
            let filteredSdNotify: [String: [String]] = sdNotifyProcessesByProcfile.reduce(into: [:]) { acc, pair in
                guard activePaths.contains(pair.key), !pair.value.isEmpty else { return }
                acc[pair.key] = pair.value.sorted()
            }
            try store.save(projects: projects, sdNotifyProcesses: filteredSdNotify)
            storageError = nil
        } catch {
            storageError = "Could not save projects: \(error.localizedDescription)"
        }
    }
}
