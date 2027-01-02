import Foundation

/// Default location and wire types for Prorab's local Unix domain socket control API.
/// Used by `Prorab.app` (`ControlServer`) and `prorab` (`ControlClient`).
public enum ControlSocketPath {
    /// Maximum byte length of `sockaddr_un.sun_path` on macOS (excluding null terminator).
    public static let maxUnixPathBytes = 103

    /// Environment variable supported by both `Prorab.app` and the `prorab` CLI to override the socket path.
    public static let envVarName = "PRORAB_SOCKET"

    /// Default socket path: `~/Library/Application Support/Prorab/control.sock`
    public static var defaultURL: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support", isDirectory: true)

        return base
            .appendingPathComponent("Prorab", isDirectory: true)
            .appendingPathComponent("control.sock", isDirectory: false)
    }

    /// Resolves `--socket <path>` (if provided in `arguments`), then `PRORAB_SOCKET`, otherwise `defaultURL`.
    public static func resolvedURL(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let idx = arguments.firstIndex(of: "--socket"), idx + 1 < arguments.count {
            let raw = arguments[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty {
                return URL(fileURLWithPath: NSString(string: raw).expandingTildeInPath)
            }
        }
        if let raw = environment[envVarName]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty
        {
            return URL(fileURLWithPath: NSString(string: raw).expandingTildeInPath)
        }
        return defaultURL
    }
}

public enum ControlMethod: String, Codable, Sendable {
    case status
    case logs
    case start
    case stop
    case restart
    case reload
    case check
}

public struct ControlRequest: Codable, Equatable, Sendable {
    public var method: ControlMethod
    public var cwd: String?
    public var project: String?
    public var process: String?
    public var processes: [String]?
    public var procfilePath: String?
    public var all: Bool
    public var lines: Int?
    public var errorsOnly: Bool
    public var waitSeconds: Double?

    public init(
        method: ControlMethod,
        cwd: String? = nil,
        project: String? = nil,
        process: String? = nil,
        processes: [String]? = nil,
        procfilePath: String? = nil,
        all: Bool = false,
        lines: Int? = nil,
        errorsOnly: Bool = false,
        waitSeconds: Double? = nil
    ) {
        self.method = method
        self.cwd = cwd
        self.project = project
        self.process = process
        self.processes = processes
        self.procfilePath = procfilePath
        self.all = all
        self.lines = lines
        self.errorsOnly = errorsOnly
        self.waitSeconds = waitSeconds
    }

    /// Unified list of requested process names, supporting both `processes` and legacy single `process`.
    public var requestedProcesses: [String] {
        if let processes, !processes.isEmpty {
            return processes.filter { !$0.isEmpty }
        }
        if let process, !process.isEmpty {
            return [process]
        }
        return []
    }
}

public struct ControlResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let error: String?
    public let status: StatusPayload?
    public let logs: LogsPayload?
    public let processLogs: [LogsPayload]?
    public let healthy: Bool?

    public init(
        ok: Bool,
        error: String? = nil,
        status: StatusPayload? = nil,
        logs: LogsPayload? = nil,
        processLogs: [LogsPayload]? = nil,
        healthy: Bool? = nil
    ) {
        self.ok = ok
        self.error = error
        self.status = status
        self.logs = logs
        self.processLogs = processLogs
        self.healthy = healthy
    }

    public static func failure(_ message: String) -> ControlResponse {
        ControlResponse(ok: false, error: message)
    }
}

public struct StatusPayload: Codable, Equatable, Sendable {
    public let projects: [ProjectStatusSnapshot]
    public let runningCount: Int
    public let unhealthyCount: Int

    public init(projects: [ProjectStatusSnapshot]) {
        self.projects = projects
        var running = 0
        var unhealthy = 0
        for project in projects {
            for proc in project.processes {
                if proc.isRunning { running += 1 }
                if proc.isUnhealthy { unhealthy += 1 }
            }
        }
        self.runningCount = running
        self.unhealthyCount = unhealthy
    }
}

