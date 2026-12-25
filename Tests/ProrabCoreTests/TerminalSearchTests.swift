import Foundation
import Testing
@testable import ProrabCore

@Suite("TerminalSearch")
struct TerminalSearchTests {
    @Test("Searches active screen and scrollback case-insensitively and scrolls to matches")
    func searchesScrollbackAndStepsMatches() throws {
        let engine = try GhosttyTerminalEngine(cols: 40, rows: 5)

        // Push 30 lines into scrollback with 3 matches ("Error" / "ERROR" / "error")
        for line in 1...30 {
            if line == 3 {
                engine.feed(Data("row-03: First ERROR happened\r\n".utf8))
            } else if line == 15 {
                engine.feed(Data("row-15: Second Error happened\r\n".utf8))
            } else if line == 29 {
                engine.feed(Data("row-29: Latest error happened\r\n".utf8))
            } else {
                engine.feed(Data("row-\(String(format: "%02d", line)): ok\r\n".utf8))
            }
        }

        // Start searching "error" -> finds all 3 matches and selects newest (index 0)
        let initial = engine.setSearchQuery("error")
        #expect(initial.query == "error")
        #expect(initial.totalMatches == 3)
        #expect(initial.selectedIndex == 0)

        let snap0 = engine.snapshot()
        #expect(snap0.searchHighlights.contains(where: { $0.isSelected }))

        // Step next (older) -> index 1 (row-15 in scrollback) and viewport scrolls up into history
        let second = engine.selectNextSearchMatch()
        #expect(second.totalMatches == 3)
        #expect(second.selectedIndex == 1)
        #expect(engine.scrollOffsetFromBottom() > 0)

        let snap1 = engine.snapshot()
        #expect(snap1.searchHighlights.contains(where: { $0.isSelected }))

        // Step next (oldest) -> index 2 (row-03 further up in scrollback)
        let third = engine.selectNextSearchMatch()
        #expect(third.selectedIndex == 2)
        let oldestOffset = engine.scrollOffsetFromBottom()
        #expect(oldestOffset > 0)

        // Step next wraps around to newest (index 0)
        let wrapped = engine.selectNextSearchMatch()
        #expect(wrapped.selectedIndex == 0)

        // Step previous wraps backward to oldest (index 2)
        let prev = engine.selectPreviousSearchMatch()
        #expect(prev.selectedIndex == 2)

        // Clearing search removes all highlights and resets counts
        engine.clearSearch()
        #expect(engine.searchStatus() == .empty)
        #expect(engine.snapshot().searchHighlights.isEmpty)
    }

    @Test("Highlights multiple matches on the same viewport and marks only the selected match active")
    func highlightsMultipleMatchesAndActiveSelection() throws {
        let engine = try GhosttyTerminalEngine(cols: 40, rows: 6)
        engine.feed(Data("foo bar foo\r\nbaz FOO\r\n".utf8))

        let status = engine.setSearchQuery("foo")
        #expect(status.totalMatches == 3)
        #expect(status.selectedIndex == 0)

        let snap = engine.snapshot()
        #expect(snap.searchHighlights.count == 3)
        #expect(snap.searchHighlights.filter(\.isSelected).count == 1)
        // Each "foo" spans 3 columns (endCol - startCol == 2)
        #expect(snap.searchHighlights.allSatisfy { ($0.endCol - $0.startCol) == 2 })
    }

    @Test("Updates match counts as new terminal output arrives and drives ProcessSession search state")
    @MainActor
    func processSessionSearchLifecycle() throws {
        let projectID = UUID()
        let entry = ProcfileEntry(name: "web", command: "sleep 1", lineNumber: 1)
        let selection = ProcessSelection(projectID: projectID, entryID: entry.id)
        let session = try ProcessSession(
            id: selection,
            projectName: "demo",
            entry: entry,
            workingDirectory: "/tmp",
            logsDirectory: nil
        )

        session.terminal.feed(Data("Booting server...\r\nWARN: slow query\r\n".utf8))
        session.openSearch()
        #expect(session.isSearchVisible == true)

        session.updateSearchQuery("warn")
        #expect(session.searchTotalMatches == 1)
        #expect(session.searchSelectedIndex == 0)

        // New output arrives while search is open -> snapshot refreshes match counts
        // while keeping the existing match pinned (its index shifts from 0 to 1 because
        // the newly arrived match is now index 0).
        session.terminal.feed(Data("WARN: another slow query\r\n".utf8))
        let snap = session.snapshot()
        #expect(session.searchTotalMatches == 2)
        #expect(session.searchSelectedIndex == 1)
        #expect(snap.searchHighlights.count == 2)

        // Stepping next wraps from oldest (1) to newest (0)
        session.findNextMatch()
        #expect(session.searchSelectedIndex == 0)

        // Stepping previous returns to the older match (1)
        session.findPreviousMatch()
        #expect(session.searchSelectedIndex == 1)

        session.closeSearch()
        #expect(session.isSearchVisible == false)
        #expect(session.searchQuery.isEmpty)
        #expect(session.searchTotalMatches == 0)
        #expect(session.searchSelectedIndex == nil)
        #expect(session.snapshot().searchHighlights.isEmpty)
    }
}
