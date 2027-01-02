import AppKit
import CoreText
import Foundation
import ProrabCore

/// Native AppKit terminal view backed by `libghostty-vt` snapshots and CoreText rendering.
///
/// Key Apple API references:
/// - NSView / NSResponder: https://developer.apple.com/documentation/appkit/nsview
/// - CoreText CTFont / CTLine: https://developer.apple.com/documentation/coretext
final class TerminalNSView: NSView {
    private static let horizontalPadding: CGFloat = 10
    private static let verticalPadding: CGFloat = 8
    private static let redrawInterval: TimeInterval = 1.0 / 60.0

    private var currentFontSize: CGFloat
    private var regularFont: NSFont
    private var boldFont: NSFont
    private var italicFont: NSFont
    private var boldItalicFont: NSFont

    private var cellWidth: CGFloat
    private var cellHeight: CGFloat
    private var fontAscent: CGFloat
    private var fontDescent: CGFloat

    private var session: ProcessSession?
    private var onRestartRequested: (() -> Void)?
    private var onDidFocus: (() -> Void)?
    private var onKeyboardFocusChanged: ((Bool) -> Void)?
    private var wasFocusedPane = false
    private var wantsFocusOnAttach = false
    private var lastRefocusToken: UInt64 = 0
    private var cachedSnapshot: TerminalSnapshot?
    private var needsSnapshotRefresh = true
    private var redrawScheduled = false
    private var isFocused = false

    // Fractional trackpad scroll accumulator so two-finger scrolling feels smooth.
    private var scrollPixelRemainder: CGFloat = 0

    private enum SelectionDragMode {
        case character
        case word
        case line
    }

    // Click-and-drag selection state in viewport cell coordinates.
    private var selectionAnchor: (col: Int, row: Int)?
    private var selectionDragMode: SelectionDragMode = .character
    private var hasActiveGestureSelection = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    init(fontSize: CGFloat = 12.5) {
        let metrics = Self.buildFontMetrics(size: fontSize)
        self.currentFontSize = fontSize
        self.regularFont = metrics.regular
        self.boldFont = metrics.bold
        self.italicFont = metrics.italic
        self.boldItalicFont = metrics.boldItalic
        self.fontAscent = metrics.ascent
        self.fontDescent = metrics.descent
        self.cellWidth = metrics.cellWidth
        self.cellHeight = metrics.cellHeight

        super.init(frame: .zero)
        wantsLayer = true
        // macOS 14+ defaults NSView.clipsToBounds to false; without clipping, a view filling
        // dirtyRect can paint over sibling split panes, headers, and dividers.
        clipsToBounds = true
    }

    private struct FontMetrics {
        let regular: NSFont
        let bold: NSFont
        let italic: NSFont
        let boldItalic: NSFont
        let ascent: CGFloat
        let descent: CGFloat
        let cellWidth: CGFloat
        let cellHeight: CGFloat
    }

    private static func buildFontMetrics(size fontSize: CGFloat) -> FontMetrics {
        let base = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let bold = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .bold)
        let manager = NSFontManager.shared
        let italic = manager.convert(base, toHaveTrait: .italicFontMask)
        let boldItalic = manager.convert(bold, toHaveTrait: .italicFontMask)

        let ctFont = base as CTFont
        let ascent = CTFontGetAscent(ctFont)
        let descent = CTFontGetDescent(ctFont)
        let leading = CTFontGetLeading(ctFont)

        var glyph = CGGlyph()
        var char: UniChar = 0x4D // 'M'
        var advance = CGSize.zero
        CTFontGetGlyphsForCharacters(ctFont, &char, &glyph, 1)
        CTFontGetAdvancesForGlyphs(ctFont, .horizontal, &glyph, &advance, 1)

