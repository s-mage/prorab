import Foundation
import GhosttyVt

public enum GhosttyTerminalError: Error, LocalizedError, Sendable {
    case initializationFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .initializationFailed(step):
            return "Failed to initialize libghostty-vt (\(step))."
        }
    }
}

/// Thread-safe Swift wrapper around `libghostty-vt` (`GhosttyTerminal`, `GhosttyRenderState`,
/// and `GhosttyKeyEncoder`).
///
/// Concurrency model:
/// - `terminalLock` serializes all mutations (`feed`, `resize`, `scroll`, `select`, `encodeKey`)
///   and the brief `ghostty_render_state_begin_update()` copy.
/// - `renderLock` serializes `end_update()` and snapshot extraction so CoreText drawing never
///   blocks the background PTY read queue.
///
/// Documentation: https://lib.ghostty.org/vt/
public final class GhosttyTerminalEngine: @unchecked Sendable {
    /// Bridges C callbacks (DSR/DA `write_pty`, color-scheme queries, OSC 7501 program status,
    /// OSC 9;4 progress reports, semantic prompt) back to Swift closures safely.
    private final class CallbackBridge {
        var onWritePty: (@Sendable (Data) -> Void)?
        var onProgramStatus: (@Sendable (ProgramStatusReport) -> Void)?
        var onProgressReport: (@Sendable (TerminalProgress?) -> Void)?
        var onPromptStart: (@Sendable () -> Void)?
        var colorScheme: GhosttyColorScheme = GHOSTTY_COLOR_SCHEME_LIGHT
    }

    // Frozen bit layout of `GhosttyStyleFlags` (see `ghostty/vt/style.h` lines 126-169).
    // Swift cannot import C-cast `#define` macros (`((GhosttyStyleFlags)(1u << N))`).
    private enum StyleFlagMask {
        static let bold: GhosttyStyleFlags = 1 << 0
        static let italic: GhosttyStyleFlags = 1 << 1
        static let faint: GhosttyStyleFlags = 1 << 2
        static let inverse: GhosttyStyleFlags = 1 << 4
        static let invisible: GhosttyStyleFlags = 1 << 5
        static let strikethrough: GhosttyStyleFlags = 1 << 6
        static let underlineShift: GhosttyStyleFlags = 8
        static let underlineMask: GhosttyStyleFlags = 0x7 << 8
    }

    private let terminalLock = NSLock()
    private let renderLock = NSLock()

    private let terminal: GhosttyTerminal
    private let search: GhosttySearch
    private let renderState: GhosttyRenderState
    private let rowIterator: GhosttyRenderStateRowIterator
    private let rowCells: GhosttyRenderStateRowCells
    private let keyEncoder: GhosttyKeyEncoder
    private let keyEvent: GhosttyKeyEvent
    private let callbackBridge = CallbackBridge()
    private var theme: TerminalTheme

    private var activeSearchQuery: String = ""
    private var updateHandler: (@Sendable () -> Void)?

    public init(
        cols: UInt16 = 80,
        rows: UInt16 = 24,
        maxScrollbackLines: Int = 10_000,
        maxScrollbackBytes: Int = 2 * 1024 * 1024,
        theme: TerminalTheme = .boringTomorrow
    ) throws {
        var termHandle: GhosttyTerminal?
        guard ghostty_terminal_new(nil, &termHandle, max(1, cols), max(1, rows)) == GHOSTTY_SUCCESS,
              let termHandle
        else {
            throw GhosttyTerminalError.initializationFailed("ghostty_terminal_new")
        }

        var stateHandle: GhosttyRenderState?
        guard ghostty_render_state_new(nil, &stateHandle) == GHOSTTY_SUCCESS,
              let stateHandle
        else {
            ghostty_terminal_free(termHandle)
            throw GhosttyTerminalError.initializationFailed("ghostty_render_state_new")
        }

        var rowIterHandle: GhosttyRenderStateRowIterator?
        guard ghostty_render_state_row_iterator_new(nil, &rowIterHandle) == GHOSTTY_SUCCESS,
              let rowIterHandle
        else {
            ghostty_render_state_free(stateHandle)
            ghostty_terminal_free(termHandle)
            throw GhosttyTerminalError.initializationFailed("ghostty_render_state_row_iterator_new")
        }

        var rowCellsHandle: GhosttyRenderStateRowCells?
        guard ghostty_render_state_row_cells_new(nil, &rowCellsHandle) == GHOSTTY_SUCCESS,
              let rowCellsHandle
        else {
            ghostty_render_state_row_iterator_free(rowIterHandle)
            ghostty_render_state_free(stateHandle)
            ghostty_terminal_free(termHandle)
            throw GhosttyTerminalError.initializationFailed("ghostty_render_state_row_cells_new")
        }

        var encoderHandle: GhosttyKeyEncoder?
        guard ghostty_key_encoder_new(nil, &encoderHandle) == GHOSTTY_SUCCESS,
              let encoderHandle
        else {
            ghostty_render_state_row_cells_free(rowCellsHandle)
            ghostty_render_state_row_iterator_free(rowIterHandle)
            ghostty_render_state_free(stateHandle)
            ghostty_terminal_free(termHandle)
            throw GhosttyTerminalError.initializationFailed("ghostty_key_encoder_new")
        }

        var eventHandle: GhosttyKeyEvent?
        guard ghostty_key_event_new(nil, &eventHandle) == GHOSTTY_SUCCESS,
              let eventHandle
        else {
            ghostty_key_encoder_free(encoderHandle)
            ghostty_render_state_row_cells_free(rowCellsHandle)
            ghostty_render_state_row_iterator_free(rowIterHandle)
            ghostty_render_state_free(stateHandle)
            ghostty_terminal_free(termHandle)
            throw GhosttyTerminalError.initializationFailed("ghostty_key_event_new")
        }

        var searchHandle: GhosttySearch?
        guard ghostty_search_new(nil, &searchHandle, termHandle) == GHOSTTY_SUCCESS,
              let searchHandle
        else {
            ghostty_key_event_free(eventHandle)
            ghostty_key_encoder_free(encoderHandle)
            ghostty_render_state_row_cells_free(rowCellsHandle)
            ghostty_render_state_row_iterator_free(rowIterHandle)
            ghostty_render_state_free(stateHandle)
            ghostty_terminal_free(termHandle)
            throw GhosttyTerminalError.initializationFailed("ghostty_search_new")
        }

        self.terminal = termHandle
        self.search = searchHandle
        self.renderState = stateHandle
        self.rowIterator = rowIterHandle
        self.rowCells = rowCellsHandle
        self.keyEncoder = encoderHandle
        self.keyEvent = eventHandle
        self.theme = theme

        configureDefaults(
            maxScrollbackLines: maxScrollbackLines,
            maxScrollbackBytes: maxScrollbackBytes,
            theme: theme
        )
    }

