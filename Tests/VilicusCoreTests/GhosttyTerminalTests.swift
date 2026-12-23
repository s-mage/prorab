import Foundation
import GhosttyVt
import Testing
@testable import VilicusCore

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
}