        return FontMetrics(
            regular: base,
            bold: bold,
            italic: italic,
            boldItalic: boldItalic,
            ascent: ceil(ascent),
            descent: ceil(descent),
            cellWidth: max(5, advance.width),
            cellHeight: max(10, ceil(ascent + descent + leading + 2))
        )
    }

    func updateFontSize(_ fontSize: CGFloat) {
        guard abs(fontSize - currentFontSize) > 0.01 else { return }
        let metrics = Self.buildFontMetrics(size: fontSize)
        currentFontSize = fontSize
        regularFont = metrics.regular
        boldFont = metrics.bold
        italicFont = metrics.italic
        boldItalicFont = metrics.boldItalic
        fontAscent = metrics.ascent
        fontDescent = metrics.descent
        cellWidth = metrics.cellWidth
        cellHeight = metrics.cellHeight
        syncTerminalSize()
        markDirty()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        session?.setDirtyObserver(nil)
    }

    func attach(
        session: ProcessSession?,
        isFocusedPane: Bool = true,
        refocusToken: UInt64 = 0,
        onDidFocus: (() -> Void)? = nil,
        onKeyboardFocusChanged: ((Bool) -> Void)? = nil,
        onRestartRequested: (() -> Void)? = nil
    ) {
        self.onDidFocus = onDidFocus
        self.onKeyboardFocusChanged = onKeyboardFocusChanged
        self.onRestartRequested = onRestartRequested

        let sessionChanged = (self.session !== session)
        let becameFocusedPane = isFocusedPane && !wasFocusedPane
        let explicitRefocus = refocusToken != lastRefocusToken
        wasFocusedPane = isFocusedPane
        lastRefocusToken = refocusToken

        let searchOpen = session?.isSearchVisible ?? false

        if !sessionChanged {
            syncTerminalSize()
            if (explicitRefocus || (becameFocusedPane && !searchOpen)) && window?.firstResponder !== self {
                scheduleKeyboardFocus()
            }
            return
        }

        self.session?.setDirtyObserver(nil)
        self.session = session
        self.selectionAnchor = nil
        self.selectionDragMode = .character
        self.hasActiveGestureSelection = false
        self.scrollPixelRemainder = 0

        if let session {
            session.setDirtyObserver { [weak self] in
                Task { @MainActor [weak self] in
                    self?.markDirty()
                }
            }
            syncTerminalSize()
            self.cachedSnapshot = session.snapshot()
            self.needsSnapshotRefresh = false
            if isFocusedPane && !searchOpen {
                scheduleKeyboardFocus()
            }
        } else {
            self.cachedSnapshot = nil
        }

        needsDisplay = true
    }

    private func scheduleKeyboardFocus() {
        wantsFocusOnAttach = true
        if let window, window.firstResponder !== self {
            window.makeFirstResponder(self)
        }
        // Defer once to the next main-loop tick so newly mounted NSViews (whose `window` is nil
        // during `makeNSView`) and sidebar Button clicks reliably transfer firstResponder here.
        DispatchQueue.main.async { [weak self] in
            self?.claimPendingKeyboardFocus()
        }
    }

    private func claimPendingKeyboardFocus() {
        guard wantsFocusOnAttach else { return }
        guard let window else { return }
        wantsFocusOnAttach = false
        guard wasFocusedPane, !(session?.isSearchVisible ?? false) else { return }
        if window.firstResponder !== self {
            window.makeFirstResponder(self)
        }
    }

    // MARK: - Layout & Resize

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncTerminalSize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncTerminalSize()
        markDirty()
        if window != nil && (wantsFocusOnAttach || (wasFocusedPane && !(session?.isSearchVisible ?? false))) {
            wantsFocusOnAttach = true
            DispatchQueue.main.async { [weak self] in
                self?.claimPendingKeyboardFocus()
            }
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .iBeam)
    }

    private func syncTerminalSize() {
        guard let session else { return }
        let usableWidth = max(cellWidth, bounds.width - Self.horizontalPadding * 2)
        let usableHeight = max(cellHeight, bounds.height - Self.verticalPadding * 2)
        let cols = UInt16(max(10, min(500, Int(floor(usableWidth / cellWidth)))))
        let rows = UInt16(max(2, min(200, Int(floor(usableHeight / cellHeight)))))

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let cellWpx = UInt32(max(1, round(cellWidth * scale)))
        let cellHpx = UInt32(max(1, round(cellHeight * scale)))

        session.resize(cols: cols, rows: rows, cellWidthPx: cellWpx, cellHeightPx: cellHpx)
    }

    // MARK: - Coalesced 60 Hz Redraw

    private func markDirty() {
        needsSnapshotRefresh = true
        guard !redrawScheduled else { return }
        redrawScheduled = true

        DispatchQueue.main.asyncAfter(deadline: .now() + Self.redrawInterval) { [weak self] in
            guard let self else { return }
            self.redrawScheduled = false
            if self.needsSnapshotRefresh {
                self.needsSnapshotRefresh = false
                if let session = self.session {
                    self.cachedSnapshot = session.snapshot()
                }
                self.needsDisplay = true
            }
        }
    }

    // MARK: - Focus

    override func becomeFirstResponder() -> Bool {
        isFocused = true
        needsDisplay = true
        onDidFocus?()
        onKeyboardFocusChanged?(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        isFocused = false
        needsDisplay = true
        onKeyboardFocusChanged?(false)
        return true
    }

    // MARK: - Keyboard Input

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }

        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Command shortcuts handled directly by the terminal view (match both character and
        // physical ANSI keyCode so non-Latin keyboard layouts like Russian work cleanly too).
        if mods == .command {
            if chars == "c" || event.keyCode == 0x08 {
                copySelection()
                return true
            }
            if chars == "v" || event.keyCode == 0x09 {
                pasteFromClipboard()
                return true
            }
            if chars == "a" || event.keyCode == 0x00 {
                selectAllViewport()
                return true
            }
            if event.keyCode == 0x7E { // Cmd+Up -> top of scrollback
                session?.scrollToTop()
                markDirty()
                return true
            }
            if event.keyCode == 0x7D { // Cmd+Down -> bottom of scrollback
                session?.scrollToBottom()
                markDirty()
                return true
            }
            // Let all other Cmd shortcuts (Cmd+W, Cmd+R, Cmd+K, Cmd+O, Cmd+Q, etc.) reach the menu bar.
            return false
        }

        // Route Ctrl+<key> (like Ctrl+C, Ctrl+D, Ctrl+L) directly to the terminal so macOS
        // doesn't beep or swallow them as system shortcuts.
        if mods.contains(.control) && !mods.contains(.command) {
            keyDown(with: event)
            return true
        }

        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard let session else { return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Pressing Enter on an exited or stopped tab starts/restarts the process immediately.
        if !session.isRunning && session.status != .stopping && flags.isEmpty && (event.keyCode == 0x24 || event.keyCode == 0x4C) {
            if let onRestartRequested {
                onRestartRequested()
            } else {
                session.restart()
            }
            return
        }

        // Shift+PageUp / Shift+PageDown scrolls the local viewport.
        if flags == .shift {
            if event.keyCode == 0x74 { // PageUp
                let page = max(1, (cachedSnapshot?.rows ?? 24) - 2)
                session.scroll(deltaRows: -page)
                markDirty()
                return
            }
            if event.keyCode == 0x79 { // PageDown
                let page = max(1, (cachedSnapshot?.rows ?? 24) - 2)
                session.scroll(deltaRows: page)
                markDirty()
                return
            }
        }

        var termMods = TerminalKeyModifiers()
        if flags.contains(.shift) { termMods.insert(.shift) }
        if flags.contains(.control) { termMods.insert(.control) }
        if flags.contains(.option) { termMods.insert(.option) }
        if flags.contains(.command) { termMods.insert(.command) }
        if flags.contains(.capsLock) { termMods.insert(.capsLock) }

        session.sendKey(
            macKeyCode: event.keyCode,
            modifiers: termMods,
            characters: event.characters,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            isRepeat: event.isARepeat
        )
    }

    @objc func copy(_ sender: Any?) {
        copySelection()
    }

    @objc func paste(_ sender: Any?) {
        pasteFromClipboard()
    }

    @objc override func selectAll(_ sender: Any?) {
        selectAllViewport()
    }

    @objc private func clearTerminalMenuAction(_ sender: Any?) {
        session?.clearTerminal()
        markDirty()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let session else { return nil }
        let menu = NSMenu()

        let copyItem = NSMenuItem(title: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        copyItem.target = self
        copyItem.isEnabled = !(session.selectedText() ?? "").isEmpty
        menu.addItem(copyItem)

        let pasteItem = NSMenuItem(title: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        pasteItem.target = self
        pasteItem.isEnabled = session.isRunning && !(NSPasteboard.general.string(forType: .string) ?? "").isEmpty
        menu.addItem(pasteItem)

        let selectAllItem = NSMenuItem(title: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
        selectAllItem.target = self
        menu.addItem(selectAllItem)

        menu.addItem(.separator())

        let clearItem = NSMenuItem(title: "Clear Terminal", action: #selector(clearTerminalMenuAction(_:)), keyEquivalent: "")
        clearItem.target = self
        menu.addItem(clearItem)

        return menu
    }

    private func selectAllViewport() {
        guard let session else { return }
        let snap = cachedSnapshot ?? session.snapshot()
        guard snap.cols > 0, snap.rows > 0 else { return }
        session.setSelection(startCol: 0, startRow: 0, endCol: snap.cols - 1, endRow: snap.rows - 1)
        markDirty()
    }

    private func copySelection() {
        guard let text = session?.selectedText(), !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func pasteFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        session?.sendPaste(text)
    }

    // MARK: - Mouse & Scroll

    override func scrollWheel(with event: NSEvent) {
        guard let session else { return }

        if event.hasPreciseScrollingDeltas {
            scrollPixelRemainder += event.scrollingDeltaY
            let rowsDelta = Int(truncating: NSNumber(value: scrollPixelRemainder / cellHeight))
            if rowsDelta != 0 {
                scrollPixelRemainder -= CGFloat(rowsDelta) * cellHeight
                // Positive scrollingDeltaY (two fingers pushing content down) scrolls UP into history (negative delta).
                session.scroll(deltaRows: -rowsDelta)
                markDirty()
            }
        } else {
            let lines = Int(round(event.scrollingDeltaY))
            if lines != 0 {
                session.scroll(deltaRows: -lines)
                markDirty()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let session else { return }

        let point = convert(event.locationInWindow, from: nil)
        let cell = cellCoordinate(for: point)
        selectionAnchor = cell

        switch event.clickCount {
        case 2:
            selectionDragMode = .word
            hasActiveGestureSelection = session.selectWord(col: cell.col, row: cell.row)
        case let count where count >= 3:
            selectionDragMode = .line
            hasActiveGestureSelection = session.selectLine(col: cell.col, row: cell.row)
        default:
            selectionDragMode = .character
            hasActiveGestureSelection = false
            session.clearSelection()
        }
        markDirty()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let session, let anchor = selectionAnchor else { return }
        let point = convert(event.locationInWindow, from: nil)
        let current = cellCoordinate(for: point)

        switch selectionDragMode {
        case .character:
            session.setSelection(startCol: anchor.col, startRow: anchor.row, endCol: current.col, endRow: current.row)
            hasActiveGestureSelection = true
        case .word:
            if session.selectWords(startCol: anchor.col, startRow: anchor.row, endCol: current.col, endRow: current.row) {
                hasActiveGestureSelection = true
            }
        case .line:
            if session.selectLines(startRow: anchor.row, endRow: current.row) {
                hasActiveGestureSelection = true
            }
        }
        markDirty()
    }

    override func mouseUp(with event: NSEvent) {
        if hasActiveGestureSelection {
            // Copy-on-select: immediately copy completed drag, word, or line selection to clipboard.
            copySelection()
        } else {
            session?.clearSelection()
        }
        selectionAnchor = nil
        selectionDragMode = .character
        hasActiveGestureSelection = false
    }

    private func cellCoordinate(for viewPoint: NSPoint) -> (col: Int, row: Int) {
        let maxCol = max(0, (cachedSnapshot?.cols ?? 1) - 1)
        let maxRow = max(0, (cachedSnapshot?.rows ?? 1) - 1)
        let col = Int(floor((viewPoint.x - Self.horizontalPadding) / cellWidth))
        let row = Int(floor((viewPoint.y - Self.verticalPadding) / cellHeight))
        return (
            col: max(0, min(maxCol, col)),
            row: max(0, min(maxRow, row))
        )
    }

    // MARK: - CoreText Rendering

    override func draw(_ dirtyRect: NSRect) {
        let drawRect = dirtyRect.intersection(bounds)
        guard !drawRect.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }

        let snapshot: TerminalSnapshot
        if let cached = cachedSnapshot {
            snapshot = cached
        } else if let session {
            let fresh = session.snapshot()
            cachedSnapshot = fresh
            snapshot = fresh
        } else {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let bg = (isDark ? TerminalTheme.defaultDark : TerminalTheme.boringTomorrow).background
            context.setFillColor(Self.cgColor(bg))
            context.fill(drawRect)
            return
        }

        // 1. Fill terminal default background (clamped to bounds).
        let defaultBgColor = Self.cgColor(snapshot.defaultBackground)
        context.setFillColor(defaultBgColor)
        context.fill(drawRect)

        // 2. Draw non-default cell backgrounds and selection highlights.
        let selectionColor = Self.cgColor(snapshot.selectionBackground)
        for (rowIndex, row) in snapshot.grid.enumerated() {
            let rowY = Self.verticalPadding + CGFloat(rowIndex) * cellHeight
            if rowY + cellHeight < drawRect.minY || rowY > drawRect.maxY {
                continue
            }

            var col = 0
            while col < row.count {
                let cell = row[col]
                let needsBg = cell.style.background != snapshot.defaultBackground
                let isSelected = cell.style.isSelected

                if !needsBg && !isSelected {
                    col += 1
                    continue
                }

                // Coalesce adjacent cells with identical background & selection state.
                let startCol = col
                let bg = cell.style.background
                col += 1
                while col < row.count
                    && row[col].style.background == bg
                    && row[col].style.isSelected == isSelected
                {
                    col += 1
                }

                let rect = CGRect(
                    x: Self.horizontalPadding + CGFloat(startCol) * cellWidth,
                    y: rowY,
                    width: CGFloat(col - startCol) * cellWidth,
                    height: cellHeight
                )
                if needsBg {
                    context.setFillColor(Self.cgColor(bg))
                    context.fill(rect)
                }
                if isSelected {
                    context.setFillColor(selectionColor)
                    context.fill(rect)
                }
            }
        }

        // 2b. Draw active search match highlights (`Cmd+F`) under text so characters stay sharp.
        if !snapshot.searchHighlights.isEmpty {
            let matchFill: CGColor
            let activeFill: CGColor
            let activeBorder: CGColor
            if snapshot.isDark {
                matchFill = CGColor(srgbRed: 246.0 / 255.0, green: 214.0 / 255.0, blue: 118.0 / 255.0, alpha: 0.24)
                activeFill = CGColor(srgbRed: 210.0 / 255.0, green: 75.0 / 255.0, blue: 45.0 / 255.0, alpha: 0.42)
                activeBorder = CGColor(srgbRed: 238.0 / 255.0, green: 107.0 / 255.0, blue: 77.0 / 255.0, alpha: 0.95)
            } else {
                matchFill = CGColor(srgbRed: 246.0 / 255.0, green: 214.0 / 255.0, blue: 118.0 / 255.0, alpha: 0.58)
                activeFill = CGColor(srgbRed: 210.0 / 255.0, green: 75.0 / 255.0, blue: 45.0 / 255.0, alpha: 0.24)
                activeBorder = CGColor(srgbRed: 210.0 / 255.0, green: 75.0 / 255.0, blue: 45.0 / 255.0, alpha: 0.95)
            }

            for highlight in snapshot.searchHighlights {
                let rowY = Self.verticalPadding + CGFloat(highlight.row) * cellHeight
                if rowY + cellHeight < drawRect.minY || rowY > drawRect.maxY {
                    continue
                }
                let spanCols = max(1, highlight.endCol - highlight.startCol + 1)
                let rect = CGRect(
                    x: Self.horizontalPadding + CGFloat(highlight.startCol) * cellWidth,
                    y: rowY,
                    width: CGFloat(spanCols) * cellWidth,
                    height: cellHeight
                )
                context.setFillColor(highlight.isSelected ? activeFill : matchFill)
                context.fill(rect)
                if highlight.isSelected {
                    context.setStrokeColor(activeBorder)
                    context.setLineWidth(1.0)
                    context.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
                }
            }
        }

        // 3. Draw cursor background (for block cursor, before text so cursor character stays legible).
        if snapshot.cursor.isVisible {
            drawCursor(snapshot.cursor, in: context)
        }

        // 4. Draw text runs using CoreText (flip text matrix because NSView is flipped).
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1.0, y: -1.0)
        context.setShouldAntialias(true)
        context.setAllowsFontSmoothing(true)

        let blockCursorActive = isFocused && snapshot.cursor.isVisible && snapshot.cursor.style == .block

        for (rowIndex, row) in snapshot.grid.enumerated() {
            let rowY = Self.verticalPadding + CGFloat(rowIndex) * cellHeight
            if rowY + cellHeight < drawRect.minY || rowY > drawRect.maxY {
                continue
            }
            let baselineY = rowY + fontAscent + 1
            let cursorColInRow = (blockCursorActive && rowIndex == snapshot.cursor.y) ? snapshot.cursor.x : -1

            var col = 0
            while col < row.count {
                let cell = row[col]
                if cell.width == 0 || cell.text.isEmpty || cell.text == " " || cell.style.isInvisible {
                    col += 1
                    continue
                }

                // Draw the character under a focused block cursor in the theme's cursor foreground color.
                if col == cursorColInRow {
                    let invertedStyle = TerminalCellStyle(
                        foreground: snapshot.cursorForeground,
                        background: cell.style.background,
                        isBold: cell.style.isBold,
                        isItalic: cell.style.isItalic,
                        isFaint: false,
                        isUnderline: cell.style.isUnderline,
                        isStrikethrough: cell.style.isStrikethrough,
                        isInvisible: false,
                        isSelected: false
                    )
                    drawRun(
                        cell.text,
                        style: invertedStyle,
                        x: Self.horizontalPadding + CGFloat(col) * cellWidth,
                        baselineY: baselineY,
                        rowY: rowY,
                        cellSpan: max(1, cell.width),
                        in: context
                    )
                    col += max(1, cell.width)
                    continue
                }

                // Batch contiguous single-width ASCII characters sharing the exact same style.
                if cell.width == 1 && Self.isSimpleAscii(cell.text) {
                    let startCol = col
                    let style = cell.style
                    var run = cell.text
                    col += 1

                    while col < row.count && col != cursorColInRow {
                        let next = row[col]
                        if next.width == 1
                            && next.style == style
                            && !next.style.isInvisible
                            && (next.text.isEmpty || next.text == " " || Self.isSimpleAscii(next.text))
                        {
                            run.append(next.text.isEmpty ? " " : next.text)
                            col += 1
                        } else {
                            break
                        }
                    }

                    // Trim trailing spaces from the run so we don't needlessly render trailing blanks.
                    while run.last == " " {
                        run.removeLast()
                    }
                    if !run.isEmpty {
                        let effectiveStyle = style.isSelected
                            ? TerminalCellStyle(
                                foreground: snapshot.selectionForeground,
                                background: style.background,
                                isBold: style.isBold,
                                isItalic: style.isItalic,
                                isFaint: style.isFaint,
                                isUnderline: style.isUnderline,
                                isStrikethrough: style.isStrikethrough,
                                isInvisible: style.isInvisible,
                                isSelected: true
                            )
                            : style
                        drawRun(
                            run,
                            style: effectiveStyle,
                            x: Self.horizontalPadding + CGFloat(startCol) * cellWidth,
                            baselineY: baselineY,
                            rowY: rowY,
                            cellSpan: run.count,
                            in: context
                        )
                    }
                } else {
                    // Draw non-ASCII / grapheme clusters / wide glyphs at exact cell grid origin.
                    let effectiveStyle = cell.style.isSelected
                        ? TerminalCellStyle(
                            foreground: snapshot.selectionForeground,
                            background: cell.style.background,
                            isBold: cell.style.isBold,
                            isItalic: cell.style.isItalic,
                            isFaint: cell.style.isFaint,
                            isUnderline: cell.style.isUnderline,
                            isStrikethrough: cell.style.isStrikethrough,
                            isInvisible: cell.style.isInvisible,
                            isSelected: true
                        )
                        : cell.style
                    drawRun(
                        cell.text,
                        style: effectiveStyle,
                        x: Self.horizontalPadding + CGFloat(col) * cellWidth,
                        baselineY: baselineY,
                        rowY: rowY,
                        cellSpan: max(1, cell.width),
                        in: context
                    )
                    col += max(1, cell.width)
                }
            }
        }

        context.restoreGState()
    }

    private func drawRun(
        _ text: String,
        style: TerminalCellStyle,
        x: CGFloat,
        baselineY: CGFloat,
        rowY: CGFloat,
        cellSpan: Int,
        in context: CGContext
    ) {
        let font = fontForStyle(style)
        let alpha: CGFloat = style.isFaint ? 0.6 : 1.0
        let fgColor = Self.cgColor(style.foreground, alpha: alpha)

        // Fast, grid-locked path for single-width ASCII runs: place every glyph on its exact
        // `col * cellWidth` coordinate so selection, color changes, and cursor overlays never shift text.
        if cellSpan == text.utf8.count, drawAsciiRunLockedToGrid(
            text,
            font: font as CTFont,
            fgColor: fgColor,
            x: x,
            baselineY: baselineY,
            in: context
        ) {
            // Drawn directly via CTFontDrawGlyphs on exact cell grid.
        } else {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor(cgColor: fgColor) ?? NSColor.white,
                .ligature: 0
            ]
            let attrString = NSAttributedString(string: text, attributes: attributes)
            let line = CTLineCreateWithAttributedString(attrString)

            context.textMatrix = CGAffineTransform(scaleX: 1.0, y: -1.0)
            context.textPosition = CGPoint(x: x, y: baselineY)
            CTLineDraw(line, context)
        }

        let spanWidth = CGFloat(cellSpan) * cellWidth
        if style.isUnderline {
            context.setFillColor(fgColor)
            context.fill(CGRect(x: x, y: baselineY + 2, width: spanWidth, height: 1))
        }
        if style.isStrikethrough {
            context.setFillColor(fgColor)
            context.fill(CGRect(x: x, y: rowY + cellHeight * 0.5, width: spanWidth, height: 1))
        }
    }

    private func drawAsciiRunLockedToGrid(
        _ text: String,
        font: CTFont,
        fgColor: CGColor,
        x: CGFloat,
        baselineY: CGFloat,
        in context: CGContext
    ) -> Bool {
        let utf8 = text.utf8
        let count = utf8.count
        guard count > 0 else { return true }

        var chars = [UniChar]()
        chars.reserveCapacity(count)
        for byte in utf8 {
            guard byte >= 0x20 && byte <= 0x7E else { return false }
            chars.append(UniChar(byte))
        }

        var glyphs = [CGGlyph](repeating: 0, count: count)
        guard CTFontGetGlyphsForCharacters(font, chars, &glyphs, count) else {
            return false
        }

        var positions = [CGPoint](repeating: .zero, count: count)
        for i in 0..<count {
            positions[i] = CGPoint(x: CGFloat(i) * cellWidth, y: 0)
        }

        context.setFillColor(fgColor)
        context.textMatrix = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: x, ty: baselineY)
        CTFontDrawGlyphs(font, glyphs, positions, count, context)
        return true
    }

    private func drawCursor(_ cursor: TerminalCursor, in context: CGContext) {
        let x = Self.horizontalPadding + CGFloat(cursor.x) * cellWidth
        let y = Self.verticalPadding + CGFloat(cursor.y) * cellHeight
        let cellRect = CGRect(x: x, y: y, width: cellWidth, height: cellHeight)
        let color = Self.cgColor(cursor.color, alpha: isFocused ? 0.85 : 0.45)

        if !isFocused {
            context.setStrokeColor(color)
            context.setLineWidth(1)
            context.stroke(cellRect.insetBy(dx: 0.5, dy: 0.5))
            return
        }

        context.setFillColor(color)
        switch cursor.style {
        case .block:
            context.fill(cellRect)
        case .hollowBlock:
            context.setStrokeColor(color)
            context.setLineWidth(1)
            context.stroke(cellRect.insetBy(dx: 0.5, dy: 0.5))
        case .bar:
            context.fill(CGRect(x: x, y: y, width: 2, height: cellHeight))
        case .underline:
            context.fill(CGRect(x: x, y: y + cellHeight - 2, width: cellWidth, height: 2))
        }
    }

    private func fontForStyle(_ style: TerminalCellStyle) -> NSFont {
        switch (style.isBold, style.isItalic) {
        case (true, true): return boldItalicFont
        case (true, false): return boldFont
        case (false, true): return italicFont
        case (false, false): return regularFont
        }
    }

    private static func isSimpleAscii(_ text: String) -> Bool {
        guard text.utf8.count == 1, let byte = text.utf8.first else { return false }
        return byte >= 0x20 && byte <= 0x7E
    }

    private static func cgColor(_ rgb: TerminalRGB, alpha: CGFloat = 1.0) -> CGColor {
        CGColor(
            srgbRed: CGFloat(rgb.r) / 255.0,
            green: CGFloat(rgb.g) / 255.0,
            blue: CGFloat(rgb.b) / 255.0,
            alpha: alpha
        )
    }
}

extension TerminalNSView: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)):
            return !(session?.selectedText() ?? "").isEmpty
        case #selector(paste(_:)):
            return session?.isRunning == true && !(NSPasteboard.general.string(forType: .string) ?? "").isEmpty
        case #selector(selectAll(_:)), #selector(clearTerminalMenuAction(_:)):
            return session != nil
        default:
            return true
        }
    }
}