    deinit {
        terminalLock.lock()
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_SCHEME, nil)
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_PROGRAM_STATUS, nil)
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_PROGRESS_REPORT, nil)
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT, nil)
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_WRITE_PTY, nil)
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_USERDATA, nil)
        ghostty_search_free(search)
        ghostty_key_event_free(keyEvent)
        ghostty_key_encoder_free(keyEncoder)
        ghostty_render_state_row_cells_free(rowCells)
        ghostty_render_state_row_iterator_free(rowIterator)
        ghostty_render_state_free(renderState)
        ghostty_terminal_free(terminal)
        terminalLock.unlock()
    }

    public func setWritePtyHandler(_ handler: (@Sendable (Data) -> Void)?) {
        terminalLock.lock()
        callbackBridge.onWritePty = handler
        terminalLock.unlock()
    }

    /// Registers a callback for OSC 7501 Program Status reports.
    /// Because the underlying `libghostty-vt` callback is active, capability queries (`ESC ] 7501 ; ? ST`)
    /// are automatically answered through `write_pty`.
    public func setProgramStatusHandler(_ handler: (@Sendable (ProgramStatusReport) -> Void)?) {
        terminalLock.lock()
        callbackBridge.onProgramStatus = handler
        terminalLock.unlock()
    }

    /// Registers a callback for OSC 9;4 progress bar reports (`nil` clears active progress).
    public func setProgressReportHandler(_ handler: (@Sendable (TerminalProgress?) -> Void)?) {
        terminalLock.lock()
        callbackBridge.onProgressReport = handler
        terminalLock.unlock()
    }

    /// Registers a callback invoked when a shell emits a semantic prompt start (`OSC 133 ; A`).
    public func setPromptStartHandler(_ handler: (@Sendable () -> Void)?) {
        terminalLock.lock()
        callbackBridge.onPromptStart = handler
        terminalLock.unlock()
    }

    public func setUpdateHandler(_ handler: (@Sendable () -> Void)?) {
        terminalLock.lock()
        updateHandler = handler
        terminalLock.unlock()
    }

    /// Applies a new terminal color theme live, updating default colors, 256-color palette,
    /// and emitting a DEC mode 2031 color-scheme change report if the running program requested it.
    public func setTheme(_ newTheme: TerminalTheme) {
        terminalLock.lock()
        guard theme != newTheme else {
            terminalLock.unlock()
            return
        }

        let schemeChanged = (theme.isDark != newTheme.isDark)
        theme = newTheme
        applyThemeLocked(newTheme)

        var reportData: Data?
        var writePty: (@Sendable (Data) -> Void)?
        if schemeChanged {
            var modeConfig = GhosttyTerminalModeConfig(
                mode: ghostty_mode_new(2031, false),
                value: false
            )
            if ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MODE, &modeConfig) == GHOSTTY_SUCCESS,
               modeConfig.value
            {
                var buf = [UInt8](repeating: 0, count: 32)
                var written = 0
                let scheme = newTheme.isDark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
                let encoded = buf.withUnsafeMutableBufferPointer { ptr -> GhosttyResult in
                    ghostty_color_scheme_report_encode(scheme, ptr.baseAddress, ptr.count, &written)
                }
                if encoded == GHOSTTY_SUCCESS && written > 0 {
                    reportData = Data(buf.prefix(written))
                    writePty = callbackBridge.onWritePty
                }
            }
        }

        let handler = updateHandler
        terminalLock.unlock()

        if let reportData {
            writePty?(reportData)
        }
        handler?()
    }

    /// Feeds raw PTY output bytes into libghostty-vt's VT parser.
    public func feed(_ data: Data) {
        guard !data.isEmpty else { return }

        terminalLock.lock()
        data.withUnsafeBytes { rawBuffer in
            if let ptr = rawBuffer.bindMemory(to: UInt8.self).baseAddress {
                ghostty_terminal_vt_write(terminal, ptr, rawBuffer.count)
            }
        }
        let handler = updateHandler
        terminalLock.unlock()

        handler?()
    }

    /// Resizes the terminal grid (reflowing primary screen content) and stores cell pixel metrics.
    public func resize(cols: UInt16, rows: UInt16, cellWidthPx: UInt32 = 8, cellHeightPx: UInt32 = 16) {
        let clampedCols = max(1, cols)
        let clampedRows = max(1, rows)

        terminalLock.lock()
        _ = ghostty_terminal_resize(terminal, clampedCols, clampedRows, max(1, cellWidthPx), max(1, cellHeightPx))
        let handler = updateHandler
        terminalLock.unlock()

        handler?()
    }

    /// Scrolls the viewport by `deltaRows` (negative scrolls up into history, positive scrolls down).
    public func scroll(deltaRows: Int) {
        guard deltaRows != 0 else { return }

        var behavior = GhosttyTerminalScrollViewport()
        behavior.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA
        behavior.value.delta = deltaRows

        terminalLock.lock()
        _ = ghostty_terminal_scroll_viewport(terminal, behavior)
        let handler = updateHandler
        terminalLock.unlock()

        handler?()
    }

    /// Jumps back to the live bottom of the terminal output.
    public func scrollToBottom() {
        var behavior = GhosttyTerminalScrollViewport()
        behavior.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM

        terminalLock.lock()
        _ = ghostty_terminal_scroll_viewport(terminal, behavior)
        let handler = updateHandler
        terminalLock.unlock()

        handler?()
    }

    /// Jumps to the top of the scrollback buffer.
    public func scrollToTop() {
        var behavior = GhosttyTerminalScrollViewport()
        behavior.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_TOP

        terminalLock.lock()
        _ = ghostty_terminal_scroll_viewport(terminal, behavior)
        let handler = updateHandler
        terminalLock.unlock()

        handler?()
    }

    /// Clears both the visible screen and scrollback history without resetting active VT modes
    /// (DEC 2004 bracketed paste, application cursor keys, etc.).
    public func clearScreenAndScrollback() {
        // ED 2 (clear screen) + ED 3 (clear scrollback) + CUP (cursor home).
        feed(Data("\u{1B}[2J\u{1B}[3J\u{1B}[H".utf8))
    }

    // MARK: - Search (libghostty-vt `search.h`)

    /// Updates the search needle across the active screen and scrollback (ASCII case-insensitive),
    /// runs the search, and selects the newest match if any exist.
    @discardableResult
    public func setSearchQuery(_ query: String) -> TerminalSearchStatus {
        terminalLock.lock()
        activeSearchQuery = query

        if query.isEmpty {
            _ = ghostty_search_set(search, GHOSTTY_SEARCH_OPT_NEEDLE, nil)
            let handler = updateHandler
            terminalLock.unlock()
            handler?()
            return .empty
        }

        let utf8 = Array(query.utf8)
        utf8.withUnsafeBufferPointer { buf in
            var needle = GhosttyString(ptr: buf.baseAddress, len: buf.count)
            _ = ghostty_search_set(search, GHOSTTY_SEARCH_OPT_NEEDLE, &needle)
        }
        _ = ghostty_search_run(search)

        // Select the newest match immediately if nothing is selected yet so the viewport jumps to it.
        var existingIndex: Int = 0
        if ghostty_search_get(search, GHOSTTY_SEARCH_DATA_SELECTED_INDEX, &existingIndex) != GHOSTTY_SUCCESS {
            _ = ghostty_search_select_next(search)
        }

        let status = readSearchStatusLocked()
        let handler = updateHandler
        terminalLock.unlock()

        handler?()
        return status
    }

    /// Selects the next match (moving upward toward older scrollback), wrapping around.
    @discardableResult
    public func selectNextSearchMatch() -> TerminalSearchStatus {
        terminalLock.lock()
        guard !activeSearchQuery.isEmpty else {
            terminalLock.unlock()
            return .empty
        }
        _ = ghostty_search_run(search)
        _ = ghostty_search_select_next(search)
        let status = readSearchStatusLocked()
        let handler = updateHandler
        terminalLock.unlock()

        handler?()
        return status
    }

    /// Selects the previous match (moving downward toward newer output), wrapping around.
    @discardableResult
    public func selectPreviousSearchMatch() -> TerminalSearchStatus {
        terminalLock.lock()
        guard !activeSearchQuery.isEmpty else {
            terminalLock.unlock()
            return .empty
        }
        _ = ghostty_search_run(search)
        _ = ghostty_search_select_prev(search)
        let status = readSearchStatusLocked()
        let handler = updateHandler
        terminalLock.unlock()

        handler?()
        return status
    }

    /// Clears the active search needle and all highlights.
    public func clearSearch() {
        _ = setSearchQuery("")
    }

    /// Catches the search up with recent terminal output and returns current match counts.
    public func searchStatus() -> TerminalSearchStatus {
        terminalLock.lock()
        defer { terminalLock.unlock() }
        guard !activeSearchQuery.isEmpty else { return .empty }
        _ = ghostty_search_run(search)
        return readSearchStatusLocked()
    }

    /// Returns how many rows above the live bottom the viewport is currently scrolled.
    public func scrollOffsetFromBottom() -> Int {
        terminalLock.lock()
        let scrollbar = readScrollbarLocked()
        terminalLock.unlock()
        return Self.computeScrollOffsetFromBottom(scrollbar)
    }

    /// Updates the terminal's active selection using 0-based viewport coordinates.
    public func setSelection(startCol: Int, startRow: Int, endCol: Int, endRow: Int) {
        terminalLock.lock()
        defer { terminalLock.unlock() }

        var startPoint = GhosttyPoint()
        startPoint.tag = GHOSTTY_POINT_TAG_VIEWPORT
        startPoint.value.coordinate = GhosttyPointCoordinate(
            x: UInt16(max(0, startCol)),
            y: UInt32(max(0, startRow))
        )

        var endPoint = GhosttyPoint()
        endPoint.tag = GHOSTTY_POINT_TAG_VIEWPORT
        endPoint.value.coordinate = GhosttyPointCoordinate(
            x: UInt16(max(0, endCol)),
            y: UInt32(max(0, endRow))
        )

        var selection = GhosttySelection()
        selection.rectangle = false
        guard ghostty_terminal_grid_ref(terminal, startPoint, &selection.start) == GHOSTTY_SUCCESS,
              ghostty_terminal_grid_ref(terminal, endPoint, &selection.end) == GHOSTTY_SUCCESS
        else {
            return
        }

        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &selection)
        let handler = updateHandler
        terminalLock.unlock()
        handler?()
        terminalLock.lock()
    }

    /// Selects the word under the 0-based viewport cell using Ghostty's default word-boundary rules.
    @discardableResult
    public func selectWord(col: Int, row: Int) -> Bool {
        terminalLock.lock()
        var point = GhosttyPoint()
        point.tag = GHOSTTY_POINT_TAG_VIEWPORT
        point.value.coordinate = GhosttyPointCoordinate(
            x: UInt16(max(0, col)),
            y: UInt32(max(0, row))
        )

        var ref = GhosttyGridRef()
        guard ghostty_terminal_grid_ref(terminal, point, &ref) == GHOSTTY_SUCCESS else {
            terminalLock.unlock()
            return false
        }

        var options = GhosttyTerminalSelectWordOptions()
        options.size = MemoryLayout<GhosttyTerminalSelectWordOptions>.size
        options.ref = ref
        options.boundary_codepoints = nil
        options.boundary_codepoints_len = 0

        var selection = GhosttySelection()
        guard ghostty_terminal_select_word(terminal, &options, &selection) == GHOSTTY_SUCCESS else {
            terminalLock.unlock()
            return false
        }

        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &selection)
        let handler = updateHandler
        terminalLock.unlock()

        handler?()
        return true
    }

    /// Expands a double-click word selection across a drag range (in either direction).
    @discardableResult
    public func selectWords(startCol: Int, startRow: Int, endCol: Int, endRow: Int) -> Bool {
        terminalLock.lock()
        var startPoint = GhosttyPoint()
        startPoint.tag = GHOSTTY_POINT_TAG_VIEWPORT
        startPoint.value.coordinate = GhosttyPointCoordinate(
            x: UInt16(max(0, startCol)),
            y: UInt32(max(0, startRow))
        )

        var endPoint = GhosttyPoint()
        endPoint.tag = GHOSTTY_POINT_TAG_VIEWPORT
        endPoint.value.coordinate = GhosttyPointCoordinate(
            x: UInt16(max(0, endCol)),
            y: UInt32(max(0, endRow))
        )

        var startRef = GhosttyGridRef()
        var endRef = GhosttyGridRef()
        guard ghostty_terminal_grid_ref(terminal, startPoint, &startRef) == GHOSTTY_SUCCESS,
              ghostty_terminal_grid_ref(terminal, endPoint, &endRef) == GHOSTTY_SUCCESS
        else {
            terminalLock.unlock()
            return false
        }

        var forwardOpts = GhosttyTerminalSelectWordBetweenOptions()
        forwardOpts.size = MemoryLayout<GhosttyTerminalSelectWordBetweenOptions>.size
        forwardOpts.start = startRef
        forwardOpts.end = endRef
        forwardOpts.boundary_codepoints = nil
        forwardOpts.boundary_codepoints_len = 0

        var reverseOpts = GhosttyTerminalSelectWordBetweenOptions()
        reverseOpts.size = MemoryLayout<GhosttyTerminalSelectWordBetweenOptions>.size
        reverseOpts.start = endRef
        reverseOpts.end = startRef
        reverseOpts.boundary_codepoints = nil
        reverseOpts.boundary_codepoints_len = 0

        var firstWord = GhosttySelection()
        var secondWord = GhosttySelection()
        guard ghostty_terminal_select_word_between(terminal, &forwardOpts, &firstWord) == GHOSTTY_SUCCESS,
              ghostty_terminal_select_word_between(terminal, &reverseOpts, &secondWord) == GHOSTTY_SUCCESS
        else {
            terminalLock.unlock()
            return false
        }

        // Order endpoints so forward and backward double-click drags both cover the full outer bounds.
        let isBackward = (endRow < startRow) || (endRow == startRow && endCol < startCol)
        var combined = GhosttySelection()
        combined.rectangle = false
        if isBackward {
            combined.start = secondWord.start
            combined.end = firstWord.end
        } else {
            combined.start = firstWord.start
            combined.end = secondWord.end
        }

        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &combined)
        let handler = updateHandler
        terminalLock.unlock()

        handler?()
        return true
    }

    /// Selects the entire logical line (including soft-wrapped rows) at the 0-based viewport cell.
    @discardableResult
    public func selectLine(col: Int, row: Int) -> Bool {
        terminalLock.lock()
        var point = GhosttyPoint()
        point.tag = GHOSTTY_POINT_TAG_VIEWPORT
        point.value.coordinate = GhosttyPointCoordinate(
            x: UInt16(max(0, col)),
            y: UInt32(max(0, row))
        )

        var ref = GhosttyGridRef()
        guard ghostty_terminal_grid_ref(terminal, point, &ref) == GHOSTTY_SUCCESS else {
            terminalLock.unlock()
            return false
        }

        var options = GhosttyTerminalSelectLineOptions()
        options.size = MemoryLayout<GhosttyTerminalSelectLineOptions>.size
        options.ref = ref
        options.whitespace = nil
        options.whitespace_len = 0
        options.semantic_prompt_boundary = false

        var selection = GhosttySelection()
        guard ghostty_terminal_select_line(terminal, &options, &selection) == GHOSTTY_SUCCESS else {
            terminalLock.unlock()
            return false
        }

        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &selection)
        let handler = updateHandler
        terminalLock.unlock()

        handler?()
        return true
    }

    /// Selects full logical lines spanning from `startRow` through `endRow` (0-based viewport rows).
    @discardableResult
    public func selectLines(startRow: Int, endRow: Int) -> Bool {
        let minRow = max(0, min(startRow, endRow))
        let maxRow = max(0, max(startRow, endRow))
        if minRow == maxRow {
            return selectLine(col: 0, row: minRow)
        }

        terminalLock.lock()
        var topPoint = GhosttyPoint()
        topPoint.tag = GHOSTTY_POINT_TAG_VIEWPORT
        topPoint.value.coordinate = GhosttyPointCoordinate(x: 0, y: UInt32(minRow))

        var bottomPoint = GhosttyPoint()
        bottomPoint.tag = GHOSTTY_POINT_TAG_VIEWPORT
        bottomPoint.value.coordinate = GhosttyPointCoordinate(x: 0, y: UInt32(maxRow))

        var topRef = GhosttyGridRef()
        var bottomRef = GhosttyGridRef()
        guard ghostty_terminal_grid_ref(terminal, topPoint, &topRef) == GHOSTTY_SUCCESS,
              ghostty_terminal_grid_ref(terminal, bottomPoint, &bottomRef) == GHOSTTY_SUCCESS
        else {
            terminalLock.unlock()
            return false
        }

        var topOpts = GhosttyTerminalSelectLineOptions()
        topOpts.size = MemoryLayout<GhosttyTerminalSelectLineOptions>.size
        topOpts.ref = topRef
        topOpts.whitespace = nil
        topOpts.whitespace_len = 0
        topOpts.semantic_prompt_boundary = false

        var bottomOpts = GhosttyTerminalSelectLineOptions()
        bottomOpts.size = MemoryLayout<GhosttyTerminalSelectLineOptions>.size
        bottomOpts.ref = bottomRef
        bottomOpts.whitespace = nil
        bottomOpts.whitespace_len = 0
        bottomOpts.semantic_prompt_boundary = false

        var topSel = GhosttySelection()
        var bottomSel = GhosttySelection()
        guard ghostty_terminal_select_line(terminal, &topOpts, &topSel) == GHOSTTY_SUCCESS,
              ghostty_terminal_select_line(terminal, &bottomOpts, &bottomSel) == GHOSTTY_SUCCESS
        else {
            terminalLock.unlock()
            return false
        }

        var combined = GhosttySelection()
        combined.rectangle = false
        combined.start = topSel.start
        combined.end = bottomSel.end

        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &combined)
        let handler = updateHandler
        terminalLock.unlock()

        handler?()
        return true
    }

    public func clearSelection() {
        terminalLock.lock()
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, nil)
        let handler = updateHandler
        terminalLock.unlock()

        handler?()
    }

    /// Formats the active selection as unwrapped, right-trimmed plain text (matching Ghostty copy).
    public func selectedText() -> String? {
        terminalLock.lock()
        defer { terminalLock.unlock() }

        var selection = GhosttySelection()
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SELECTION, &selection) == GHOSTTY_SUCCESS else {
            return nil
        }

        var formatter: GhosttyFormatter?
        guard ghostty_formatter_terminal_new(nil, &formatter, terminal) == GHOSTTY_SUCCESS,
              let formatter
        else {
            return nil
        }
        defer { ghostty_formatter_free(formatter) }

        var format = GHOSTTY_FORMATTER_FORMAT_PLAIN
        var unwrap = true
        var trim = true
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EMIT, &format)
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrap)
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_TRIM, &trim)
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &selection)

        var needed = 0
        let probe = ghostty_formatter_format_buf(formatter, nil, 0, &needed)
        if probe == GHOSTTY_SUCCESS && needed == 0 {
            return ""
        }
        guard probe == GHOSTTY_OUT_OF_SPACE, needed > 0 else {
            return nil
        }

        var buffer = [UInt8](repeating: 0, count: needed)
        var written = 0
        let result = buffer.withUnsafeMutableBufferPointer { ptr in
            ghostty_formatter_format_buf(formatter, ptr.baseAddress, needed, &written)
        }
        guard result == GHOSTTY_SUCCESS else { return nil }
        return String(decoding: buffer.prefix(written), as: UTF8.self)
    }

    /// Encodes a keyboard event using the terminal's current input modes (application cursor keys,
    /// Kitty keyboard protocol, modifyOtherKeys, backarrow mode, etc.).
    public func encodeKey(
        key: GhosttyKey,
        action: GhosttyKeyAction = GHOSTTY_KEY_ACTION_PRESS,
        mods: GhosttyMods = 0,
        consumedMods: GhosttyMods = 0,
        utf8: String = "",
        unshiftedCodepoint: UInt32 = 0,
        optionAsAlt: GhosttyOptionAsAlt = GHOSTTY_OPTION_AS_ALT_FALSE
    ) -> Data {
        terminalLock.lock()
        defer { terminalLock.unlock() }

        _ = ghostty_key_encoder_set_from_terminal(keyEncoder, terminal)
        var optAsAlt = optionAsAlt
        _ = ghostty_key_encoder_set(keyEncoder, GHOSTTY_KEY_ENCODER_OPT_MACOS_OPTION_AS_ALT, &optAsAlt)

        _ = ghostty_key_event_set_action(keyEvent, action)
        _ = ghostty_key_event_set_key(keyEvent, key)
        _ = ghostty_key_event_set_mods(keyEvent, mods)
        _ = ghostty_key_event_set_consumed_mods(keyEvent, consumedMods)
        _ = ghostty_key_event_set_composing(keyEvent, false)
        _ = ghostty_key_event_set_unshifted_codepoint(keyEvent, unshiftedCodepoint)

        let utf8Bytes = Array(utf8.utf8)
        let encoded: Data = utf8Bytes.withUnsafeBufferPointer { textBuf in
            var ghosttyText = GhosttyString(ptr: textBuf.baseAddress, len: textBuf.count)
            if utf8Bytes.isEmpty {
                ghosttyText = GhosttyString(ptr: nil, len: 0)
            }
            _ = ghostty_key_event_set_utf8(keyEvent, ghosttyText)
            defer {
                _ = ghostty_key_event_set_utf8(keyEvent, GhosttyString(ptr: nil, len: 0))
            }

            var outBuf = [UInt8](repeating: 0, count: 128)
            var written = 0
            let status = outBuf.withUnsafeMutableBufferPointer { ptr in
                ghostty_key_encoder_encode(keyEncoder, keyEvent, ptr.baseAddress, ptr.count, &written)
            }
            if status == GHOSTTY_SUCCESS {
                return Data(outBuf.prefix(written))
            }
            if status == GHOSTTY_OUT_OF_SPACE, written > 0 {
                var dynamicBuf = [UInt8](repeating: 0, count: written)
                var secondWritten = 0
                let secondStatus = dynamicBuf.withUnsafeMutableBufferPointer { ptr in
                    ghostty_key_encoder_encode(keyEncoder, keyEvent, ptr.baseAddress, ptr.count, &secondWritten)
                }
                if secondStatus == GHOSTTY_SUCCESS {
                    return Data(dynamicBuf.prefix(secondWritten))
                }
            }
            return Data()
        }

        return encoded
    }

    /// Encodes clipboard text for PTY input, honoring DEC mode 2004 (bracketed paste).
    public func encodePaste(_ text: String) -> Data {
        guard !text.isEmpty else { return Data() }

        terminalLock.lock()
        var modeConfig = GhosttyTerminalModeConfig(
            mode: ghostty_mode_new(2004, false),
            value: false
        )
        let bracketed: Bool
        if ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MODE, &modeConfig) == GHOSTTY_SUCCESS {
            bracketed = modeConfig.value
        } else {
            bracketed = false
        }
        terminalLock.unlock()

        var mutableBytes = Array(text.utf8).map { CChar(bitPattern: $0) }
        var needed = 0
        let probe = mutableBytes.withUnsafeMutableBufferPointer { inputPtr in
            ghostty_paste_encode(inputPtr.baseAddress, inputPtr.count, bracketed, nil, 0, &needed)
        }

        if probe == GHOSTTY_SUCCESS && needed == 0 {
            return Data()
        }
        guard probe == GHOSTTY_OUT_OF_SPACE, needed > 0 else {
            return Data()
        }

        var output = [UInt8](repeating: 0, count: needed)
        var written = 0
        let result = mutableBytes.withUnsafeMutableBufferPointer { inputPtr in
            output.withUnsafeMutableBufferPointer { outPtr in
                ghostty_paste_encode(
                    inputPtr.baseAddress,
                    inputPtr.count,
                    bracketed,
                    outPtr.baseAddress,
                    needed,
                    &written
                )
            }
        }
        guard result == GHOSTTY_SUCCESS else { return Data() }
        return Data(output.prefix(written))
    }

    /// Captures a complete, lock-free frame snapshot for rendering.
    public func snapshot() -> TerminalSnapshot {
        renderLock.lock()
        defer { renderLock.unlock() }

        // Only hold terminalLock for the fast begin_update + scrollbar + viewport search highlight read.
        terminalLock.lock()
        _ = ghostty_render_state_begin_update(renderState, terminal)
        let scrollbar = readScrollbarLocked()
        let searchHighlights = readViewportSearchHighlightsLocked(scrollbar: scrollbar)
        let currentTheme = theme
        terminalLock.unlock()

        _ = ghostty_render_state_end_update(renderState)

        var cols: UInt16 = 0
        var rows: UInt16 = 0
        _ = ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_COLS, &cols)
        _ = ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_ROWS, &rows)

        var colors = GhosttyRenderStateColors()
        ghostty_sized_init(&colors, MemoryLayout<GhosttyRenderStateColors>.size)
        _ = ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_COLORS, &colors)

        let defaultBg = TerminalRGB(r: colors.background.r, g: colors.background.g, b: colors.background.b)
        let defaultFg = TerminalRGB(r: colors.foreground.r, g: colors.foreground.g, b: colors.foreground.b)
        let cursorRgb = colors.cursor_has_value
            ? TerminalRGB(r: colors.cursor.r, g: colors.cursor.g, b: colors.cursor.b)
            : defaultFg

        var cCursor = GhosttyRenderStateCursor()
        ghostty_sized_init(&cCursor, MemoryLayout<GhosttyRenderStateCursor>.size)
        _ = ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_CURSOR, &cCursor)

        let cursor = TerminalCursor(
            isVisible: cCursor.visible && cCursor.viewport_has_value,
            x: Int(cCursor.viewport_x),
            y: Int(cCursor.viewport_y),
            style: Self.mapCursorStyle(cCursor.visual_style),
            color: cursorRgb
        )

        var grid: [[TerminalCell]] = []
        grid.reserveCapacity(Int(rows))

        var iterPtr: GhosttyRenderStateRowIterator? = rowIterator
        _ = ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &iterPtr)

        var utf8Scratch = [UInt8](repeating: 0, count: 64)

        while ghostty_render_state_row_iterator_next(rowIterator) {
            var cellsPtr: GhosttyRenderStateRowCells? = rowCells
            _ = ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &cellsPtr)

            var rowArray: [TerminalCell] = []
            rowArray.reserveCapacity(Int(cols))

            while ghostty_render_state_row_cells_next(rowCells) {
                var rawCell: GhosttyCell = 0
                _ = ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &rawCell)

                var wide = GHOSTTY_CELL_WIDE_NARROW
                _ = ghostty_cell_get(rawCell, GHOSTTY_CELL_DATA_WIDE, &wide)
                let cellWidth: Int
                switch wide {
                case GHOSTTY_CELL_WIDE_WIDE:
                    cellWidth = 2
                case GHOSTTY_CELL_WIDE_SPACER_TAIL:
                    cellWidth = 0
                default:
                    cellWidth = 1
                }

                var cStyle = GhosttyStyle()
                ghostty_style_default(&cStyle)
                var hasStyling = false
                _ = ghostty_render_state_row_cells_get(
                    rowCells,
                    GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_HAS_STYLING,
                    &hasStyling
                )
                if hasStyling {
                    _ = ghostty_render_state_row_cells_get(
                        rowCells,
                        GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE,
                        &cStyle
                    )
                }

                var cFg = GhosttyColorRgb(r: defaultFg.r, g: defaultFg.g, b: defaultFg.b)
                let fgResult = ghostty_render_state_row_cells_get(
                    rowCells,
                    GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR,
                    &cFg
                )
                var fg = fgResult == GHOSTTY_SUCCESS
                    ? TerminalRGB(r: cFg.r, g: cFg.g, b: cFg.b)
                    : defaultFg

                var cBg = GhosttyColorRgb(r: defaultBg.r, g: defaultBg.g, b: defaultBg.b)
                let bgResult = ghostty_render_state_row_cells_get(
                    rowCells,
                    GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR,
                    &cBg
                )
                var bg = bgResult == GHOSTTY_SUCCESS
                    ? TerminalRGB(r: cBg.r, g: cBg.g, b: cBg.b)
                    : defaultBg

                let flags = cStyle.flags
                if (flags & StyleFlagMask.inverse) != 0 {
                    swap(&fg, &bg)
                }

                var isSelected = false
                _ = ghostty_render_state_row_cells_get(
                    rowCells,
                    GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_SELECTED,
                    &isSelected
                )

                let text = readCellText(scratch: &utf8Scratch)
                let underlineBits = (flags & StyleFlagMask.underlineMask) >> StyleFlagMask.underlineShift

                let style = TerminalCellStyle(
                    foreground: fg,
                    background: bg,
                    isBold: (flags & StyleFlagMask.bold) != 0,
                    isItalic: (flags & StyleFlagMask.italic) != 0,
                    isFaint: (flags & StyleFlagMask.faint) != 0,
                    isUnderline: underlineBits != 0,
                    isStrikethrough: (flags & StyleFlagMask.strikethrough) != 0,
                    isInvisible: (flags & StyleFlagMask.invisible) != 0,
                    isSelected: isSelected
                )

                rowArray.append(TerminalCell(text: text, width: cellWidth, style: style))
            }

            grid.append(rowArray)
        }

        _ = ghostty_render_state_clean(renderState)

        return TerminalSnapshot(
            cols: Int(cols),
            rows: Int(rows),
            isDark: currentTheme.isDark,
            defaultBackground: defaultBg,
            defaultForeground: defaultFg,
            cursorForeground: currentTheme.cursorForeground,
            selectionBackground: currentTheme.selectionBackground,
            selectionForeground: currentTheme.selectionForeground,
            cursor: cursor,
            grid: grid,
            totalRows: Int(scrollbar.total),
            viewportOffsetFromTop: Int(scrollbar.offset),
            scrollOffsetFromBottom: Self.computeScrollOffsetFromBottom(scrollbar),
            searchHighlights: searchHighlights
        )
    }

    // MARK: - Private

    private func applyThemeLocked(_ activeTheme: TerminalTheme) {
        callbackBridge.colorScheme = activeTheme.isDark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT

        var bg = GhosttyColorRgb(r: activeTheme.background.r, g: activeTheme.background.g, b: activeTheme.background.b)
        var fg = GhosttyColorRgb(r: activeTheme.foreground.r, g: activeTheme.foreground.g, b: activeTheme.foreground.b)
        var cursor = GhosttyColorRgb(
            r: activeTheme.cursorBackground.r,
            g: activeTheme.cursorBackground.g,
            b: activeTheme.cursorBackground.b
        )
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &bg)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &fg)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, &cursor)

        if activeTheme.palette.count == 256 {
            let cPalette = activeTheme.palette.map { GhosttyColorRgb(r: $0.r, g: $0.g, b: $0.b) }
            cPalette.withUnsafeBufferPointer { ptr in
                if let base = ptr.baseAddress {
                    _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, base)
                }
            }
        } else {
            _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, nil)
        }
    }

    private func configureDefaults(
        maxScrollbackLines: Int,
        maxScrollbackBytes: Int,
        theme: TerminalTheme
    ) {
        applyThemeLocked(theme)

        var maxBytes = maxScrollbackBytes
        var maxLines = maxScrollbackLines
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &maxBytes)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &maxLines)

        let userdata = Unmanaged.passUnretained(callbackBridge).toOpaque()
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_USERDATA, userdata)

        let colorSchemeCallback: GhosttyTerminalColorSchemeFn = { _, userdata, outScheme in
            guard let userdata, let outScheme else { return false }
            let bridge = Unmanaged<CallbackBridge>.fromOpaque(userdata).takeUnretainedValue()
            outScheme.pointee = bridge.colorScheme
            return true
        }
        _ = ghostty_terminal_set(
            terminal,
            GHOSTTY_TERMINAL_OPT_COLOR_SCHEME,
            unsafeBitCast(colorSchemeCallback, to: UnsafeRawPointer.self)
        )

        let writePtyCallback: GhosttyTerminalWritePtyFn = { _, userdata, bytes, len in
            guard let userdata, let bytes, len > 0 else { return }
            let bridge = Unmanaged<CallbackBridge>.fromOpaque(userdata).takeUnretainedValue()
            let data = Data(bytes: bytes, count: len)
            bridge.onWritePty?(data)
        }
        _ = ghostty_terminal_set(
            terminal,
            GHOSTTY_TERMINAL_OPT_WRITE_PTY,
            unsafeBitCast(writePtyCallback, to: UnsafeRawPointer.self)
        )

        // OSC 7501 Program Status callback. Setting this also enables automatic capability
        // query replies (`ESC ] 7501 ; ? ST`) via `write_pty`.
        let programStatusCallback: GhosttyTerminalProgramStatusFn = { _, userdata, reportPtr in
            guard let userdata, let reportPtr else { return }
            let bridge = Unmanaged<CallbackBridge>.fromOpaque(userdata).takeUnretainedValue()
            guard let handler = bridge.onProgramStatus else { return }

            let raw = reportPtr.pointee
            guard let state = GhosttyTerminalEngine.mapProgramStatusState(raw.state) else { return }
            let kind = GhosttyTerminalEngine.mapProgramStatusKind(raw.kind)
            let progress: Int? = (raw.progress >= 0 && raw.progress <= 100) ? Int(raw.progress) : nil

            let report = ProgramStatusReport(
                state: state,
                kind: kind,
                progress: progress,
                id: GhosttyTerminalEngine.string(from: raw.id),
                app: GhosttyTerminalEngine.string(from: raw.app),
                title: GhosttyTerminalEngine.string(from: raw.title),
                message: GhosttyTerminalEngine.string(from: raw.message)
            )
            handler(report)
        }
        _ = ghostty_terminal_set(
            terminal,
            GHOSTTY_TERMINAL_OPT_PROGRAM_STATUS,
            unsafeBitCast(programStatusCallback, to: UnsafeRawPointer.self)
        )

        let progressReportCallback: GhosttyTerminalProgressReportFn = { _, userdata, reportPtr in
            guard let userdata, let reportPtr else { return }
            let bridge = Unmanaged<CallbackBridge>.fromOpaque(userdata).takeUnretainedValue()
            guard let handler = bridge.onProgressReport else { return }

            let raw = reportPtr.pointee
            let pct: Int? = (raw.progress >= 0 && raw.progress <= 100) ? Int(raw.progress) : nil
            switch raw.state {
            case GHOSTTY_TERMINAL_PROGRESS_STATE_REMOVE:
                handler(nil)
            case GHOSTTY_TERMINAL_PROGRESS_STATE_SET:
                handler(TerminalProgress(state: .set, progress: pct))
            case GHOSTTY_TERMINAL_PROGRESS_STATE_ERROR:
                handler(TerminalProgress(state: .error, progress: pct))
            case GHOSTTY_TERMINAL_PROGRESS_STATE_INDETERMINATE:
                handler(TerminalProgress(state: .indeterminate, progress: nil))
            case GHOSTTY_TERMINAL_PROGRESS_STATE_PAUSE:
                handler(TerminalProgress(state: .pause, progress: pct))
            default:
                break
            }
        }
        _ = ghostty_terminal_set(
            terminal,
            GHOSTTY_TERMINAL_OPT_PROGRESS_REPORT,
            unsafeBitCast(progressReportCallback, to: UnsafeRawPointer.self)
        )

        let semanticPromptCallback: GhosttyTerminalSemanticPromptFn = { _, userdata, eventPtr in
            guard let userdata, let eventPtr else { return }
            guard eventPtr.pointee.kind == GHOSTTY_SEMANTIC_PROMPT_PROMPT_START else { return }
            let bridge = Unmanaged<CallbackBridge>.fromOpaque(userdata).takeUnretainedValue()
            bridge.onPromptStart?()
        }
        _ = ghostty_terminal_set(
            terminal,
            GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT,
            unsafeBitCast(semanticPromptCallback, to: UnsafeRawPointer.self)
        )
    }

    private func readCellText(scratch: inout [UInt8]) -> String {
        var buf = GhosttyBuffer(ptr: nil, cap: 0, len: 0)
        let result = scratch.withUnsafeMutableBufferPointer { ptr -> GhosttyResult in
            buf.ptr = ptr.baseAddress
            buf.cap = ptr.count
            return ghostty_render_state_row_cells_get(
                rowCells,
                GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_UTF8,
                &buf
            )
        }

        if result == GHOSTTY_SUCCESS {
            guard buf.len > 0 else { return "" }
            return String(decoding: scratch.prefix(buf.len), as: UTF8.self)
        }

        if result == GHOSTTY_OUT_OF_SPACE, buf.len > 0 {
            var larger = [UInt8](repeating: 0, count: buf.len)
            let retry = larger.withUnsafeMutableBufferPointer { ptr -> GhosttyResult in
                var retryBuf = GhosttyBuffer(ptr: ptr.baseAddress, cap: ptr.count, len: 0)
                let res = ghostty_render_state_row_cells_get(
                    rowCells,
                    GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_UTF8,
                    &retryBuf
                )
                buf.len = retryBuf.len
                return res
            }
            if retry == GHOSTTY_SUCCESS {
                return String(decoding: larger.prefix(buf.len), as: UTF8.self)
            }
        }

        return ""
    }

    private func readScrollbarLocked() -> GhosttyTerminalScrollbar {
        var scrollbar = GhosttyTerminalScrollbar(total: 0, offset: 0, len: 0)
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SCROLLBAR, &scrollbar)
        return scrollbar
    }

    private func readSearchStatusLocked() -> TerminalSearchStatus {
        guard !activeSearchQuery.isEmpty else { return .empty }
        var total: Int = 0
        _ = ghostty_search_get(search, GHOSTTY_SEARCH_DATA_TOTAL_MATCHES, &total)

        var selected: Int = 0
        let hasSelected = ghostty_search_get(search, GHOSTTY_SEARCH_DATA_SELECTED_INDEX, &selected) == GHOSTTY_SUCCESS
        return TerminalSearchStatus(
            query: activeSearchQuery,
            totalMatches: max(0, total),
            selectedIndex: hasSelected ? selected : nil
        )
    }

    private func readViewportSearchHighlightsLocked(scrollbar: GhosttyTerminalScrollbar) -> [TerminalSearchHighlight] {
        guard !activeSearchQuery.isEmpty else { return [] }

        // Keep viewport matches caught up with any recent writes or scrolling.
        _ = ghostty_search_feed(search)

        var termCols: UInt16 = 0
        var termRows: UInt16 = 0
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_COLS, &termCols)
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ROWS, &termRows)
        let cols = Int(termCols)
        let rows = Int(termRows)
        guard cols > 0, rows > 0 else { return [] }

        var probe = GhosttySelectionBuffer(ptr: nil, cap: 0, len: 0)
        let probeResult = ghostty_search_get(search, GHOSTTY_SEARCH_DATA_VIEWPORT_MATCHES, &probe)
        if probeResult == GHOSTTY_SUCCESS && probe.len == 0 {
            return []
        }
        guard (probeResult == GHOSTTY_OUT_OF_SPACE || probeResult == GHOSTTY_SUCCESS), probe.len > 0 else {
            return []
        }

        var selections = [GhosttySelection](repeating: GhosttySelection(), count: probe.len)
        var filledLen = 0
        let fillResult = selections.withUnsafeMutableBufferPointer { buf -> GhosttyResult in
            var selBuf = GhosttySelectionBuffer(ptr: buf.baseAddress, cap: buf.count, len: 0)
            let res = ghostty_search_get(search, GHOSTTY_SEARCH_DATA_VIEWPORT_MATCHES, &selBuf)
            filledLen = selBuf.len
            return res
        }
        guard fillResult == GHOSTTY_SUCCESS, filledLen > 0 else { return [] }

        var selectedSpan: (startRow: Int, startCol: Int, endRow: Int, endCol: Int)?
        var selectedMatch = GhosttySelection()
        if ghostty_search_get(search, GHOSTTY_SEARCH_DATA_SELECTED_MATCH, &selectedMatch) == GHOSTTY_SUCCESS {
            selectedSpan = resolveViewportSpanLocked(
                selection: selectedMatch,
                rows: rows,
                viewportOffset: Int(scrollbar.offset)
            )
        }

        var highlights: [TerminalSearchHighlight] = []
        highlights.reserveCapacity(filledLen)

        for idx in 0..<min(filledLen, selections.count) {
            guard let span = resolveViewportSpanLocked(
                selection: selections[idx],
                rows: rows,
                viewportOffset: Int(scrollbar.offset)
            ) else {
                continue
            }

            let isSelected: Bool
            if let sel = selectedSpan {
                isSelected = (sel.startRow == span.startRow
                    && sel.startCol == span.startCol
                    && sel.endRow == span.endRow
                    && sel.endCol == span.endCol)
            } else {
                isSelected = false
            }

            let clampedStartRow = max(0, span.startRow)
            let clampedEndRow = min(rows - 1, span.endRow)
            guard clampedStartRow <= clampedEndRow else { continue }

            for row in clampedStartRow...clampedEndRow {
                let cStart = (row == span.startRow) ? max(0, min(cols - 1, span.startCol)) : 0
                let cEnd = (row == span.endRow) ? max(0, min(cols - 1, span.endCol)) : (cols - 1)
                if cStart <= cEnd {
                    highlights.append(
                        TerminalSearchHighlight(
                            row: row,
                            startCol: cStart,
                            endCol: cEnd,
                            isSelected: isSelected
                        )
                    )
                }
            }
        }

        return highlights
    }

    private func resolveViewportSpanLocked(
        selection: GhosttySelection,
        rows: Int,
        viewportOffset: Int
    ) -> (startRow: Int, startCol: Int, endRow: Int, endCol: Int)? {
        var startRef = selection.start
        var endRef = selection.end
        var startPt = GhosttyPointCoordinate(x: 0, y: 0)
        var endPt = GhosttyPointCoordinate(x: 0, y: 0)

        let startInViewport = ghostty_terminal_point_from_grid_ref(
            terminal,
            &startRef,
            GHOSTTY_POINT_TAG_VIEWPORT,
            &startPt
        ) == GHOSTTY_SUCCESS
        let endInViewport = ghostty_terminal_point_from_grid_ref(
            terminal,
            &endRef,
            GHOSTTY_POINT_TAG_VIEWPORT,
            &endPt
        ) == GHOSTTY_SUCCESS

        var r0: Int
        var c0: Int
        var r1: Int
        var c1: Int

        if startInViewport && endInViewport {
            r0 = Int(startPt.y)
            c0 = Int(startPt.x)
            r1 = Int(endPt.y)
            c1 = Int(endPt.x)
        } else {
            // Fall back to screen coordinates for matches straddling the top/bottom viewport edge.
            guard ghostty_terminal_point_from_grid_ref(terminal, &startRef, GHOSTTY_POINT_TAG_SCREEN, &startPt) == GHOSTTY_SUCCESS,
                  ghostty_terminal_point_from_grid_ref(terminal, &endRef, GHOSTTY_POINT_TAG_SCREEN, &endPt) == GHOSTTY_SUCCESS
            else {
                return nil
            }
            r0 = Int(startPt.y) - viewportOffset
            c0 = Int(startPt.x)
            r1 = Int(endPt.y) - viewportOffset
            c1 = Int(endPt.x)
        }

        if r0 > r1 || (r0 == r1 && c0 > c1) {
            swap(&r0, &r1)
            swap(&c0, &c1)
        }

        if r1 < 0 || r0 >= rows {
            return nil
        }
        return (r0, c0, r1, c1)
    }

    private static func computeScrollOffsetFromBottom(_ scrollbar: GhosttyTerminalScrollbar) -> Int {
        let bottomOffset = scrollbar.total > scrollbar.len ? (scrollbar.total - scrollbar.len) : 0
        if scrollbar.offset >= bottomOffset {
            return 0
        }
        return Int(bottomOffset - scrollbar.offset)
    }

    private static func mapCursorStyle(_ style: GhosttyCursorStyle) -> TerminalCursorStyle {
        switch style {
        case GHOSTTY_CURSOR_STYLE_BAR:
            return .bar
        case GHOSTTY_CURSOR_STYLE_UNDERLINE:
            return .underline
        case GHOSTTY_CURSOR_STYLE_BLOCK_HOLLOW:
            return .hollowBlock
        default:
            return .block
        }
    }

    private static func string(from ghosttyString: GhosttyString) -> String {
        guard let ptr = ghosttyString.ptr, ghosttyString.len > 0 else { return "" }
        let buffer = UnsafeBufferPointer(start: ptr, count: ghosttyString.len)
        return String(decoding: buffer, as: UTF8.self)
    }

    private static func mapProgramStatusState(_ state: GhosttyProgramStatusState) -> ProgramStatusState? {
        switch state {
        case GHOSTTY_PROGRAM_STATUS_STATE_IDLE:
            return .idle
        case GHOSTTY_PROGRAM_STATUS_STATE_WORKING:
            return .working
        case GHOSTTY_PROGRAM_STATUS_STATE_DONE:
            return .done
        case GHOSTTY_PROGRAM_STATUS_STATE_BLOCKED:
            return .blocked
        case GHOSTTY_PROGRAM_STATUS_STATE_ERROR:
            return .error
        case GHOSTTY_PROGRAM_STATUS_STATE_CLEAR:
            return .clear
        default:
            return nil
        }
    }

    private static func mapProgramStatusKind(_ kind: GhosttyProgramStatusKind) -> ProgramStatusKind {
        switch kind {
        case GHOSTTY_PROGRAM_STATUS_KIND_PERMISSION:
            return .permission
        case GHOSTTY_PROGRAM_STATUS_KIND_QUESTION:
            return .question
        case GHOSTTY_PROGRAM_STATUS_KIND_AUTH:
            return .auth
        default:
            return .none
        }
    }
}
