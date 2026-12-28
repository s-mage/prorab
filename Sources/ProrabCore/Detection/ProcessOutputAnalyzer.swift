import Foundation

/// Outcome snapshot emitted by `ProcessOutputAnalyzer` after processing a chunk of terminal output.
public struct ProcessAnalysisUpdate: Equatable, Sendable {
    /// Non-nil if a watcher (`tsc` / `esbuild`) explicitly reported a build failure count (`> 0`)
    /// or `0` when the latest build succeeded cleanly.
    public let buildErrorCount: Int?
    /// Captured error lines from the latest failed build (or recent crash tail).
    public let lastErrorExcerpt: String?
    /// Low-confidence generic warning flag (e.g. `EADDRINUSE`, `FATAL`, unhandled Ruby exception).
    public let hasWarning: Bool
    /// True while a known watcher (`tsc` / `esbuild`) is actively running an incremental build.
    public let isBuilding: Bool
    /// True once the process output indicates readiness (clean watcher build or server/worker ready banner).
    public let hasReportedReady: Bool

    public init(
        buildErrorCount: Int?,
        lastErrorExcerpt: String?,
        hasWarning: Bool,
        isBuilding: Bool = false,
        hasReportedReady: Bool = false
    ) {
        self.buildErrorCount = buildErrorCount
        self.lastErrorExcerpt = lastErrorExcerpt
        self.hasWarning = hasWarning
        self.isBuilding = isBuilding
        self.hasReportedReady = hasReportedReady
    }
}

/// Inspects stripped plain-text lines from a running process to detect:
/// 1. `tsc --watch` compilation errors and clean recovery (`Found N errors.` / `Found 0 errors.`)
/// 2. `esbuild --watch` (JS & CSS) compilation errors and clean recovery (`✘ [ERROR]` / `[watch] build finished`)
/// 3. Low-confidence generic error hints (Ruby/Rails/Sidekiq/AnyCable) + a rolling tail buffer
///    for "Copy Last Error" on crashes.
public struct ProcessOutputAnalyzer: Sendable {
    public enum WatcherKind: Equatable, Sendable {
        case typescript
        case esbuild
        case generic
    }

    public let watcherKind: WatcherKind

    private var lineBuffer = ""
    private var recentLines: [String] = []
    private let maxRecentLines = 40

    // TypeScript watch capture state
    private var tscErrorLines: [String] = []
    private var capturingTscError = false

    // esbuild watch capture state
    private var esbuildErrorCountInCurrentBuild = 0
    private var esbuildErrorLines: [String] = []
    private var capturingEsbuildError = false
    private var esbuildErrorContextBudget = 0

    // Published state
    public private(set) var buildErrorCount: Int?
    public private(set) var lastErrorExcerpt: String?
    public private(set) var hasWarning = false
    public private(set) var isBuilding = false
    public private(set) var hasReportedReady = false

    public init(command: String) {
        self.watcherKind = Self.inferWatcherKind(from: command)
    }

    public static func inferWatcherKind(from command: String) -> WatcherKind {
        let lower = command.lowercased()
        if lower.contains("tsc") {
            return .typescript
        }
        if lower.contains("esbuild") || lower.contains("build:css") || lower.contains("build:js") || lower.contains("yarn build") || lower.contains("npm run build") {
            return .esbuild
        }
        return .generic
    }

    /// Resets transient error/warning state (e.g. on process restart).
    public mutating func reset() {
        lineBuffer.removeAll(keepingCapacity: true)
        recentLines.removeAll(keepingCapacity: true)
        tscErrorLines.removeAll(keepingCapacity: true)
        capturingTscError = false
        esbuildErrorCountInCurrentBuild = 0
        esbuildErrorLines.removeAll(keepingCapacity: true)
        capturingEsbuildError = false
        esbuildErrorContextBudget = 0
        buildErrorCount = nil
        lastErrorExcerpt = nil
        hasWarning = false
        isBuilding = false
        hasReportedReady = false
    }

    /// Feeds ANSI-stripped plain text and returns the latest analysis state.
    @discardableResult
    public mutating func processPlainText(_ text: String) -> ProcessAnalysisUpdate {
        guard !text.isEmpty else { return currentUpdate }

        // Normalize CRLF -> LF; for bare CR (progress spinners), keep the last overwritten segment.
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        lineBuffer.append(normalized)

        while let newlineIndex = lineBuffer.firstIndex(of: "\n") {
            var rawLine = String(lineBuffer[..<newlineIndex])
            lineBuffer.removeSubrange(...newlineIndex)

            if let lastCR = rawLine.lastIndex(of: "\r") {
                rawLine = String(rawLine[rawLine.index(after: lastCR)...])
            }
            processLine(rawLine)
        }

        // Guard against unbounded single-line output without newlines.
        if lineBuffer.count > 8_192 {
            let chunk = lineBuffer
            lineBuffer.removeAll(keepingCapacity: true)
            processLine(chunk)
        }

        return currentUpdate
    }

