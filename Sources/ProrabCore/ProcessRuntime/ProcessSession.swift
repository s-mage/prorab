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
    public private(set) var isBuilding = false
    public private(set) var hasReportedReady = false
    public private(set) var startedAt: Date?
    public private(set) var detectedPorts: [Int] = []
    public private(set) var lastErrorExcerpt: String?
    /// Highest-priority active OSC 7501 Program Status record, if the running program reports one.
    public private(set) var programStatus: ProgramStatusRecord?
    /// Active OSC 9;4 progress bar report, if the running program reports one.
    public private(set) var terminalProgress: TerminalProgress?

    /// Process group leader PID while running (or stopping), nil when stopped/exited.
    public var pid: pid_t? {
        isRunning ? pty?.pid : nil
    }

    /// Elapsed uptime in whole seconds since the current run started, nil when not running.
    public var uptimeSeconds: Int? {
        guard isRunning, let startedAt else { return nil }
        return max(0, Int(Date().timeIntervalSince(startedAt)))
    }

    /// Unique sorted TCP ports currently bound in `LISTEN` state by this process tree.
    public func listeningPorts() -> [Int] {
        guard isRunning, let pty else { return [] }
        let ports = pty.listeningPorts()
        if ports != detectedPorts {
            detectedPorts = ports
        }
        return ports
    }

    /// True once a running process has bound a listening port or emitted a readiness signal
    /// and is not actively compiling.
    public func isReady(listeningPorts: [Int]? = nil) -> Bool {
        guard isRunning, !isBuilding else { return false }
        if hasReportedReady { return true }
        let ports = listeningPorts ?? self.listeningPorts()
        return !ports.isEmpty
    }

    /// Inline find-in-scrollback state (`Cmd+F`).
    public var isSearchVisible = false
    public private(set) var searchQuery = ""
    public private(set) var searchTotalMatches = 0
    public private(set) var searchSelectedIndex: Int?
    public private(set) var searchFocusTrigger: UInt64 = 0

    public var isRunning: Bool {
        status.isRunning
    }

    private enum LifecycleState: Equatable {
        case stopped
        case stopping
        case running
        case exited(Int32)
    }

    private var lifecycle: LifecycleState = .stopped
    private var ptyInputMode: PtyInputMode = .normal
    private var buildErrorCount = 0
    private var watcherErrorExcerpt: String?
    private var programErrorExcerpt: String?
    private var exitErrorExcerpt: String?
    private var programStatusStore = ProgramStatusStore()

    private var pty: PtySession?
    private var cols: UInt16 = 80
    private var rows: UInt16 = 24
    private var cellWidthPx: UInt32 = 8
    private var cellHeightPx: UInt32 = 16
    private var runGeneration: UInt64 = 0
    private var stoppedByUser = false

    private final class GenerationBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64 = 0

        func get() -> UInt64 {
            lock.lock()
            let current = value
            lock.unlock()
            return current
        }

        func set(_ newValue: UInt64) {
            lock.lock()
            value = newValue
            lock.unlock()
        }
    }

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

        func flushLog() {
            logWriter?.flushSynchronously()
        }

        func closeLog() {
            logWriter?.close()
        }
    }

    private let dirtyObserver = DirtyObserverBox()
    private let generationBox = GenerationBox()
    private let outputPipeline: OutputPipeline

    public init(
        id: ProcessSelection,
        projectName: String,
        entry: ProcfileEntry,
        workingDirectory: String,
        logsDirectory: URL? = RollingLogWriter.defaultLogsDirectory,
        theme: TerminalTheme = .boringTomorrow
    ) throws {
        self.id = id
        self.projectName = projectName
        self.entry = entry
        self.workingDirectory = workingDirectory
        self.terminal = try GhosttyTerminalEngine(cols: 80, rows: 24, theme: theme)

        let writer = logsDirectory.map {
            RollingLogWriter(projectName: projectName, processName: entry.name, baseDirectory: $0)
        }
        self.logFileURL = writer?.fileURL
        self.outputPipeline = OutputPipeline(command: entry.command, logWriter: writer)

        let observerBox = dirtyObserver
        terminal.setUpdateHandler {
            observerBox.notify()
        }

        let genBox = generationBox
        terminal.setProgramStatusHandler { [weak self] report in
            let generation = genBox.get()
            Task { @MainActor [weak self] in
                self?.applyProgramStatusReport(report, generation: generation)
            }
        }
        terminal.setProgressReportHandler { [weak self] progress in
            let generation = genBox.get()
            Task { @MainActor [weak self] in
                self?.applyProgressReport(progress, generation: generation)
            }
        }
        terminal.setPromptStartHandler { [weak self] in
            let generation = genBox.get()
            Task { @MainActor [weak self] in
                self?.handleSemanticPromptStart(generation: generation)
            }
        }
    }

    public nonisolated func setDirtyObserver(_ observer: (@Sendable () -> Void)?) {
        dirtyObserver.set(observer)
    }

    /// Updates this session's terminal color theme live without disturbing running output.
    public func setTheme(_ theme: TerminalTheme) {
        terminal.setTheme(theme)
    }

    /// Launches the Procfile command inside a fresh login shell PTY.
    public func start(shell: String = PtySession.defaultShell()) {
        stopSynchronously()

        runGeneration &+= 1
        generationBox.set(runGeneration)
        let activeGeneration = runGeneration
        stoppedByUser = false
        ptyInputMode = .normal
        exitCode = nil
        spawnError = nil
        hasWarning = false
        isBuilding = false
        hasReportedReady = false
        startedAt = nil
        detectedPorts = []
        buildErrorCount = 0
        watcherErrorExcerpt = nil
        programErrorExcerpt = nil
        exitErrorExcerpt = nil
        programStatusStore.reset()
        programStatus = nil
        terminalProgress = nil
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
                },
                onInputModeChange: { [weak self] mode in
                    Task { @MainActor [weak self] in
                        self?.applyPtyInputMode(mode, generation: activeGeneration)
                    }
                },
                onListeningPortsChange: { [weak self] ports in
                    Task { @MainActor [weak self] in
                        self?.applyDetectedPorts(ports, generation: activeGeneration)
                    }
                }
            )

            self.pty = session
            self.startedAt = Date()
            self.lifecycle = .running
            recomputeDerivedStatus()

            engine.setWritePtyHandler { [weak session] reply in
                session?.write(reply)
            }
        } catch {
            self.lifecycle = .exited(127)
            self.exitCode = 127
            self.spawnError = error.localizedDescription
            recomputeDerivedStatus()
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
            lifecycle = .stopping
            ptyInputMode = .normal
            recomputeDerivedStatus()
            pty.stop()
        } else {
            lifecycle = .stopped
            startedAt = nil
            detectedPorts = []
            isBuilding = false
            hasReportedReady = false
            ptyInputMode = .normal
            programStatusStore.reset()
            programStatus = nil
            terminalProgress = nil
            programErrorExcerpt = nil
            recomputeDerivedStatus()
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
        lifecycle = .stopped
        startedAt = nil
        detectedPorts = []
        isBuilding = false
        hasReportedReady = false
        programStatusStore.reset()
        programStatus = nil
        terminalProgress = nil
        programErrorExcerpt = nil
        recomputeDerivedStatus()
    }

    /// Acknowledges finished (`done`) OSC 7501 records once the user focuses this pane.
    public func acknowledgeProgramStatus() {
        guard programStatus != nil else { return }
        programStatusStore.acknowledgeDone()
        syncProgramStatusSummary()
    }

    public func flushLog() {
        outputPipeline.flushLog()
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
        if isSearchVisible && !searchQuery.isEmpty {
            applySearchStatus(terminal.searchStatus())
        }
    }

    // MARK: - Search (`Cmd+F`)

    public func openSearch() {
        isSearchVisible = true
        searchFocusTrigger &+= 1
        if !searchQuery.isEmpty {
            applySearchStatus(terminal.setSearchQuery(searchQuery))
        }
    }

    public func closeSearch() {
        isSearchVisible = false
        searchQuery = ""
        searchTotalMatches = 0
        searchSelectedIndex = nil
        terminal.clearSearch()
    }

    public func updateSearchQuery(_ query: String) {
        searchQuery = query
        applySearchStatus(terminal.setSearchQuery(query))
        scrollOffsetFromBottom = terminal.scrollOffsetFromBottom()
    }

    public func findNextMatch() {
        guard !searchQuery.isEmpty else {
            openSearch()
            return
        }
        isSearchVisible = true
        applySearchStatus(terminal.selectNextSearchMatch())
        scrollOffsetFromBottom = terminal.scrollOffsetFromBottom()
    }

    public func findPreviousMatch() {
        guard !searchQuery.isEmpty else {
            openSearch()
            return
        }
        isSearchVisible = true
        applySearchStatus(terminal.selectPreviousSearchMatch())
        scrollOffsetFromBottom = terminal.scrollOffsetFromBottom()
    }

    private func applySearchStatus(_ status: TerminalSearchStatus) {
        searchTotalMatches = status.totalMatches
        searchSelectedIndex = status.selectedIndex
    }

    public func setSelection(startCol: Int, startRow: Int, endCol: Int, endRow: Int) {
        terminal.setSelection(startCol: startCol, startRow: startRow, endCol: endCol, endRow: endRow)
    }

    @discardableResult
    public func selectWord(col: Int, row: Int) -> Bool {
        terminal.selectWord(col: col, row: row)
    }

    @discardableResult
    public func selectWords(startCol: Int, startRow: Int, endCol: Int, endRow: Int) -> Bool {
        terminal.selectWords(startCol: startCol, startRow: startRow, endCol: endCol, endRow: endRow)
    }

    @discardableResult
    public func selectLine(col: Int, row: Int) -> Bool {
        terminal.selectLine(col: col, row: row)
    }

    @discardableResult
    public func selectLines(startRow: Int, endRow: Int) -> Bool {
        terminal.selectLines(startRow: startRow, endRow: endRow)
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
        if isSearchVisible && !searchQuery.isEmpty {
            let status = terminal.searchStatus()
            if searchTotalMatches != status.totalMatches || searchSelectedIndex != status.selectedIndex {
                applySearchStatus(status)
            }
        }
        return snap
    }

    // MARK: - State Updates

    private func applyAnalysisUpdate(_ update: ProcessAnalysisUpdate, generation: UInt64) {
        guard generation == runGeneration, lifecycle == .running else { return }

        hasWarning = update.hasWarning
        isBuilding = update.isBuilding
        hasReportedReady = update.hasReportedReady
        if let excerpt = update.lastErrorExcerpt {
            watcherErrorExcerpt = excerpt
        } else if update.buildErrorCount == 0 {
            watcherErrorExcerpt = nil
        }

        if let count = update.buildErrorCount {
            buildErrorCount = max(0, count)
        }
        recomputeDerivedStatus()
    }

    private func applyProgramStatusReport(_ report: ProgramStatusReport, generation: UInt64) {
        guard generation == runGeneration else { return }
        programStatusStore.apply(report)
        syncProgramStatusSummary()
    }

    private func applyProgressReport(_ progress: TerminalProgress?, generation: UInt64) {
        guard generation == runGeneration, lifecycle == .running else { return }
        guard terminalProgress != progress else { return }
        terminalProgress = progress
        recomputeDerivedStatus()
    }

    private func handleSemanticPromptStart(generation: UInt64) {
        guard generation == runGeneration else { return }
        terminalProgress = nil
        programStatusStore.handleProcessExitOrPromptStart()
        syncProgramStatusSummary()
    }

    private func applyPtyInputMode(_ mode: PtyInputMode, generation: UInt64) {
        guard generation == runGeneration, lifecycle == .running else { return }
        guard ptyInputMode != mode else { return }
        ptyInputMode = mode
        recomputeDerivedStatus()
    }

    private func applyDetectedPorts(_ ports: [Int], generation: UInt64) {
        guard generation == runGeneration, lifecycle == .running else { return }
        guard detectedPorts != ports else { return }
        detectedPorts = ports
    }

    private func syncProgramStatusSummary() {
        let summary = programStatusStore.summaryRecord
        programStatus = summary
        if let summary, summary.state == .error {
            programErrorExcerpt = summary.displaySummary
        } else {
            programErrorExcerpt = nil
        }
        recomputeDerivedStatus()
    }

    private func recomputeDerivedStatus() {
        switch lifecycle {
        case .stopped:
            status = .stopped
        case .stopping:
            status = .stopping
        case let .exited(code):
            status = .exited(code: code)
        case .running:
            if let summary = programStatus, summary.state == .blocked {
                status = .needsAttention(kind: summary.kind)
            } else if let summary = programStatus, summary.state == .error {
                status = .programError
            } else if buildErrorCount > 0 {
                status = .buildError(count: buildErrorCount)
            } else if ptyInputMode == .password {
                status = .needsAttention(kind: .auth)
            } else if ptyInputMode == .interactive {
                status = .needsAttention(kind: .none)
            } else if terminalProgress?.state == .error {
                status = .programError
            } else if terminalProgress?.state == .pause {
                status = .needsAttention(kind: .none)
            } else {
                status = .running
            }
        }

        if let programErrorExcerpt, !programErrorExcerpt.isEmpty {
            lastErrorExcerpt = programErrorExcerpt
        } else if let watcherErrorExcerpt, !watcherErrorExcerpt.isEmpty {
            lastErrorExcerpt = watcherErrorExcerpt
        } else if let exitErrorExcerpt, !exitErrorExcerpt.isEmpty {
            lastErrorExcerpt = exitErrorExcerpt
        } else if let spawnError, !spawnError.isEmpty {
            lastErrorExcerpt = spawnError
        } else {
            lastErrorExcerpt = nil
        }
    }

    private func handleProcessExit(code: Int32, generation: UInt64) {
        guard generation == runGeneration else { return }

        self.pty = nil
        self.startedAt = nil
        self.detectedPorts = []
        self.terminalProgress = nil
        self.isBuilding = false
        self.hasReportedReady = false
        self.ptyInputMode = .normal
        self.exitCode = code

        if stoppedByUser {
            self.lifecycle = .stopped
            self.programStatusStore.reset()
            self.programStatus = nil
            self.programErrorExcerpt = nil
            recomputeDerivedStatus()
            let banner = "\r\n\u{1B}[90m[Stopped — press Enter to restart]\u{1B}[0m\r\n"
            terminal.feed(Data(banner.utf8))
        } else {
            self.lifecycle = .exited(code)
            // Per OSC 7501 spec: drop working/blocked/idle on exit; keep done/error until seen or restarted.
            self.programStatusStore.handleProcessExitOrPromptStart()
            if code != 0 {
                if let excerpt = outputPipeline.flushForUnexpectedExit() {
                    self.exitErrorExcerpt = excerpt
                }
                let banner = "\r\n\u{1B}[31m[Process exited with code \(code) — press Enter to restart]\u{1B}[0m\r\n"
                terminal.feed(Data(banner.utf8))
            } else {
                let banner = "\r\n\u{1B}[90m[Process exited with code 0 — press Enter to restart]\u{1B}[0m\r\n"
                terminal.feed(Data(banner.utf8))
            }
            syncProgramStatusSummary()
        }
    }
}
