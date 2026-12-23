import Foundation
import GhosttyVt
import Observation

/// Live runtime session for one `Procfile` tab: owns a `GhosttyTerminalEngine` (VT state + scrollback),
/// its attached `PtySession` (child process group), watcher error detection, and an optional
/// ANSI-stripped rolling log file.
///
/// Even after the child process exits or is stopped, `ProcessSession` keeps its `GhosttyTerminalEngine`
/// alive so the user can inspect output, scroll back, copy text, or click Restart.
@Observable
@MainActor
public final class ProcessSession: Identifiable {
    public let id: ProcessSelection
    public let projectName: String
    public let entry: ProcfileEntry
    public let workingDirectory: String
    public let terminal: GhosttyTerminalEngine
    public let logFileURL: URL?

    public private(set) var status: ProcessStatus = .stopped
    public private(set) var exitCode: Int32?
    public private(set) var spawnError: String?
    public private(set) var scrollOffsetFromBottom = 0
    public private(set) var hasWarning = false
    public private(set) var lastErrorExcerpt: String?

    public var isRunning: Bool {
        status.isRunning
    }

    private var pty: PtySession?
    private var cols: UInt16 = 80
    private var rows: UInt16 = 24
    private var cellWidthPx: UInt32 = 8
    private var cellHeightPx: UInt32 = 16
    private var runGeneration: UInt64 = 0
    private var stoppedByUser = false

    /// Thread-safe holder for the currently visible `TerminalNSView`'s dirty callback.
    /// Called off-main or on-main; the view coalesces redraws on its own ~60 Hz timer.
    private final class DirtyObserverBox: @unchecked Sendable {
        private let lock = NSLock()
        private var callback: (@Sendable () -> Void)?

        func set(_ observer: (@Sendable () -> Void)?) {
            lock.lock()
            callback = observer
            lock.unlock()
        }

        func notify() {
            lock.lock()
            let current = callback
            lock.unlock()
            current?()
        }
    }

    /// Thread-safe pipeline running off the main thread on the PTY I/O queue:
    /// strips ANSI, writes to rolling log, and feeds `ProcessOutputAnalyzer`.
    private final class OutputPipeline: @unchecked Sendable {
        private let lock = NSLock()
        private var stripper = AnsiStripper()
        private var analyzer: ProcessOutputAnalyzer
        private let logWriter: RollingLogWriter?
        private var lastPublished: ProcessAnalysisUpdate?

        init(command: String, logWriter: RollingLogWriter?) {
            self.analyzer = ProcessOutputAnalyzer(command: command)
            self.logWriter = logWriter
        }

        func startSession(command: String) {
            lock.lock()
            stripper = AnsiStripper()
            analyzer.reset()
            lastPublished = nil
            lock.unlock()
            logWriter?.startNewSession(command: command)
        }

        /// Processes a raw PTY chunk and returns an update only when observed analysis state changed.
        func consume(_ rawData: Data) -> ProcessAnalysisUpdate? {
            lock.lock()
            let plain = stripper.strip(rawData)
            let update = analyzer.processPlainText(plain)
            let changed = (update != lastPublished)
            if changed {
                lastPublished = update
            }
            lock.unlock()

            if !plain.isEmpty {
                logWriter?.append(plain)
            }
            return changed ? update : nil
        }

        func flushForUnexpectedExit() -> String? {
            lock.lock()
            let excerpt = analyzer.flushForUnexpectedExit()
            lock.unlock()
            logWriter?.flushSynchronously()
            return excerpt
        }

        func closeLog() {
            logWriter?.close()
        }
    }

    private let dirtyObserver = DirtyObserverBox()
    private let outputPipeline: OutputPipeline

    public init(
        id: ProcessSelection,
        projectName: String,
        entry: ProcfileEntry,
        workingDirectory: String,
        logsDirectory: URL? = RollingLogWriter.defaultLogsDirectory
    ) throws {
        self.id = id
        self.projectName = projectName
        self.entry = entry
        self.workingDirectory = workingDirectory
        self.terminal = try GhosttyTerminalEngine(cols: 80, rows: 24)

        let writer = logsDirectory.map {
            RollingLogWriter(projectName: projectName, processName: entry.name, baseDirectory: $0)
        }
        self.logFileURL = writer?.fileURL
        self.outputPipeline = OutputPipeline(command: entry.command, logWriter: writer)

        let observerBox = dirtyObserver
        terminal.setUpdateHandler {
            observerBox.notify()
        }
    }