    /// Returns a best-effort crash excerpt when a process exits unexpectedly with a non-zero code.
    public mutating func flushForUnexpectedExit() -> String? {
        if !lineBuffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let remaining = lineBuffer
            lineBuffer.removeAll(keepingCapacity: true)
            processLine(remaining)
        }
        if let lastErrorExcerpt, !lastErrorExcerpt.isEmpty {
            return lastErrorExcerpt
        }
        let nonEmptyTail = recentLines
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .suffix(20)
        guard !nonEmptyTail.isEmpty else { return nil }
        let excerpt = nonEmptyTail.joined(separator: "\n")
        lastErrorExcerpt = excerpt
        return excerpt
    }

    public var currentUpdate: ProcessAnalysisUpdate {
        ProcessAnalysisUpdate(
            buildErrorCount: buildErrorCount,
            lastErrorExcerpt: lastErrorExcerpt,
            hasWarning: hasWarning,
            isBuilding: isBuilding,
            hasReportedReady: hasReportedReady
        )
    }

    // MARK: - Line Processing

    private mutating func processLine(_ line: String) {
        recentLines.append(line)
        if recentLines.count > maxRecentLines {
            recentLines.removeFirst(recentLines.count - maxRecentLines)
        }

        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            capturingTscError = false
            return
        }

        // Run structured watcher detection first (also allow auto-detection from output if generic).
        if watcherKind == .typescript || looksLikeTypeScriptLine(trimmed) {
            if handleTypeScriptLine(line, trimmed: trimmed) {
                return
            }
        }

        if watcherKind == .esbuild || looksLikeEsbuildLine(trimmed) {
            if handleEsbuildLine(line, trimmed: trimmed) {
                return
            }
        }

        if !handleGenericWarningHeuristic(trimmed) {
            detectGenericReadiness(trimmed)
        }
    }

    // MARK: - TypeScript (`tsc --watch`)

    private func looksLikeTypeScriptLine(_ trimmed: String) -> Bool {
        trimmed.contains("Starting compilation in watch mode")
            || trimmed.contains("File change detected. Starting incremental compilation")
            || (trimmed.contains("Found ") && trimmed.contains("Watching for file changes"))
            || trimmed.contains("error TS")
    }

    private mutating func handleTypeScriptLine(_ line: String, trimmed: String) -> Bool {
        if trimmed.contains("Starting compilation in watch mode")
            || trimmed.contains("File change detected. Starting incremental compilation")
        {
            tscErrorLines.removeAll(keepingCapacity: true)
            capturingTscError = false
            isBuilding = true
            hasReportedReady = false
            return true
        }

        if let count = Self.parseTscFoundErrorsCount(trimmed) {
            capturingTscError = false
            isBuilding = false
            if count == 0 {
                buildErrorCount = 0
                lastErrorExcerpt = nil
                hasWarning = false
                hasReportedReady = true
                tscErrorLines.removeAll(keepingCapacity: true)
            } else {
                buildErrorCount = count
                hasReportedReady = false
                let block = tscErrorLines.isEmpty ? trimmed : tscErrorLines.joined(separator: "\n")
                lastErrorExcerpt = block
            }
            return true
        }

        // Capture `src/foo.ts(12,5): error TS2322: ...` or `src/foo.ts:12:5 - error TS2322: ...`
        if trimmed.contains("error TS") {
            capturingTscError = true
            appendCapped(&tscErrorLines, line: line, limit: 80)
            return true
        }

        // Indented continuation lines belonging to a TypeScript error diagnostic.
        if capturingTscError && (line.hasPrefix(" ") || line.hasPrefix("\t")) {
            appendCapped(&tscErrorLines, line: line, limit: 80)
            return true
        }

        capturingTscError = false
        return false
    }

    static func parseTscFoundErrorsCount(_ line: String) -> Int? {
        guard let foundRange = line.range(of: "Found ") else { return nil }
        let afterFound = line[foundRange.upperBound...]
        let digits = afterFound.prefix(while: { $0.isNumber })
        guard !digits.isEmpty, let count = Int(digits) else { return nil }
        let afterDigits = afterFound.dropFirst(digits.count)
        guard afterDigits.hasPrefix(" error.") || afterDigits.hasPrefix(" errors.") else {
            return nil
        }
        return count
    }

    // MARK: - esbuild (`esbuild --watch`)

    private func looksLikeEsbuildLine(_ trimmed: String) -> Bool {
        trimmed.contains("[watch] build")
            || trimmed.contains("✘ [ERROR]")
            || trimmed.contains("X [ERROR]")
            || trimmed.hasPrefix("[ERROR] ")
    }

    private mutating func handleEsbuildLine(_ line: String, trimmed: String) -> Bool {
        if trimmed.contains("[watch] build started") {
            esbuildErrorCountInCurrentBuild = 0
            esbuildErrorLines.removeAll(keepingCapacity: true)
            capturingEsbuildError = false
            esbuildErrorContextBudget = 0
            isBuilding = true
            hasReportedReady = false
            return true
        }

        if trimmed.contains("✘ [ERROR]") || trimmed.contains("X [ERROR]") || trimmed.hasPrefix("[ERROR] ") {
            esbuildErrorCountInCurrentBuild += 1
            capturingEsbuildError = true
            esbuildErrorContextBudget = 8
            appendCapped(&esbuildErrorLines, line: line, limit: 80)
            // Update immediately in case esbuild prints errors before `[watch] build finished`.
            buildErrorCount = esbuildErrorCountInCurrentBuild
            hasReportedReady = false
            lastErrorExcerpt = esbuildErrorLines.joined(separator: "\n")
            return true
        }

        if let failedCount = Self.parseEsbuildFailedCount(trimmed) {
            capturingEsbuildError = false
            esbuildErrorContextBudget = 0
            isBuilding = false
            hasReportedReady = false
            buildErrorCount = max(failedCount, esbuildErrorCountInCurrentBuild)
            lastErrorExcerpt = esbuildErrorLines.isEmpty ? trimmed : esbuildErrorLines.joined(separator: "\n")
            return true
        }

        if trimmed.contains("[watch] build finished") {
            capturingEsbuildError = false
            esbuildErrorContextBudget = 0
            isBuilding = false
            if esbuildErrorCountInCurrentBuild == 0 {
                buildErrorCount = 0
                lastErrorExcerpt = nil
                hasWarning = false
                hasReportedReady = true
                esbuildErrorLines.removeAll(keepingCapacity: true)
            } else {
                buildErrorCount = esbuildErrorCountInCurrentBuild
                hasReportedReady = false
                lastErrorExcerpt = esbuildErrorLines.joined(separator: "\n")
            }
            // Reset per-build counter for the next watch rebuild cycle.
            esbuildErrorCountInCurrentBuild = 0
            esbuildErrorLines.removeAll(keepingCapacity: true)
            return true
        }

        if capturingEsbuildError && esbuildErrorContextBudget > 0 {
            appendCapped(&esbuildErrorLines, line: line, limit: 80)
            esbuildErrorContextBudget -= 1
            lastErrorExcerpt = esbuildErrorLines.joined(separator: "\n")
            if esbuildErrorContextBudget == 0 {
                capturingEsbuildError = false
            }
            return true
        }

        return false
    }

    static func parseEsbuildFailedCount(_ line: String) -> Int? {
        // Matches: "Build failed with 2 errors:" or "1 error"
        if let range = line.range(of: "Build failed with ") {
            let rest = line[range.upperBound...]
            let digits = rest.prefix(while: { $0.isNumber })
            if let count = Int(digits), count > 0 {
                return count
            }
        }
        return nil
    }

    // MARK: - Generic Low-Confidence Warning & Readiness Heuristics

    @discardableResult
    private mutating func handleGenericWarningHeuristic(_ trimmed: String) -> Bool {
        let needles = [
            "Address already in use",
            "EADDRINUSE",
            "FATAL",
            "LoadError",
            "SyntaxError",
            "NameError",
            "NoMethodError",
            "PG::ConnectionBad",
            "Redis::CannotConnectError",
            "ActionView::Template::Error"
        ]
        for needle in needles where trimmed.contains(needle) {
            hasWarning = true
            if buildErrorCount == nil || buildErrorCount == 0 {
                lastErrorExcerpt = recentLines.suffix(12).joined(separator: "\n")
            }
            return true
        }
        return false
    }

    private mutating func detectGenericReadiness(_ trimmed: String) {
        guard !hasReportedReady else { return }
        let lower = trimmed.lowercased()
        if lower.contains("error") || lower.contains("failed") || lower.contains("eaddrinuse") {
            return
        }

        let readinessNeedles = [
            "listening on ",
            "use ctrl-c to stop",
            "starting processing",
            "ready in ",
            "compiled successfully",
            "watching for file changes",
            "ready to accept connections",
            "started supervisor",
            "goodjob started",
            "handle websocket connections at",
            "server is running",
            "server listening",
            "running on http",
            "serving http on",
            "uvicorn running on",
            "application startup complete"
        ]

        for needle in readinessNeedles where lower.contains(needle) {
            hasReportedReady = true
            return
        }

        if Self.looksLikeDoneInTiming(lower) {
            hasReportedReady = true
        }
    }

    /// Matches watcher completion lines like `Done in 142ms.` or `Done in 1.2s`.
    private static func looksLikeDoneInTiming(_ lower: String) -> Bool {
        guard let range = lower.range(of: "done in ") else { return false }
        let rest = lower[range.upperBound...]
        guard let first = rest.first, first.isNumber else { return false }
        return rest.contains("ms") || rest.contains("s")
    }

    private func appendCapped(_ array: inout [String], line: String, limit: Int) {
        if array.count < limit {
            array.append(line)
        }
    }
}