public struct ProjectStatusSnapshot: Codable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let procfilePath: String
    public let workingDirectory: String
    public let fileExists: Bool
    public let loadError: String?
    public let parseIssues: [String]
    public let processes: [ProcessStatusSnapshot]

    public init(
        id: UUID,
        name: String,
        procfilePath: String,
        workingDirectory: String,
        fileExists: Bool,
        loadError: String?,
        parseIssues: [String],
        processes: [ProcessStatusSnapshot]
    ) {
        self.id = id
        self.name = name
        self.procfilePath = procfilePath
        self.workingDirectory = workingDirectory
        self.fileExists = fileExists
        self.loadError = loadError
        self.parseIssues = parseIssues
        self.processes = processes
    }
}

public struct ProgramStatusSnapshot: Codable, Equatable, Sendable {
    public let state: String
    public let kind: String?
    public let progress: Int?
    public let app: String?
    public let title: String?
    public let message: String?
    public let summary: String?

    public init(record: ProgramStatusRecord) {
        self.state = record.state.rawValue
        self.kind = record.kind == .none ? nil : record.kind.rawValue
        self.progress = record.progress
        self.app = record.app.isEmpty ? nil : record.app
        self.title = record.title.isEmpty ? nil : record.title
        self.message = record.message.isEmpty ? nil : record.message
        self.summary = record.displaySummary
    }
}

public struct ProcessStatusSnapshot: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let command: String
    public let state: String
    public let isRunning: Bool
    public let isStarting: Bool?
    public let isUnhealthy: Bool
    public let pid: Int32?
    public let uptimeSeconds: Int?
    public let listeningPorts: [Int]?
    public let buildErrorCount: Int?
    public let exitCode: Int32?
    public let hasWarning: Bool
    public let programStatus: ProgramStatusSnapshot?
    public let progress: TerminalProgress?
    public let sdNotifyState: String?
    public let sdNotifyStatus: String?
    public let lastErrorExcerpt: String?
    public let logPath: String?

    public init(
        entry: ProcfileEntry,
        status: ProcessStatus,
        isStarting: Bool = false,
        pid: Int32? = nil,
        uptimeSeconds: Int? = nil,
        listeningPorts: [Int] = [],
        hasWarning: Bool,
        programStatus: ProgramStatusRecord?,
        progress: TerminalProgress? = nil,
        sdNotifyState: SdNotifyLifecycle? = nil,
        sdNotifyStatus: String? = nil,
        lastErrorExcerpt: String?,
        logPath: String?
    ) {
        self.id = entry.id
        self.name = entry.name
        self.command = entry.command
        self.isRunning = status.isRunning
        self.isStarting = isStarting ? true : nil
        self.isUnhealthy = status.isUnhealthy
        self.pid = pid
        self.uptimeSeconds = uptimeSeconds
        self.listeningPorts = listeningPorts.isEmpty ? nil : listeningPorts
        self.hasWarning = hasWarning
        self.programStatus = programStatus.map(ProgramStatusSnapshot.init(record:))
        self.progress = progress
        self.sdNotifyState = sdNotifyState?.rawValue
        self.sdNotifyStatus = sdNotifyStatus
        self.lastErrorExcerpt = lastErrorExcerpt
        self.logPath = logPath

        switch status {
        case .stopped:
            self.state = "stopped"
            self.buildErrorCount = nil
            self.exitCode = nil
        case .stopping:
            self.state = "stopping"
            self.buildErrorCount = nil
            self.exitCode = nil
        case .running:
            self.state = "running"
            self.buildErrorCount = nil
            self.exitCode = nil
        case .needsAttention:
            self.state = "needs_attention"
            self.buildErrorCount = nil
            self.exitCode = nil
        case .programError:
            self.state = "program_error"
            self.buildErrorCount = nil
            self.exitCode = nil
        case let .buildError(count):
            self.state = "build_error"
            self.buildErrorCount = count
            self.exitCode = nil
        case let .exited(code):
            self.state = "exited"
            self.buildErrorCount = nil
            self.exitCode = code
        }
    }
}

public struct LogsPayload: Codable, Equatable, Sendable {
    public let projectName: String
    public let processName: String
    public let logPath: String?
    public let lastErrorExcerpt: String?
    public let lines: [String]

    public init(
        projectName: String,
        processName: String,
        logPath: String?,
        lastErrorExcerpt: String?,
        lines: [String]
    ) {
        self.projectName = projectName
        self.processName = processName
        self.logPath = logPath
        self.lastErrorExcerpt = lastErrorExcerpt
        self.lines = lines
    }
}
