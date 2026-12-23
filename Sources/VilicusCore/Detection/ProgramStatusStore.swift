import Foundation

/// What a running program reports via OSC 7501 (Program Status Protocol).
/// Specification: https://mitchellh.com/writing/program-status-osc7501
/// Full reference: https://www.superlogical.com/rex/docs/build/program-status
public enum ProgramStatusState: String, Equatable, Sendable {
    /// At rest, waiting for the user's next instruction.
    case idle
    /// Running on its own; may carry a `0...100` progress percentage.
    case working
    /// Finished a unit of work and ready for the user to inspect.
    case done
    /// Blocked waiting on human input (`kind` specifies permission, question, or auth).
    case blocked
    /// Failed and stopped.
    case error
    /// Clears the target record and all descendant records beneath it (or all records if `id` is empty).
    case clear
}

/// What a `.blocked` OSC 7501 program needs from the user.
public enum ProgramStatusKind: String, Equatable, Sendable {
    case none
    /// Approval to proceed (e.g. "Apply these changes?").
    case permission
    /// An answer the user must type.
    case question
    /// A login, password, token, or other credential.
    case auth

    /// Compact uppercase badge label for dense sidebar rows.
    public var sidebarLabel: String {
        switch self {
        case .permission:
            return "ALLOW"
        case .question:
            return "ASK"
        case .auth:
            return "AUTH"
        case .none:
            return "INPUT"
        }
    }

    /// Plain-language label for pane headers.
    public var headerLabel: String {
        switch self {
        case .permission:
            return "Permission"
        case .question:
            return "Question"
        case .auth:
            return "Auth"
        case .none:
            return "Needs input"
        }
    }
}

/// Decoded OSC 7501 report delivered synchronously by `libghostty-vt`.
public struct ProgramStatusReport: Equatable, Sendable {
    public let state: ProgramStatusState
    public let kind: ProgramStatusKind
    public let progress: Int?
    public let id: String
    public let app: String
    public let title: String
    public let message: String

    public init(
        state: ProgramStatusState,
        kind: ProgramStatusKind = .none,
        progress: Int? = nil,
        id: String = "",
        app: String = "",
        title: String = "",
        message: String = ""
    ) {
        self.state = state
        self.kind = kind
        self.progress = progress
        self.id = id
        self.app = app
        self.title = title
        self.message = message
    }
}

/// Stored, sanitized OSC 7501 record (with resolved ancestor `app` when queried).
public struct ProgramStatusRecord: Equatable, Sendable {
    public let id: String
    public let state: ProgramStatusState
    public let kind: ProgramStatusKind
    public let progress: Int?
    public let app: String
    public let title: String
    public let message: String
    public let updatedSequence: UInt64

    public init(
        id: String,
        state: ProgramStatusState,
        kind: ProgramStatusKind,
        progress: Int?,
        app: String,
        title: String,
        message: String,
        updatedSequence: UInt64
    ) {
        self.id = id
        self.state = state
        self.kind = kind
        self.progress = progress
        self.app = app
        self.title = title
        self.message = message
        self.updatedSequence = updatedSequence
    }

    /// Concise single-line text suitable for pane headers and error excerpts.
    public var displaySummary: String? {
        switch (title.isEmpty, message.isEmpty) {
        case (false, false):
            return "\(title): \(message)"
        case (false, true):
            return title
        case (true, false):
            return message
        case (true, true):
            return nil
        }
    }
}

/// Sanitizes untrusted OSC 7501 text (`title`, `message`) before rendering outside the terminal grid.
/// Strips Unicode BiDi overrides/isolates, invisible formatting characters, and control scalars
/// per the OSC 7501 security guidance in `ghostty/vt/terminal.h`.
public enum ProgramStatusSanitizer {
    public static func sanitize(_ text: String) -> String {
        guard !text.isEmpty else { return "" }

        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(text.unicodeScalars.count)

        for scalar in text.unicodeScalars {
            if isDisallowedScalar(scalar) {
                continue
            }
            scalars.append(scalar)
        }

        return String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isDisallowedScalar(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        // ASCII control characters & DEL
        if value < 0x20 || value == 0x7F {
            return true
        }
        // C1 control characters
        if value >= 0x80 && value <= 0x9F {
            return true
        }
        switch value {
        case 0x061C, // Arabic Letter Mark
             0x200B...0x200F, // Zero-width space/non-joiner/joiner, LRM, RLM
             0x2028...0x202E, // Line/paragraph separators + LRE/RLE/PDF/LRO/RLO BiDi overrides
             0x2060...0x2069, // Word joiner, invisible operators, LRI/RLI/FSI/PDI BiDi isolates
             0xFEFF: // Zero-width no-break space / BOM
            return true
        default:
            return false
        }
    }
}

/// Per-terminal store for OSC 7501 program status records.
///
/// Implements the full specification rules from `ghostty/vt/terminal.h`:
/// - One record per `id` (empty `id` is the root record); each report replaces its record completely.
/// - `clear` removes `id` and every descendant record matching `"\(id)/"`; empty `id` clears all.
/// - Records with an empty `app` inherit from their nearest ancestor (`a/b` -> `a` -> `""`).
/// - Retains at most `maxRecords` (default 256, minimum 64), evicting the oldest-updated record.
/// - On process exit or new semantic prompt, removes `working`, `blocked`, and `idle` records while
///   preserving `done` and `error` records until seen or restarted.
public struct ProgramStatusStore: Equatable, Sendable {
    public static let defaultMaxRecords = 256
    public static let minimumMaxRecords = 64

