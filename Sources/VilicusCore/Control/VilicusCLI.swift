import Foundation

/// Outcome of executing a `vilicus` CLI command.
public struct CLIResult: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// Core command runner for the `vilicus` CLI (used by `VilicusCLI` executable and unit tests).
/// Talks to the running `Vilicus.app` over its local Unix domain socket (`ControlClient`).
public enum VilicusCLIRunner {
    public static let usageText = """
    Usage: vilicus <command> [options]

    Commands:
      status [process]                  Show process statuses (auto-matches current directory)
      check [process]                   Exit 0 if healthy, 1 if any error/crash/attention prompt
      logs <process>                    Tail ANSI-stripped process logs or last error
      start [process | procfile-path]   Start process/project, or register & run a Procfile path
      stop [process]                    Stop process or project
      restart [process | procfile-path] Restart process/project, or register & restart a Procfile path
      reload                            Re-read Procfile from disk and restart project
      skill [--install [dir]]           Print or install the portable agent SKILL.md
      help                              Show this help

    Common options:
      -p, --project <name|path>         Target a specific project (defaults to matching cwd)
      -a, --all                         Target all registered projects
      --json                            Emit machine-readable JSON
      --socket <path>                   Override control socket path (or VILICUS_SOCKET env var)

    Command options:
      --wait <duration>                 Wait up to N seconds (e.g. 5, 5s, 500ms) for state to settle
      -n, --lines <count>               Number of log lines to show (default: 80)
      --errors                          Show only the captured last error excerpt (logs)
      --path                            Print only the log file path (logs)

    Exit codes:
      0  Success (and healthy for `check`)
      1  Unhealthy process (`check`) or command failed
      2  Invalid arguments
      3  Vilicus.app is not running
    """

    public static func run(
        arguments: [String],
        cwd: String = FileManager.default.currentDirectoryPath,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaultSocketURL: URL = ControlSocketPath.defaultURL
    ) -> CLIResult {
        guard let first = arguments.first else {
            return CLIResult(exitCode: 2, stderr: usageText + "\n")
        }

        if first == "help" || first == "-h" || first == "--help" {
            return CLIResult(exitCode: 0, stdout: usageText + "\n")
        }

        if first == "--version" || first == "-V" {
            return CLIResult(exitCode: 0, stdout: "\(VilicusInfo.appName) \(VilicusInfo.version)\n")
        }

        if first == "skill" {
            return runSkillCommand(arguments: Array(arguments.dropFirst()), cwd: cwd)
        }

        let parsed: ParsedInvocation
        do {
            parsed = try parse(arguments: arguments, cwd: cwd, environment: environment, defaultSocketURL: defaultSocketURL)
        } catch let error as ParseError {
            return CLIResult(exitCode: 2, stderr: "Error: \(error.message)\nRun `vilicus help` for usage.\n")
        } catch {
            return CLIResult(exitCode: 2, stderr: "Error: \(error.localizedDescription)\n")
        }

        let client = ControlClient(socketURL: parsed.socketURL)
        let response: ControlResponse
        do {
            let clientTimeout = max(10.0, (parsed.request.waitSeconds ?? 0) + 10.0)
            response = try client.send(parsed.request, timeoutSeconds: clientTimeout)
        } catch let error as ControlClientError {
            if case .appNotRunning = error {
                if parsed.jsonOutput {
                    let payload = ControlResponse.failure(error.localizedDescription)
                    return CLIResult(exitCode: 3, stdout: encodeJSON(payload) + "\n")
                }
                return CLIResult(exitCode: 3, stderr: "\(error.localizedDescription)\n")
            }
            if parsed.jsonOutput {
                let payload = ControlResponse.failure(error.localizedDescription)
                return CLIResult(exitCode: 1, stdout: encodeJSON(payload) + "\n")
            }
            return CLIResult(exitCode: 1, stderr: "\(error.localizedDescription)\n")
        } catch {
            return CLIResult(exitCode: 1, stderr: "\(error.localizedDescription)\n")
        }

        if parsed.jsonOutput {
            let exitCode: Int32
            if !response.ok {
                exitCode = 1
            } else if parsed.request.method == .check {
                exitCode = (response.healthy == true) ? 0 : 1
            } else {
                exitCode = 0
            }
            return CLIResult(exitCode: exitCode, stdout: encodeJSON(response) + "\n")
        }

        guard response.ok else {
            let message = response.error ?? "Command failed."
            return CLIResult(exitCode: 1, stderr: "Error: \(message)\n")
        }

        switch parsed.request.method {
        case .status, .start, .stop, .restart, .reload:
            guard let status = response.status else {
                return CLIResult(exitCode: 0)
            }
            return CLIResult(exitCode: 0, stdout: formatStatus(status, verboseErrors: false))

        case .check:
            guard let status = response.status else {
                return CLIResult(exitCode: response.healthy == true ? 0 : 1)
            }
            let isHealthy = response.healthy == true
            if isHealthy {
                return CLIResult(exitCode: 0, stdout: formatCheckOK(status))
            } else {
                return CLIResult(exitCode: 1, stdout: formatStatus(status, verboseErrors: true))
            }

        case .logs:
            guard let logs = response.logs else {
                return CLIResult(exitCode: 0)
            }
            return formatLogs(logs, pathOnly: parsed.pathOnly, errorsOnly: parsed.request.errorsOnly)
        }
    }

