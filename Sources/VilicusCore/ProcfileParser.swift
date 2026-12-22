import Foundation

/// A single parsed process definition from a Procfile (`name: command`).
public struct ProcfileEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let command: String
    /// 1-based line number in the source Procfile.
    public let lineNumber: Int

    public init(name: String, command: String, lineNumber: Int) {
        // Include lineNumber so duplicate names still have distinct SwiftUI list identities.
        self.id = "\(lineNumber):\(name)"
        self.name = name
        self.command = command
        self.lineNumber = lineNumber
    }
}

/// A malformed line or warning found while parsing a Procfile.
public struct ProcfileIssue: Identifiable, Equatable, Sendable {
    public let id: String
    public let lineNumber: Int
    public let line: String
    public let message: String

    public init(lineNumber: Int, line: String, message: String) {
        self.id = "\(lineNumber):\(message)"
        self.lineNumber = lineNumber
        self.line = line
        self.message = message
    }
}

public struct ProcfileParseResult: Equatable, Sendable {
    public let entries: [ProcfileEntry]
    public let issues: [ProcfileIssue]

    public init(entries: [ProcfileEntry], issues: [ProcfileIssue]) {
        self.entries = entries
        self.issues = issues
    }
}

/// Parses Foreman-style Procfile documents (`name: command`).
/// Splits on the first colon only so URLs and env vars containing colons stay intact in `command`.
public enum ProcfileParser {
    public static func parse(contentsOf url: URL) throws -> ProcfileParseResult {
        let content = try String(contentsOf: url, encoding: .utf8)
        return parse(content)
    }

    public static func parse(_ content: String) -> ProcfileParseResult {
        let normalized = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var entries: [ProcfileEntry] = []
        var issues: [ProcfileIssue] = []
        var seenNames = Set<String>()

        for (index, rawLine) in normalized.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let lineNumber = index + 1
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                continue
            }

            guard let colonIndex = trimmed.firstIndex(of: ":") else {
                issues.append(
                    ProcfileIssue(
                        lineNumber: lineNumber,
                        line: trimmed,
                        message: "Missing ':' separator."
                    )
                )
                continue
            }

            let name = trimmed[..<colonIndex].trimmingCharacters(in: .whitespaces)
            let commandStart = trimmed.index(after: colonIndex)
            let command = trimmed[commandStart...].trimmingCharacters(in: .whitespaces)

            if name.isEmpty {
                issues.append(
                    ProcfileIssue(
                        lineNumber: lineNumber,
                        line: trimmed,
                        message: "Process name is empty."
                    )
                )
                continue
            }

            if command.isEmpty {
                issues.append(
                    ProcfileIssue(
                        lineNumber: lineNumber,
                        line: trimmed,
                        message: "Command for '\(name)' is empty."
                    )
                )
                continue
            }

            if !seenNames.insert(name).inserted {
                issues.append(
                    ProcfileIssue(
                        lineNumber: lineNumber,
                        line: trimmed,
                        message: "Duplicate process name '\(name)'."
                    )
                )
            }

            entries.append(ProcfileEntry(name: name, command: command, lineNumber: lineNumber))
        }

        return ProcfileParseResult(entries: entries, issues: issues)
    }
}
