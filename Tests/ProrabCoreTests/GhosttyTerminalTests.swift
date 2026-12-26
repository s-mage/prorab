import Foundation
import GhosttyVt
import Testing
@testable import ProrabCore

@Suite("GhosttyTerminalEngine")
struct GhosttyTerminalTests {
    @Test("Renders UTF-8 text, truecolor SGR attributes, and cursor position")
    func rendersTextColorsAndCursor() throws {
        let engine = try GhosttyTerminalEngine(cols: 40, rows: 10)

        // Bold truecolor RGB(10, 200, 100) "Hello" followed by reset + " world"
        let vt = "\u{1B}[1;38;2;10;200;100mHello\u{1B}[0m world"
        engine.feed(Data(vt.utf8))

        let snap = engine.snapshot()
        #expect(snap.cols == 40)
        #expect(snap.rows == 10)
        #expect(snap.scrollOffsetFromBottom == 0)

        let firstRowText = snap.grid[0].map { $0.text.isEmpty ? " " : $0.text }.joined()
        #expect(firstRowText.hasPrefix("Hello world"))

        let hCell = snap.grid[0][0]
        #expect(hCell.text == "H")
        #expect(hCell.style.isBold == true)
        #expect(hCell.style.foreground == TerminalRGB(r: 10, g: 200, b: 100))

        let wCell = snap.grid[0][6]
        #expect(wCell.text == "w")
        #expect(wCell.style.isBold == false)
        #expect(wCell.style.foreground == snap.defaultForeground)

        #expect(snap.cursor.isVisible == true)
        #expect(snap.cursor.x == 11)
        #expect(snap.cursor.y == 0)
    }

    @Test("Tracks scrollback offset and supports selection copy")
    func scrollbackAndSelection() throws {
        let engine = try GhosttyTerminalEngine(cols: 30, rows: 5)
        for line in 1...20 {
            engine.feed(Data("line-\(line)\r\n".utf8))
        }

        #expect(engine.scrollOffsetFromBottom() == 0)

        engine.scroll(deltaRows: -4)
        #expect(engine.scrollOffsetFromBottom() == 4)

        engine.scrollToBottom()
        #expect(engine.scrollOffsetFromBottom() == 0)

        // Select text on row 0 of current viewport ("line-17")
        engine.setSelection(startCol: 0, startRow: 0, endCol: 6, endRow: 0)
        let copied = engine.selectedText()
        #expect(copied?.hasPrefix("line-") == true)

        // Reverse drag (right-to-left) must also copy cleanly
        engine.setSelection(startCol: 6, startRow: 0, endCol: 0, endRow: 0)
        let copiedReverse = engine.selectedText()
        #expect(copiedReverse == copied)

        // Selection copy after snapshot() and after new output
        _ = engine.snapshot()
        #expect(engine.selectedText() == copied)
        engine.feed(Data("line-21\r\n".utf8))
        #expect(engine.selectedText() == copied)

        // Mid-line colored 2-char selection (like selecting "ma" in "::SchemaMigration" or ".0" in "0.0.0.0:3000")
        let engine2 = try GhosttyTerminalEngine(cols: 80, rows: 10)
        engine2.feed(Data("* Listening on http://0.0.0.0:3000\r\n\u{1B}[36mActiveRecord::SchemaMigration\u{1B}[0m\r\n".utf8))
        engine2.setSelection(startCol: 27, startRow: 0, endCol: 28, endRow: 0)
        #expect(engine2.selectedText() == ".0")
        engine2.setSelection(startCol: 18, startRow: 1, endCol: 19, endRow: 1)
        #expect(engine2.selectedText() == "ma")
        // Reverse 2-char selection
        engine2.setSelection(startCol: 19, startRow: 1, endCol: 18, endRow: 1)
        #expect(engine2.selectedText() == "ma")
        // Scrolled-up selection in scrollback
        let engine3 = try GhosttyTerminalEngine(cols: 40, rows: 4)
        for i in 1...15 {
            engine3.feed(Data("entry-\(String(format: "%02d", i)): SchemaMigration\r\n".utf8))
        }
        engine3.scroll(deltaRows: -6)
        engine3.setSelection(startCol: 10, startRow: 1, endCol: 15, endRow: 1)
        #expect(engine3.selectedText() == "Schema")

        // Double-click word selection, double-click drag across words, and triple-click line selection
        let engine4 = try GhosttyTerminalEngine(cols: 60, rows: 6)
        engine4.feed(Data("* Listening on http://0.0.0.0:3000\r\nUse Ctrl-C to stop\r\n".utf8))
        #expect(engine4.selectWord(col: 4, row: 0) == true)
        #expect(engine4.selectedText() == "Listening")

        // Double-click drag forward across words ("Listening on")
        #expect(engine4.selectWords(startCol: 4, startRow: 0, endCol: 13, endRow: 0) == true)
        #expect(engine4.selectedText() == "Listening on")

        // Double-click drag backward across words ("Listening on")
        #expect(engine4.selectWords(startCol: 13, startRow: 0, endCol: 4, endRow: 0) == true)
        #expect(engine4.selectedText() == "Listening on")

        // Triple-click line selection
        #expect(engine4.selectLine(col: 4, row: 0) == true)
        #expect(engine4.selectedText() == "* Listening on http://0.0.0.0:3000")

        // Triple-click multi-line drag
        #expect(engine4.selectLines(startRow: 0, endRow: 1) == true)
        #expect(engine4.selectedText() == "* Listening on http://0.0.0.0:3000\nUse Ctrl-C to stop")

        engine.clearSelection()
        #expect(engine.selectedText() == nil)
    }

