import Foundation
import Testing
@testable import VilicusCore

private func makeTempStoreURL() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("vilicus-store-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("projects.json", isDirectory: false)
}

@Test func missingStoreFileLoadsEmptyArray() throws {
    let url = try makeTempStoreURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    let store = SavedProjectsStore(storageURL: url)
    #expect(try store.load().isEmpty)
}

@Test func storeRoundTripsProjects() throws {
    let url = try makeTempStoreURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    let store = SavedProjectsStore(storageURL: url)
    let projects = [
        ProjectEntry(procfilePath: "/tmp/app-one/Procfile"),
        ProjectEntry(procfilePath: "/tmp/app-two/Procfile.dev")
    ]

    try store.save(projects)
    let loaded = try store.load()
    #expect(loaded == projects)
}

@MainActor
@Test func workspacePersistsAddAndRemoveAcrossRestarts() throws {
    let url = try makeTempStoreURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    let store = SavedProjectsStore(storageURL: url)
    let firstSession = WorkspaceState(store: store)
    let added = firstSession.addProject(url: URL(fileURLWithPath: "/tmp/rails-app/Procfile"))
    firstSession.addProject(url: URL(fileURLWithPath: "/tmp/rails-app/Procfile"))
    #expect(firstSession.projects.count == 1)

    let secondSession = WorkspaceState(store: store)
    #expect(secondSession.projects == firstSession.projects)
    #expect(secondSession.storageError == nil)

    if let id = added?.id {
        secondSession.removeProject(id: id)
    }

    let thirdSession = WorkspaceState(store: store)
    #expect(thirdSession.projects.isEmpty)
}

@MainActor
@Test func corruptStoreSurfacesErrorWithoutCrashing() throws {
    let url = try makeTempStoreURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    try Data("{not valid json".utf8).write(to: url)
    let state = WorkspaceState(store: SavedProjectsStore(storageURL: url))
    #expect(state.projects.isEmpty)
    #expect(state.storageError != nil)
}

@MainActor
@Test func undoRemovalRestoresPersistedProjectAndLoadedState() throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("vilicus-undo-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let procfileURL = dir.appendingPathComponent("Procfile")
    try "web: bin/rails s\n".write(to: procfileURL, atomically: true, encoding: .utf8)

    let store = SavedProjectsStore(storageURL: dir.appendingPathComponent("projects.json"))
    let state = WorkspaceState(store: store, spawnsProcesses: false)
    let project = try #require(state.addProject(url: procfileURL))
    state.runProject(id: project.id)
    #expect(state.selectedDetails()?.entry.name == "web")

    state.removeProject(id: project.id)
    #expect(try store.load().isEmpty)
    #expect(state.selectedProcess == nil)

    state.undoLastRemoval()
    #expect(try store.load().count == 1)
    #expect(state.selectedDetails()?.entry.name == "web")
    #expect(state.lastRemovedProject == nil)
}
