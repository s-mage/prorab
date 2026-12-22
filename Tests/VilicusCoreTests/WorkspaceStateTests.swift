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