    public let maxRecords: Int

    private var records: [String: ProgramStatusRecord] = [:]
    private var sequence: UInt64 = 0

    public init(maxRecords: Int = ProgramStatusStore.defaultMaxRecords) {
        self.maxRecords = max(Self.minimumMaxRecords, min(Self.defaultMaxRecords, maxRecords))
    }

    public var count: Int {
        records.count
    }

    public var isEmpty: Bool {
        records.isEmpty
    }

    /// Applies an incoming OSC 7501 report.
    public mutating func apply(_ report: ProgramStatusReport) {
        if report.state == .clear {
            clear(id: report.id)
            return
        }

        sequence &+= 1
        let normalizedKind: ProgramStatusKind = (report.state == .blocked) ? report.kind : .none
        let normalizedProgress: Int?
        if (report.state == .working || report.state == .blocked),
           let progress = report.progress,
           (0...100).contains(progress)
        {
            normalizedProgress = progress
        } else {
            normalizedProgress = nil
        }

        let record = ProgramStatusRecord(
            id: report.id,
            state: report.state,
            kind: normalizedKind,
            progress: normalizedProgress,
            app: ProgramStatusSanitizer.sanitize(report.app),
            title: ProgramStatusSanitizer.sanitize(report.title),
            message: ProgramStatusSanitizer.sanitize(report.message),
            updatedSequence: sequence
        )

        records[report.id] = record
        evictOldestIfNeeded()
    }

    /// Removes `id` and all descendants beneath `"\(id)/"`. Empty `id` clears every record.
    public mutating func clear(id: String) {
        if id.isEmpty {
            records.removeAll()
            return
        }

        let prefix = id + "/"
        records = records.filter { key, _ in
            key != id && !key.hasPrefix(prefix)
        }
    }

    /// Clears all records (used on process restart or full reset).
    public mutating func reset() {
        records.removeAll()
    }

    /// Lifecycle cleanup per OSC 7501 spec when a command exits or a new shell prompt starts:
    /// removes `working`, `blocked`, and `idle` records while keeping `done` and `error` records.
    public mutating func handleProcessExitOrPromptStart() {
        records = records.filter { _, record in
            record.state == .done || record.state == .error
        }
    }

    /// Clears acknowledged `done` records once the user focuses the pane.
    /// Keeps `blocked` (still waiting on input) and `error` (user may still be inspecting it).
    public mutating func acknowledgeDone() {
        records = records.filter { _, record in
            record.state != .done
        }
    }

    /// Returns a specific record with `app` resolved via ancestor inheritance.
    public func record(for id: String) -> ProgramStatusRecord? {
        guard let raw = records[id] else { return nil }
        return resolveApp(for: raw)
    }

    /// All currently stored records with `app` resolved via ancestor inheritance.
    public var allRecords: [ProgramStatusRecord] {
        records.values
            .sorted { $0.updatedSequence < $1.updatedSequence }
            .map(resolveApp(for:))
    }

    /// Highest-priority active record for compact UI chrome (`blocked > error > working > done > idle`),
    /// breaking ties by most recently updated.
    public var summaryRecord: ProgramStatusRecord? {
        guard let chosen = records.values.max(by: { lhs, rhs in
            let leftPriority = Self.priority(of: lhs.state)
            let rightPriority = Self.priority(of: rhs.state)
            if leftPriority != rightPriority {
                return leftPriority < rightPriority
            }
            return lhs.updatedSequence < rhs.updatedSequence
        }) else {
            return nil
        }

        return resolveApp(for: chosen)
    }

    // MARK: - Private

    private func resolveApp(for record: ProgramStatusRecord) -> ProgramStatusRecord {
        guard record.app.isEmpty else { return record }
        let inherited = inheritedApp(for: record.id)
        guard !inherited.isEmpty else { return record }
        return ProgramStatusRecord(
            id: record.id,
            state: record.state,
            kind: record.kind,
            progress: record.progress,
            app: inherited,
            title: record.title,
            message: record.message,
            updatedSequence: record.updatedSequence
        )
    }

    private func inheritedApp(for id: String) -> String {
        guard !id.isEmpty else { return "" }

        var current = id
        while let slashIndex = current.lastIndex(of: "/") {
            current = String(current[..<slashIndex])
            if let ancestor = records[current], !ancestor.app.isEmpty {
                return ancestor.app
            }
        }

        if let root = records[""], !root.app.isEmpty {
            return root.app
        }
        return ""
    }

    private mutating func evictOldestIfNeeded() {
        while records.count > maxRecords {
            guard let oldestKey = records.min(by: { $0.value.updatedSequence < $1.value.updatedSequence })?.key else {
                break
            }
            records.removeValue(forKey: oldestKey)
        }
    }

    private static func priority(of state: ProgramStatusState) -> Int {
        switch state {
        case .blocked:
            return 5
        case .error:
            return 4
        case .working:
            return 3
        case .done:
            return 2
        case .idle:
            return 1
        case .clear:
            return 0
        }
    }
}