    @Test("Encodes Ctrl+C, arrow keys, and bracketed paste")
    func encodesKeysAndPaste() throws {
        let engine = try GhosttyTerminalEngine(cols: 80, rows: 24)

        let ctrlC = engine.encodeKey(
            key: GHOSTTY_KEY_C,
            action: GHOSTTY_KEY_ACTION_PRESS,
            mods: GhosttyMods(GHOSTTY_MODS_CTRL),
            utf8: "",
            unshiftedCodepoint: 99
        )
        #expect(ctrlC == Data([0x03]))

        let upNormal = engine.encodeKey(key: GHOSTTY_KEY_ARROW_UP)
        #expect(String(decoding: upNormal, as: UTF8.self) == "\u{1B}[A")

        // Enable DEC mode 1 (application cursor keys) and DEC mode 2004 (bracketed paste)
        engine.feed(Data("\u{1B}[?1h\u{1B}[?2004h".utf8))

        let upApp = engine.encodeKey(key: GHOSTTY_KEY_ARROW_UP)
        #expect(String(decoding: upApp, as: UTF8.self) == "\u{1B}OA")

        let pasted = engine.encodePaste("hello\nworld")
        #expect(String(decoding: pasted, as: UTF8.self) == "\u{1B}[200~hello\nworld\u{1B}[201~")
    }

    @Test("Forwards DSR cursor position query replies via writePty handler")
    func writesDsrReplyToPty() throws {
        let engine = try GhosttyTerminalEngine(cols: 80, rows: 24)
        let replyLock = NSLock()
        nonisolated(unsafe) var received = Data()

        engine.setWritePtyHandler { data in
            replyLock.lock()
            received.append(data)
            replyLock.unlock()
        }

        // Move to row 3, col 5 (1-based) and send DSR 6n (cursor position query)
        engine.feed(Data("\u{1B}[3;5H\u{1B}[6n".utf8))

        replyLock.lock()
        let reply = String(decoding: received, as: UTF8.self)
        replyLock.unlock()
        #expect(reply == "\u{1B}[3;5R")
    }

    @Test("Applies Boring Tomorrow light palette (256 colors, bg/fg/cursor/selection)")
    func appliesBoringTomorrowTheme() throws {
        let theme = TerminalTheme.boringTomorrow
        #expect(theme.palette.count == 256)

        let engine = try GhosttyTerminalEngine(cols: 20, rows: 4, theme: theme)
        // ANSI red (index 1 -> #c82829) + 256-color index 232 (#f3f3f3)
        engine.feed(Data("\u{1B}[31mR\u{1B}[38;5;232mG\u{1B}[0m".utf8))

        let snap = engine.snapshot()
        #expect(snap.defaultBackground == TerminalRGB(hex: 0xffffff))
        #expect(snap.defaultForeground == TerminalRGB(hex: 0x000000))
        #expect(snap.cursor.color == TerminalRGB(hex: 0x0064bc))
        #expect(snap.cursorForeground == TerminalRGB(hex: 0xffffff))
        #expect(snap.selectionBackground == TerminalRGB(hex: 0xfee2ae))
        #expect(snap.grid[0][0].style.foreground == TerminalRGB(hex: 0xc82829))
        #expect(snap.grid[0][1].style.foreground == TerminalRGB(hex: 0xf3f3f3))
    }

    @Test("Clears screen and scrollback without resetting active VT modes")
    func clearsScreenAndScrollbackPreservingModes() throws {
        let engine = try GhosttyTerminalEngine(cols: 30, rows: 5)
        engine.feed(Data("\u{1B}[?2004h".utf8))
        for i in 1...15 {
            engine.feed(Data("line-\(i)\r\n".utf8))
        }
        engine.scroll(deltaRows: -3)
        #expect(engine.scrollOffsetFromBottom() == 3)

        engine.clearScreenAndScrollback()
        let snap = engine.snapshot()
        #expect(snap.scrollOffsetFromBottom == 0)
        #expect(snap.cursor.x == 0 && snap.cursor.y == 0)
        let allText = snap.grid.flatMap { $0.map(\.text) }.joined().trimmingCharacters(in: .whitespaces)
        #expect(allText.isEmpty)

        // DEC mode 2004 (bracketed paste) must still be active after Cmd+K clear.
        let pasted = String(decoding: engine.encodePaste("ok"), as: UTF8.self)
        #expect(pasted == "\u{1B}[200~ok\u{1B}[201~")
    }