    private static func runSkillCommand(arguments: [String], cwd: String) -> CLIResult {
        if arguments.isEmpty {
            return CLIResult(exitCode: 0, stdout: VilicusSkill.markdown)
        }

        if arguments.count == 1, arguments[0] == "-h" || arguments[0] == "--help" {
            return CLIResult(
                exitCode: 0,
                stdout: "Usage: vilicus skill [--install [directory]]\nDefaults to ~/.agents/skills/vilicus/SKILL.md when --install is passed.\n"
            )
        }

        guard arguments[0] == "--install" else {
            return CLIResult(exitCode: 2, stderr: "Error: Unknown option '\(arguments[0])' for `skill`. Use `vilicus skill [--install [dir]]`.\n")
        }

        if arguments.count > 2 {
            return CLIResult(exitCode: 2, stderr: "Error: Unexpected extra argument '\(arguments[2])'.\n")
        }

        let targetDirectory: URL
        if arguments.count == 2 {
            let raw = arguments[1]
            if raw.hasPrefix("/") {
                targetDirectory = URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL
            } else if raw.hasPrefix("~") {
                let expanded = NSString(string: raw).expandingTildeInPath
                targetDirectory = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
            } else {
                targetDirectory = URL(fileURLWithPath: cwd, isDirectory: true)
                    .appendingPathComponent(raw, isDirectory: true)
                    .standardizedFileURL
            }
        } else {
            targetDirectory = VilicusSkill.defaultInstallDirectory
        }

        do {
            let installedURL = try VilicusSkill.install(into: targetDirectory)
            return CLIResult(exitCode: 0, stdout: "Installed Vilicus skill to \(installedURL.path)\n")
        } catch {
            return CLIResult(exitCode: 1, stderr: "Error: Failed to install skill: \(error.localizedDescription)\n")
        }
    }

    // MARK: - Argument Parsing

    private struct ParseError: Error {
        let message: String
    }

    private struct ParsedInvocation {
        let request: ControlRequest
        let socketURL: URL
        let jsonOutput: Bool
        let pathOnly: Bool
    }

