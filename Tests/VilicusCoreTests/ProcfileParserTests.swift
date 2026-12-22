import Foundation
import Testing
@testable import VilicusCore

@Test func parsesTypicalRailsAndWatcherProcfile() {
    let content = """
    # Rails development processes
    web: bin/rails server -p 3000
      # indented comment

    sidekiq: bundle exec sidekiq
    anycable: ANYCABLE_RPC_HOST=127.0.0.1:50051 bundle exec anycable
    js: yarn build --watch
    css: yarn build:css --watch
    tsc: yarn tsc --noEmit --watch
    """

    let result = ProcfileParser.parse(content)
    #expect(result.issues.isEmpty)
    #expect(result.entries.count == 6)
    #expect(result.entries.map(\.name) == ["web", "sidekiq", "anycable", "js", "css", "tsc"])
    #expect(result.entries[0].lineNumber == 2)
    #expect(result.entries[2].command == "ANYCABLE_RPC_HOST=127.0.0.1:50051 bundle exec anycable")
    #expect(result.entries[4].command == "yarn build:css --watch")
}

@Test func handlesColonsWindowsLineEndingsAndMalformedLines() {
    let content = "redis: redis-server --url redis://127.0.0.1:6379\r\nno_colon_here\r\n: missing_name\r\nempty_cmd:   \r\nweb: bin/rails s\r\nweb: bin/rails s -p 3001"

    let result = ProcfileParser.parse(content)
    #expect(result.entries.count == 3)
    #expect(result.entries[0].command == "redis-server --url redis://127.0.0.1:6379")
    #expect(result.entries[1].id != result.entries[2].id)

    #expect(result.issues.count == 4)
    #expect(result.issues.map(\.lineNumber) == [2, 3, 4, 6])
}

@MainActor
@Test func runProjectLoadsTabsAndSelectsFirstEntry() throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("vilicus-run-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let procfileURL = dir.appendingPathComponent("Procfile.dev")
    try "web: bin/rails s\nworker: bundle exec sidekiq\n".write(
        to: procfileURL,
        atomically: true,
        encoding: .utf8
    )

    let state = WorkspaceState(spawnsProcesses: false)
    let project = try #require(state.addProject(url: procfileURL))
    state.runProject(id: project.id)

    #expect(state.loadErrors[project.id] == nil)
    #expect(state.loadedProcesses[project.id]?.count == 2)
    #expect(state.selectedDetails()?.entry.name == "web")
    #expect(state.selectedDetails()?.project.id == project.id)

    state.removeProject(id: project.id)
    #expect(state.selectedProcess == nil)
    #expect(state.loadedProcesses[project.id] == nil)
}

@MainActor
@Test func runMissingProjectReportsLoadError() throws {
    let state = WorkspaceState()
    let missingURL = URL(fileURLWithPath: "/tmp/vilicus-does-not-exist-\(UUID().uuidString)/Procfile")
    let project = try #require(state.addProject(url: missingURL))

    state.runProject(id: project.id)
    #expect(state.loadErrors[project.id] != nil)
    #expect(state.loadedProcesses[project.id] == nil)
}