    @Test("Applies default dark theme, switches live, and answers CSI 996 / mode 2031 color-scheme reports")
    func switchesDarkAndLightThemesLive() throws {
        let dark = TerminalTheme.defaultDark
        #expect(dark.isDark == true)
        #expect(dark.palette.count == 256)
        #expect(dark.background == TerminalRGB(hex: 0x1C1E26))
        #expect(dark.foreground == TerminalRGB(hex: 0xE6E8EE))
        #expect(dark.cursorBackground == TerminalRGB(hex: 0xE6E8EE))
        #expect(dark.cursorForeground == TerminalRGB(hex: 0x1C1E26))

        let engine = try GhosttyTerminalEngine(cols: 20, rows: 4, theme: .boringTomorrow)
        let replyLock = NSLock()
        nonisolated(unsafe) var replies: [String] = []
        nonisolated(unsafe) var updateCount = 0

        engine.setWritePtyHandler { data in
            replyLock.lock()
            replies.append(String(decoding: data, as: UTF8.self))
            replyLock.unlock()
        }
        engine.setUpdateHandler {
            replyLock.lock()
            updateCount += 1
            replyLock.unlock()
        }

        // Write ANSI red text and query color scheme in light mode (`CSI ? 996 n` -> `ESC [ ? 997 ; 2 n`).
        engine.feed(Data("\u{1B}[31mR\u{1B}[0m\u{1B}[?996n".utf8))
        let lightSnap = engine.snapshot()
        #expect(lightSnap.isDark == false)
        #expect(lightSnap.defaultBackground == TerminalRGB(hex: 0xffffff))
        #expect(lightSnap.grid[0][0].style.foreground == TerminalRGB(hex: 0xc82829))

        replyLock.lock()
        #expect(replies.last == "\u{1B}[?997;2n")
        let updatesBeforeSwitch = updateCount
        replyLock.unlock()

        // Enable mode 2031 (color-scheme change reports) and switch live to dark mode.
        engine.feed(Data("\u{1B}[?2031h".utf8))
        engine.setTheme(.defaultDark)

        let darkSnap = engine.snapshot()
        #expect(darkSnap.isDark == true)
        #expect(darkSnap.defaultBackground == TerminalRGB(hex: 0x1C1E26))
        #expect(darkSnap.defaultForeground == TerminalRGB(hex: 0xE6E8EE))
        #expect(darkSnap.cursor.color == TerminalRGB(hex: 0xE6E8EE))
        #expect(darkSnap.cursorForeground == TerminalRGB(hex: 0x1C1E26))
        #expect(darkSnap.grid[0][0].style.foreground == dark.palette[1])

        replyLock.lock()
        #expect(replies.last == "\u{1B}[?997;1n")
        #expect(updateCount > updatesBeforeSwitch)
        replyLock.unlock()

        // Query in dark mode and switch back to light mode.
        engine.feed(Data("\u{1B}[?996n".utf8))
        engine.setTheme(.boringTomorrow)

        let restoredLightSnap = engine.snapshot()
        #expect(restoredLightSnap.isDark == false)
        #expect(restoredLightSnap.defaultBackground == TerminalRGB(hex: 0xffffff))
        #expect(restoredLightSnap.grid[0][0].style.foreground == TerminalRGB(hex: 0xc82829))

        replyLock.lock()
        #expect(replies.suffix(2) == ["\u{1B}[?997;1n", "\u{1B}[?997;2n"])
        replyLock.unlock()
    }

    @Test("WorkspaceState propagates dark/light color scheme to existing and future sessions")
    @MainActor
    func workspacePropagatesColorScheme() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prorab-dark-mode-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let procfile = dir.appendingPathComponent("Procfile")
        try "web: sleep 1\nworker: sleep 1\n".write(to: procfile, atomically: true, encoding: .utf8)

        let workspace = WorkspaceState(spawnsProcesses: true, logsDirectory: nil, colorScheme: .light)
        let project = try #require(workspace.addProject(url: procfile))
        let webSel = ProcessSelection(projectID: project.id, entryID: "web")
        let workerSel = ProcessSelection(projectID: project.id, entryID: "worker")

        // Activate web while in light mode -> starts with Boring Tomorrow light.
        workspace.activateProcess(webSel)
        let webSession = try #require(workspace.session(for: webSel))
        #expect(webSession.terminal.snapshot().isDark == false)
        #expect(webSession.terminal.snapshot().defaultBackground == TerminalRGB(hex: 0xffffff))

        // Switch workspace to dark mode -> existing web session updates live, and newly activated worker starts dark.
        workspace.setColorScheme(.dark)
        #expect(webSession.terminal.snapshot().isDark == true)
        #expect(webSession.terminal.snapshot().defaultBackground == TerminalRGB(hex: 0x1C1E26))

        workspace.activateProcess(workerSel, additive: true)
        let workerSession = try #require(workspace.session(for: workerSel))
        #expect(workerSession.terminal.snapshot().isDark == true)
        #expect(workerSession.terminal.snapshot().defaultBackground == TerminalRGB(hex: 0x1C1E26))
    }
}
