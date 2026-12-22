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
    public private(set) var parseIssues: [UUID: [ProcfileIssue]] = [:]
    public private(set) var loadErrors: [UUID: String] = [:]
    public private(set) var lastRemovedProject: RemovedProjectSnapshot?
    public var selectedProcess: ProcessSelection?
    public var storageError: String?

    private let store: SavedProjectsStore?

    public init(store: SavedProjectsStore? = nil, projects: [ProjectEntry] = []) {
        self.store = store
        if let store, projects.isEmpty {
            do {
                self.projects = try store.load()
            } catch {
                self.projects = []
                self.storageError = "Could not load saved projects: \(error.localizedDescription)"
            }
        } else {
            self.projects = projects
        }
    }

    /// Adds a Procfile URL unless an entry with the same standardized path is already present.
    @discardableResult
    public func addProject(url: URL) -> ProjectEntry? {
        let entry = appendIfUnique(url: url)
        if entry != nil {
            lastRemovedProject = nil
            persist()
        }
        return entry
    }

    public func addProjects(urls: [URL]) {
        var didChange = false
        for url in urls {
            if appendIfUnique(url: url) != nil {
                didChange = true
            }
        }
        if didChange {
            lastRemovedProject = nil
            persist()
        }
    }

    public func removeProject(id: UUID) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else {
            return
        }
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

        loadedProcesses[id] = nil
        parseIssues[id] = nil
        loadErrors[id] = nil
        if selectedProcess?.projectID == id {
            selectedProcess = nil
        }
        persist()
    }

    /// Restores the most recently removed project back to its original position and state.
    public func undoLastRemoval() {
        guard let snapshot = lastRemovedProject else { return }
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
        if selectedProcess == nil, let previous = snapshot.previousSelection {
            selectedProcess = previous
        }
        persist()
    }

    public func dismissUndoBanner() {
        lastRemovedProject = nil
    }

    /// Parses the project's Procfile and populates its tabs in the sidebar.
    /// In Step 5 this will also launch each parsed command in an interactive PTY.
    public func runProject(id: UUID) {
        guard let project = projects.first(where: { $0.id == id }) else {
            return
        }

        do {
            let result = try ProcfileParser.parse(contentsOf: project.procfileURL)
            loadedProcesses[id] = result.entries
            parseIssues[id] = result.issues
            loadErrors[id] = nil

            let selectionIsValidInProject = selectedProcess.map { selection in
                selection.projectID == id && result.entries.contains(where: { $0.id == selection.entryID })
            } ?? false

            if selectedProcess == nil || (selectedProcess?.projectID == id && !selectionIsValidInProject) {
                selectedProcess = result.entries.first.map {
                    ProcessSelection(projectID: id, entryID: $0.id)
                }
            }
        } catch {
            loadErrors[id] = "Failed to read \(project.fileName): \(error.localizedDescription)"
        }
    }

    public func runAllProjects() {
        for project in projects {
            runProject(id: project.id)
        }
    }

    public func selectedDetails() -> (project: ProjectEntry, entry: ProcfileEntry)? {
        guard let selectedProcess,
              let project = projects.first(where: { $0.id == selectedProcess.projectID }),
              let entry = loadedProcesses[project.id]?.first(where: { $0.id == selectedProcess.entryID })
        else {
            return nil
        }
        return (project, entry)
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
            try store.save(projects)
            storageError = nil
        } catch {
            storageError = "Could not save projects: \(error.localizedDescription)"
        }
    }
}