    public nonisolated func setDirtyObserver(_ observer: (@Sendable () -> Void)?) {
        dirtyObserver.set(observer)
    }

    /// Launches the Procfile command inside a fresh login shell PTY.
    public func start(shell: String = PtySession.defaultShell()) {
        stopSynchronously()

        runGeneration &+= 1
        let activeGeneration = runGeneration
        stoppedByUser = false
        exitCode = nil
        spawnError = nil
        hasWarning = false
        lastErrorExcerpt = nil
        outputPipeline.startSession(command: entry.command)

        let engine = terminal
        let pipeline = outputPipeline
        let widthPx = UInt16(clamping: UInt32(cols) * cellWidthPx)
        let heightPx = UInt16(clamping: UInt32(rows) * cellHeightPx)

        do {
            let session = try PtySession(
                configuration: .init(
                    command: entry.command,
                    workingDirectory: workingDirectory,
                    shell: shell,
                    cols: cols,
                    rows: rows,
                    widthPx: widthPx,
                    heightPx: heightPx
                ),
                onOutput: { [weak self, weak engine] data in
                    engine?.feed(data)
                    if let update = pipeline.consume(data) {
                        Task { @MainActor [weak self] in
                            self?.applyAnalysisUpdate(update, generation: activeGeneration)
                        }
                    }
                },
                onExit: { [weak self] code in
                    Task { @MainActor [weak self] in
                        self?.handleProcessExit(code: code, generation: activeGeneration)
                    }
                }
            )

            self.pty = session
            self.status = .running

            engine.setWritePtyHandler { [weak session] reply in
                session?.write(reply)
            }
        } catch {
            self.status = .exited(code: 127)
            self.exitCode = 127
            self.spawnError = error.localizedDescription
            self.lastErrorExcerpt = error.localizedDescription
            let message = "\u{1B}[31mFailed to start process: \(error.localizedDescription)\u{1B}[0m\r\n"
            engine.feed(Data(message.utf8))
        }
    }

    /// Stops the current process group cleanly and starts a brand-new login shell session.
    public func restart(shell: String = PtySession.defaultShell()) {
        let divider = "\r\n\u{1B}[90m--- Restarting \(entry.name) ---\u{1B}[0m\r\n"
        terminal.feed(Data(divider.utf8))
        scrollToBottom()
        start(shell: shell)
    }

    /// Shows a subtle hint in a brand-new idle terminal that has never been started yet.
    public func showNotRunningHint() {
        guard status == .stopped, pty == nil else { return }
        let hint = "\u{1B}[90m[Not running — press Enter to start]\u{1B}[0m\r\n"
        terminal.feed(Data(hint.utf8))
    }

    /// Gracefully stops the process group asynchronously (`SIGINT` -> `SIGTERM` -> `SIGKILL`).
    public func stop() {
        stoppedByUser = true
        terminal.setWritePtyHandler(nil)
        if let pty {
            status = .stopping
            pty.stop()
        } else {
            status = .stopped
        }
    }

    /// Synchronously terminates the process group (used on app quit and clean restart).
    public func stopSynchronously() {
        stoppedByUser = true
        terminal.setWritePtyHandler(nil)
        if let pty {
            pty.terminateSynchronously(graceSeconds: 0.4)
            self.pty = nil
        }
        status = .stopped
    }

    public func closeLog() {
        outputPipeline.closeLog()
    }

    public func resize(cols: UInt16, rows: UInt16, cellWidthPx: UInt32, cellHeightPx: UInt32) {
        let clampedCols = max(1, cols)
        let clampedRows = max(1, rows)
        let clampedW = max(1, cellWidthPx)
        let clampedH = max(1, cellHeightPx)

        guard clampedCols != self.cols
            || clampedRows != self.rows
            || clampedW != self.cellWidthPx
            || clampedH != self.cellHeightPx
        else {
            return
        }

        self.cols = clampedCols
        self.rows = clampedRows
        self.cellWidthPx = clampedW
        self.cellHeightPx = clampedH

        terminal.resize(cols: clampedCols, rows: clampedRows, cellWidthPx: clampedW, cellHeightPx: clampedH)
        pty?.resize(
            cols: clampedCols,
            rows: clampedRows,
            widthPx: UInt16(clamping: UInt32(clampedCols) * clampedW),
            heightPx: UInt16(clamping: UInt32(clampedRows) * clampedH)
        )
    }