    private static func parse(
        arguments: [String],
        cwd: String,
        environment: [String: String],
        defaultSocketURL: URL
    ) throws -> ParsedInvocation {
        guard let subcommand = arguments.first else {
            throw ParseError(message: "Missing command.")
        }

        let method: ControlMethod
        switch subcommand {
        case "status":
            method = .status
        case "check":
            method = .check
        case "logs":
            method = .logs
        case "start":
            method = .start
        case "stop":
            method = .stop
        case "restart":
            method = .restart
        case "reload":
            method = .reload
        default:
            throw ParseError(message: "Unknown command '\(subcommand)'.")
        }

        var project: String?
        var all = false
        var jsonOutput = false
        var errorsOnly = false
        var pathOnly = false
        var lines: Int?
        var waitSeconds: Double?
        var socketOverride: String?
        var positionals: [String] = []

        var index = 1
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "-p", "--project":
                index += 1
                guard index < arguments.count else {
                    throw ParseError(message: "\(arg) requires a project name or path.")
                }
                project = arguments[index]

            case "-a", "--all":
                all = true

            case "--json":
                jsonOutput = true

            case "--errors":
                guard method == .logs else {
                    throw ParseError(message: "--errors is only valid with `logs`.")
                }
                errorsOnly = true

            case "--path":
                guard method == .logs else {
                    throw ParseError(message: "--path is only valid with `logs`.")
                }
                pathOnly = true

            case "-n", "--lines":
                guard method == .logs else {
                    throw ParseError(message: "\(arg) is only valid with `logs`.")
                }
                index += 1
                guard index < arguments.count, let value = Int(arguments[index]), value > 0 else {
                    throw ParseError(message: "\(arg) requires a positive integer.")
                }
                lines = value

            case "--wait":
                guard method == .start || method == .restart || method == .reload || method == .check else {
                    throw ParseError(message: "--wait is only valid with start, restart, reload, or check.")
                }
                index += 1
                guard index < arguments.count else {
                    throw ParseError(message: "--wait requires a duration (e.g. 5 or 5s).")
                }
                waitSeconds = try parseDurationSeconds(arguments[index])

            case "--socket":
                index += 1
                guard index < arguments.count else {
                    throw ParseError(message: "--socket requires a path.")
                }
                socketOverride = arguments[index]

            case "-h", "--help":
                throw ParseError(message: usageText)

            default:
                if arg.hasPrefix("-") {
                    throw ParseError(message: "Unknown option '\(arg)'.")
                }
                positionals.append(arg)
            }
            index += 1
        }

        if positionals.count > 1 {
            throw ParseError(message: "Unexpected extra argument '\(positionals[1])'.")
        }

        var processName: String?
        var procfilePath: String?

        if let target = positionals.first {
            switch method {
            case .start, .restart:
                if looksLikeProcfilePath(target, cwd: cwd) {
                    procfilePath = target
                } else {
                    processName = target
                }
            case .reload:
                throw ParseError(message: "`reload` does not take a positional argument; use --project or --all.")
            case .status, .check, .logs, .stop:
                processName = target
            }
        }

        if method == .logs && (processName == nil || processName?.isEmpty == true) {
            throw ParseError(message: "`logs` requires a process name (e.g. `vilicus logs web`).")
        }

        let socketURL: URL
        if let socketOverride, !socketOverride.isEmpty {
            socketURL = URL(fileURLWithPath: NSString(string: socketOverride).expandingTildeInPath)
        } else if let envSocket = environment["VILICUS_SOCKET"], !envSocket.isEmpty {
            socketURL = URL(fileURLWithPath: NSString(string: envSocket).expandingTildeInPath)
        } else {
            socketURL = defaultSocketURL
        }

        let request = ControlRequest(
            method: method,
            cwd: cwd,
            project: project,
            process: processName,
            procfilePath: procfilePath,
            all: all,
            lines: lines,
            errorsOnly: errorsOnly,
            waitSeconds: waitSeconds
        )

        return ParsedInvocation(
            request: request,
            socketURL: socketURL,
            jsonOutput: jsonOutput,
            pathOnly: pathOnly
        )
    }

    private static func parseDurationSeconds(_ raw: String) throws -> Double {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let seconds: Double?
        if trimmed.hasSuffix("ms") {
            let num = String(trimmed.dropLast(2))
            seconds = Double(num).map { $0 / 1_000.0 }
        } else if trimmed.hasSuffix("s") {
            let num = String(trimmed.dropLast(1))
            seconds = Double(num)
        } else {
            seconds = Double(trimmed)
        }

        guard let seconds, seconds.isFinite, seconds >= 0 else {
            throw ParseError(message: "Invalid duration '\(raw)'. Expected seconds (e.g. 5, 2.5s, 500ms).")
        }
        return seconds
    }

    /// Distinguishes a Procfile path (`./Procfile.dev`, `/path/to/Procfile`, or an existing file in `cwd`)
    /// from a process name (`web`, `js`, `sidekiq`).
    static func looksLikeProcfilePath(_ target: String, cwd: String) -> Bool {
        if target.contains("/") || target.hasPrefix(".") || target.hasPrefix("~") {
            return true
        }
        let candidate = URL(fileURLWithPath: cwd, isDirectory: true)
            .appendingPathComponent(target)
            .standardizedFileURL
            .path
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: candidate, isDirectory: &isDir) && !isDir.boolValue
    }

    // MARK: - Formatting

    private static func formatStatus(_ payload: StatusPayload, verboseErrors: Bool) -> String {
        if payload.projects.isEmpty {
            return "No projects registered in Vilicus.\n"
        }

        var lines: [String] = []
        for (projectIndex, project) in payload.projects.enumerated() {
            if projectIndex > 0 {
                lines.append("")
            }
            lines.append("\(project.name) (\(project.procfilePath))")
            if let loadError = project.loadError {
                lines.append("  ERROR: \(loadError)")
            }
            for issue in project.parseIssues {
                lines.append("  WARN: \(issue)")
            }

            let nameWidth = max(8, project.processes.map(\.name.count).max() ?? 8)
            for proc in project.processes {
                let paddedName = proc.name.padding(toLength: nameWidth, withPad: " ", startingAt: 0)
                let stateLabel = compactStateLabel(for: proc)
                let paddedState = stateLabel.padding(toLength: 12, withPad: " ", startingAt: 0)

                var detail = ""
                if let summary = proc.programStatus?.summary, !summary.isEmpty {
                    detail = summary
                } else if let excerpt = proc.lastErrorExcerpt, !excerpt.isEmpty {
                    detail = firstNonEmptyLine(in: excerpt)
                }

                if detail.isEmpty {
                    lines.append("  \(paddedName)  \(stateLabel)")
                } else {
                    lines.append("  \(paddedName)  \(paddedState)  \(detail)")
                }

                if verboseErrors && proc.isUnhealthy {
                    if let excerpt = proc.lastErrorExcerpt, !excerpt.isEmpty {
                        for errLine in excerpt.split(separator: "\n", omittingEmptySubsequences: false).prefix(12) {
                            lines.append("    | \(errLine)")
                        }
                    }
                    if let logPath = proc.logPath {
                        lines.append("    log: \(logPath)")
                    }
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func formatCheckOK(_ payload: StatusPayload) -> String {
        if payload.projects.isEmpty {
            return "OK (no registered projects)\n"
        }
        let projectSummary = payload.projects.map { project in
            let running = project.processes.filter(\.isRunning).count
            return "\(project.name): \(running)/\(project.processes.count) running"
        }.joined(separator: ", ")
        return "OK (\(projectSummary))\n"
    }

    private static func formatLogs(_ payload: LogsPayload, pathOnly: Bool, errorsOnly: Bool) -> CLIResult {
        if pathOnly {
            guard let path = payload.logPath, !path.isEmpty else {
                return CLIResult(
                    exitCode: 1,
                    stderr: "No log file exists yet for \(payload.projectName)/\(payload.processName) (process has not been started).\n"
                )
            }
            return CLIResult(exitCode: 0, stdout: path + "\n")
        }

        if errorsOnly {
            guard let excerpt = payload.lastErrorExcerpt, !excerpt.isEmpty else {
                return CLIResult(exitCode: 0, stdout: "(no error recorded for \(payload.projectName)/\(payload.processName))\n")
            }
            return CLIResult(exitCode: 0, stdout: excerpt.hasSuffix("\n") ? excerpt : excerpt + "\n")
        }

        if payload.lines.isEmpty {
            return CLIResult(exitCode: 0, stdout: "(no logs yet for \(payload.projectName)/\(payload.processName))\n")
        }
        return CLIResult(exitCode: 0, stdout: payload.lines.joined(separator: "\n") + "\n")
    }

    private static func compactStateLabel(for proc: ProcessStatusSnapshot) -> String {
        switch proc.state {
        case "running":
            if proc.programStatus?.state == "working", let progress = proc.programStatus?.progress {
                return "running \(progress)%"
            }
            if proc.programStatus?.state == "done" {
                return "done"
            }
            return proc.hasWarning ? "running (warn)" : "running"
        case "needs_attention":
            switch proc.programStatus?.kind {
            case "permission":
                return "ALLOW"
            case "question":
                return "ASK"
            case "auth":
                return "AUTH"
            default:
                return "INPUT"
            }
        case "program_error":
            return "ERR"
        case "build_error":
            return "ERR[\(proc.buildErrorCount ?? 1)]"
        case "exited":
            return "EXITED[\(proc.exitCode ?? 0)]"
        case "stopping":
            return "stopping"
        default:
            return "stopped"
        }
    }

    private static func firstNonEmptyLine(in text: String) -> String {
        for raw in text.split(separator: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return ""
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
