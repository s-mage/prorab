import Foundation

/// Rolling plain-text line buffer fed from a process's ANSI-stripped PTY output.
/// Preserves the most recent lines so "Copy Last Error" and `prorab logs --errors`
/// can surface a crash tail whenever a process exits with a non-zero exit code.
public struct ProcessOutputAnalyzer: Sendable {
    private var lineBuffer = ""
    private var recentLines: [String] = []
    private let maxRecentLines = 40

    public init() {}

    /// Resets buffered lines (e.g. on process restart).
    public mutating func reset() {
        lineBuffer.removeAll(keepingCapacity: true)
        recentLines.removeAll(keepingCapacity: true)
    }

    /// Feeds ANSI-stripped plain text into the rolling line buffer.
    public mutating func processPlainText(_ text: String) {
        guard !text.isEmpty else { return }

        // Normalize CRLF -> LF; for bare CR (progress spinners), keep the last overwritten segment.
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        lineBuffer.append(normalized)

        while let newlineIndex = lineBuffer.firstIndex(of: "\n") {
            var rawLine = String(lineBuffer[..<newlineIndex])
            lineBuffer.removeSubrange(...newlineIndex)

            if let lastCR = rawLine.lastIndex(of: "\r") {
                rawLine = String(rawLine[rawLine.index(after: lastCR)...])
            }
            appendLine(rawLine)
        }

        // Guard against unbounded single-line output without newlines.
        if lineBuffer.count > 8_192 {
            let chunk = lineBuffer
            lineBuffer.removeAll(keepingCapacity: true)
            appendLine(chunk)
        }
    }

    /// Returns the last non-empty lines captured before an unexpected non-zero exit.
    public mutating func flushForUnexpectedExit() -> String? {
        if !lineBuffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let remaining = lineBuffer
            lineBuffer.removeAll(keepingCapacity: true)
            appendLine(remaining)
        }
        let nonEmptyTail = recentLines
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .suffix(20)
        guard !nonEmptyTail.isEmpty else { return nil }
        return nonEmptyTail.joined(separator: "\n")
    }

    private mutating func appendLine(_ line: String) {
        recentLines.append(line)
        if recentLines.count > maxRecentLines {
            recentLines.removeFirst(recentLines.count - maxRecentLines)
        }
    }
}