    public func sendKey(
        macKeyCode: UInt16,
        modifiers: TerminalKeyModifiers,
        characters: String?,
        charactersIgnoringModifiers: String?,
        isRepeat: Bool
    ) {
        guard isRunning, let pty else { return }

        let key = TerminalKeyMapper.ghosttyKey(forMacKeyCode: macKeyCode)
        let mods = TerminalKeyMapper.ghosttyMods(from: modifiers)
        let action: GhosttyKeyAction = isRepeat ? GHOSTTY_KEY_ACTION_REPEAT : GHOSTTY_KEY_ACTION_PRESS

        let utf8: String
        if modifiers.contains(.control) {
            utf8 = ""
        } else {
            utf8 = TerminalKeyMapper.sanitizedUtf8Text(characters)
        }
        let unshifted = TerminalKeyMapper.unshiftedCodepoint(from: charactersIgnoringModifiers)

        let encoded = terminal.encodeKey(
            key: key,
            action: action,
            mods: mods,
            consumedMods: 0,
            utf8: utf8,
            unshiftedCodepoint: unshifted,
            optionAsAlt: GHOSTTY_OPTION_AS_ALT_FALSE
        )

        if !encoded.isEmpty {
            if scrollOffsetFromBottom > 0 {
                scrollToBottom()
            }
            pty.write(encoded)
        }
    }

    public func sendPaste(_ text: String) {
        guard isRunning, let pty, !text.isEmpty else { return }
        let encoded = terminal.encodePaste(text)
        if !encoded.isEmpty {
            if scrollOffsetFromBottom > 0 {
                scrollToBottom()
            }
            pty.write(encoded)
        }
    }

    public func scroll(deltaRows: Int) {
        terminal.scroll(deltaRows: deltaRows)
        scrollOffsetFromBottom = terminal.scrollOffsetFromBottom()
    }

    public func scrollToBottom() {
        terminal.scrollToBottom()
        scrollOffsetFromBottom = 0
    }

    public func scrollToTop() {
        terminal.scrollToTop()
        scrollOffsetFromBottom = terminal.scrollOffsetFromBottom()
    }

    public func clearTerminal() {
        terminal.clearScreenAndScrollback()
        scrollOffsetFromBottom = 0
    }

    public func setSelection(startCol: Int, startRow: Int, endCol: Int, endRow: Int) {
        terminal.setSelection(startCol: startCol, startRow: startRow, endCol: endCol, endRow: endRow)
    }

    public func clearSelection() {
        terminal.clearSelection()
    }

    public func selectedText() -> String? {
        terminal.selectedText()
    }

    public func snapshot() -> TerminalSnapshot {
        let snap = terminal.snapshot()
        if scrollOffsetFromBottom != snap.scrollOffsetFromBottom {
            scrollOffsetFromBottom = snap.scrollOffsetFromBottom
        }
        return snap
    }

    // MARK: - State Updates

    private func applyAnalysisUpdate(_ update: ProcessAnalysisUpdate, generation: UInt64) {
        guard generation == runGeneration, isRunning else { return }

        hasWarning = update.hasWarning
        if let excerpt = update.lastErrorExcerpt {
            lastErrorExcerpt = excerpt
        } else if update.buildErrorCount == 0 {
            lastErrorExcerpt = nil
        }

        if let count = update.buildErrorCount {
            if count > 0 {
                status = .buildError(count: count)
            } else {
                status = .running
            }
        }
    }

    private func handleProcessExit(code: Int32, generation: UInt64) {
        guard generation == runGeneration else { return }

        self.pty = nil
        self.exitCode = code

        if stoppedByUser {
            self.status = .stopped
            let banner = "\r\n\u{1B}[90m[Stopped — press Enter to restart]\u{1B}[0m\r\n"
            terminal.feed(Data(banner.utf8))
        } else {
            self.status = .exited(code: code)
            if code != 0 {
                if let excerpt = outputPipeline.flushForUnexpectedExit() {
                    self.lastErrorExcerpt = excerpt
                }
                let banner = "\r\n\u{1B}[31m[Process exited with code \(code) — press Enter to restart]\u{1B}[0m\r\n"
                terminal.feed(Data(banner.utf8))
            } else {
                let banner = "\r\n\u{1B}[90m[Process exited with code 0 — press Enter to restart]\u{1B}[0m\r\n"
                terminal.feed(Data(banner.utf8))
            }
        }
    }
}
