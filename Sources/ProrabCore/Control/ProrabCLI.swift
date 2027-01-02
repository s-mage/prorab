import Foundation

/// Outcome of executing a `prorab` CLI command.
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

/// Core command runner for the `prorab` CLI (used by `ProrabCLI` executable and unit tests).
/// Talks to the running `Prorab.app` over its local Unix domain socket (`ControlClient`).
public enum ProrabCLIRunner {
    public static let usageText = """
    Usage: prorab <command> [options]

    Commands:
      status [process...]                 Show process statuses (PID, ports, uptime; auto-matches cwd)
      check [process...]                  Exit 0 if healthy, 1 if any error/crash/attention prompt
      logs [process...]                   Tail ANSI-stripped process logs or errors (`logs --errors` for all)
      start [process... | procfile-path]  Start process(es)/project, or register & run a Procfile path
      stop [process...]                   Stop process(es) or project
      restart [process... | procfile-path] Restart process(es)/project, or register & restart a Procfile path
      reload                              Re-read Procfile from disk and restart project
      skill [--install [dir]]             Print or install the portable agent SKILL.md
      help                                Show this help

    Common options:
      -p, --project <name|path>           Target a specific project (defaults to matching cwd)
      -a, --all                           Target all registered projects
      --launch                            Launch Prorab.app in the background if not running
      --no-launch                         Do not auto-launch Prorab.app (default auto-launches on start/restart/reload)
      --json                              Emit machine-readable JSON
      --socket <path>                     Override control socket path (or PRORAB_SOCKET env var;
                                          default: ~/Library/Application Support/Prorab/control.sock)

    Command options:
      --wait <duration>                   Wait up to N seconds (e.g. 5, 5s, 500ms); returns early on readiness
      -n, --lines <count>                 Number of log lines to show (default: 80)
      --errors                            Show captured error excerpt(s); omit process name for all errors
      --path                              Print only the log file path(s) (logs)

    Exit codes:
      0  Success (and healthy for `check`)
      1  Unhealthy process (`check`) or command failed
      2  Invalid arguments
      3  Prorab.app is not running
    """

    public typealias AppLauncher = @Sendable (_ socketURL: URL) throws -> Void

    public static func run(
        arguments: [String],
        cwd: String = FileManager.default.currentDirectoryPath,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaultSocketURL: URL = ControlSocketPath.defaultURL,
        appLauncher: AppLauncher? = nil,
        launchTimeoutSeconds: Double = 5.0
    ) -> CLIResult {
        guard let first = arguments.first else {
            return CLIResult(exitCode: 2, stderr: usageText + "\n")
        }

        if first == "help" || first == "-h" || first == "--help" {
            return CLIResult(exitCode: 0, stdout: usageText + "\n")
        }

        if first == "--version" || first == "-V" {
            return CLIResult(exitCode: 0, stdout: "\(ProrabInfo.appName) \(ProrabInfo.version)\n")
        }

        if first == "skill" {
            return runSkillCommand(arguments: Array(arguments.dropFirst()), cwd: cwd)
        }

        let parsed: ParsedInvocation
        do {
            parsed = try parse(arguments: arguments, cwd: cwd, environment: environment, defaultSocketURL: defaultSocketURL)
        } catch let error as ParseError {
            return CLIResult(exitCode: 2, stderr: "Error: \(error.message)\nRun `prorab help` for usage.\n")
        } catch {
            return CLIResult(exitCode: 2, stderr: "Error: \(error.localizedDescription)\n")
        }

        let client = ControlClient(socketURL: parsed.socketURL)
        let clientTimeout = max(10.0, (parsed.request.waitSeconds ?? 0) + 10.0)
        let response: ControlResponse
        do {
            response = try sendWithOptionalLaunch(
                client: client,
                request: parsed.request,
                timeoutSeconds: clientTimeout,
                shouldLaunch: parsed.shouldLaunch,
                appLauncher: appLauncher ?? launchAppInBackground,
                launchTimeoutSeconds: launchTimeoutSeconds
            )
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
            if parsed.jsonOutput {
                let payload = ControlResponse.failure(error.localizedDescription)
                return CLIResult(exitCode: 1, stdout: encodeJSON(payload) + "\n")
            }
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
            if let multiLogs = response.processLogs {
                return formatMultiLogs(multiLogs, pathOnly: parsed.pathOnly, errorsOnly: parsed.request.errorsOnly)
            }
            guard let logs = response.logs else {
                return CLIResult(exitCode: 0)
            }
            return formatLogs(logs, pathOnly: parsed.pathOnly, errorsOnly: parsed.request.errorsOnly)
        }
    }

    private static func runSkillCommand(arguments: [String], cwd: String) -> CLIResult {
        if arguments.isEmpty {
            return CLIResult(exitCode: 0, stdout: ProrabSkill.markdown)
        }

        if arguments.count == 1, arguments[0] == "-h" || arguments[0] == "--help" {
            return CLIResult(
                exitCode: 0,
                stdout: "Usage: prorab skill [--install [directory]]\nDefaults to ~/.agents/skills/prorab/SKILL.md when --install is passed.\n"
            )
        }

        guard arguments[0] == "--install" else {
            return CLIResult(exitCode: 2, stderr: "Error: Unknown option '\(arguments[0])' for `skill`. Use `prorab skill [--install [dir]]`.\n")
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
            targetDirectory = ProrabSkill.defaultInstallDirectory
        }

        do {
            let installedURL = try ProrabSkill.install(into: targetDirectory)
            return CLIResult(exitCode: 0, stdout: "Installed Prorab skill to \(installedURL.path)\n")
        } catch {
            return CLIResult(exitCode: 1, stderr: "Error: Failed to install skill: \(error.localizedDescription)\n")
        }
    }

    // MARK: - Background App Launch

    private static func sendWithOptionalLaunch(
        client: ControlClient,
        request: ControlRequest,
        timeoutSeconds: Double,
        shouldLaunch: Bool,
        appLauncher: AppLauncher,
        launchTimeoutSeconds: Double
    ) throws -> ControlResponse {
        do {
            return try client.send(request, timeoutSeconds: timeoutSeconds)
        } catch ControlClientError.appNotRunning {
            guard shouldLaunch else {
                throw ControlClientError.appNotRunning(client.socketURL.path)
            }
        }

        do {
            try appLauncher(client.socketURL)
        } catch {
            throw ControlClientError.appNotRunning(
                "\(client.socketURL.path) — failed to launch \(ProrabInfo.appName).app: \(error.localizedDescription)"
            )
        }

        let deadline = Date().addingTimeInterval(max(0.1, launchTimeoutSeconds))
        while Date() < deadline {
            usleep(100_000)
            do {
                return try client.send(request, timeoutSeconds: timeoutSeconds)
            } catch ControlClientError.appNotRunning {
                continue
            }
        }

        throw ControlClientError.appNotRunning(client.socketURL.path)
    }

    /// Launches `Prorab.app` in the background (`open -g`) without stealing window focus.
    /// Prefers the enclosing `.app` bundle when `prorab` is invoked from inside `Prorab.app/Contents/MacOS/prorab`.
    public static func launchAppInBackground(socketURL: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")

        var args = ["-g"]
        if let bundleURL = enclosingAppBundleURL(executablePath: CommandLine.arguments.first) {
            args += ["-a", bundleURL.path]
        } else {
            args += ["-a", ProrabInfo.appName]
        }

        args += ["--args", "--background"]
        if socketURL.standardizedFileURL != ControlSocketPath.defaultURL.standardizedFileURL {
            args += ["--socket", socketURL.path]
        }

        process.arguments = args
        let stderrPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderrPipe

        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(decoding: errData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let message = errText.isEmpty ? "open exited with status \(process.terminationStatus)" : errText
            throw NSError(
                domain: "ProrabCLI",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }
    }

    static func enclosingAppBundleURL(executablePath: String?) -> URL? {
        guard let executablePath, !executablePath.isEmpty else { return nil }
        let resolved = URL(fileURLWithPath: executablePath).resolvingSymlinksInPath()
        let macOSDir = resolved.deletingLastPathComponent()
        let contentsDir = macOSDir.deletingLastPathComponent()
        let bundleDir = contentsDir.deletingLastPathComponent()
        guard macOSDir.lastPathComponent == "MacOS",
              contentsDir.lastPathComponent == "Contents",
              bundleDir.pathExtension == "app"
        else {
            return nil
        }
        return bundleDir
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
        let shouldLaunch: Bool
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
        var launchFlag: Bool?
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

            case "--launch":
                if launchFlag == false {
                    throw ParseError(message: "Cannot pass both --launch and --no-launch.")
                }
                launchFlag = true

            case "--no-launch":
                if launchFlag == true {
                    throw ParseError(message: "Cannot pass both --launch and --no-launch.")
                }
                launchFlag = false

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

        var processNames: [String] = []
        var procfilePath: String?

        if !positionals.isEmpty {
            switch method {
            case .start, .restart:
                if positionals.count == 1 && looksLikeProcfilePath(positionals[0], cwd: cwd) {
                    procfilePath = positionals[0]
                } else if positionals.count > 1 && positionals.contains(where: { looksLikeProcfilePath($0, cwd: cwd) }) {
                    throw ParseError(message: "Cannot combine a Procfile path with multiple process names.")
                } else {
                    processNames = deduplicatePreservingOrder(positionals)
                }
            case .reload:
                throw ParseError(message: "`reload` does not take a positional argument; use --project or --all.")
            case .status, .check, .logs, .stop:
                processNames = deduplicatePreservingOrder(positionals)
            }
        }

        if method == .logs {
            if processNames.isEmpty && pathOnly {
                throw ParseError(message: "`logs --path` requires a process name (e.g. `prorab logs web --path`).")
            }
            if processNames.isEmpty && !errorsOnly {
                throw ParseError(message: "`logs` requires a process name (e.g. `prorab logs web`), or pass `--errors` to inspect errors across all processes.")
            }
        }

        let socketURL: URL
        if let socketOverride, !socketOverride.isEmpty {
            socketURL = URL(fileURLWithPath: NSString(string: socketOverride).expandingTildeInPath)
        } else if let envSocket = environment[ControlSocketPath.envVarName]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !envSocket.isEmpty
        {
            socketURL = URL(fileURLWithPath: NSString(string: envSocket).expandingTildeInPath)
        } else {
            socketURL = defaultSocketURL
        }

        let request = ControlRequest(
            method: method,
            cwd: cwd,
            project: project,
            process: processNames.count == 1 ? processNames[0] : nil,
            processes: processNames.isEmpty ? nil : processNames,
            procfilePath: procfilePath,
            all: all,
            lines: lines,
            errorsOnly: errorsOnly,
            waitSeconds: waitSeconds
        )

        let defaultAutoLaunch = (method == .start || method == .restart || method == .reload)
        let shouldLaunch = launchFlag ?? defaultAutoLaunch

        return ParsedInvocation(
            request: request,
            socketURL: socketURL,
            jsonOutput: jsonOutput,
            pathOnly: pathOnly,
            shouldLaunch: shouldLaunch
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

    private static func deduplicatePreservingOrder(_ items: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for item in items where !seen.contains(item) {
            seen.insert(item)
            result.append(item)
        }
        return result
    }

    // MARK: - Formatting

    private static func formatStatus(_ payload: StatusPayload, verboseErrors: Bool) -> String {
        if payload.projects.isEmpty {
            return "No projects registered in Prorab.\n"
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

                var trailingParts: [String] = []
                if proc.isRunning {
                    if let pid = proc.pid {
                        trailingParts.append("pid=\(pid)")
                    }
                    if let ports = proc.listeningPorts, !ports.isEmpty {
                        trailingParts.append(ports.map { ":\($0)" }.joined(separator: ","))
                    }
                    if let uptime = proc.uptimeSeconds {
                        trailingParts.append("up \(formatUptime(uptime))")
                    }
                }

                var detail = ""
                if let summary = proc.programStatus?.summary, !summary.isEmpty {
                    detail = summary
                } else if let excerpt = proc.lastErrorExcerpt, !excerpt.isEmpty {
                    detail = firstNonEmptyLine(in: excerpt)
                } else if let sdStatus = proc.sdNotifyStatus, !sdStatus.isEmpty {
                    detail = sdStatus
                }
                if !detail.isEmpty {
                    trailingParts.append(detail)
                }

                if trailingParts.isEmpty {
                    lines.append("  \(paddedName)  \(stateLabel)")
                } else {
                    lines.append("  \(paddedName)  \(paddedState)  \(trailingParts.joined(separator: "  "))")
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

    static func formatUptime(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        if clamped < 60 {
            return "\(clamped)s"
        }
        if clamped < 3_600 {
            return "\(clamped / 60)m"
        }
        if clamped < 86_400 {
            let hours = clamped / 3_600
            let mins = (clamped % 3_600) / 60
            return mins > 0 ? "\(hours)h\(mins)m" : "\(hours)h"
        }
        let days = clamped / 86_400
        let hours = (clamped % 86_400) / 3_600
        return hours > 0 ? "\(days)d\(hours)h" : "\(days)d"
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

    private static func formatMultiLogs(_ payloads: [LogsPayload], pathOnly: Bool, errorsOnly: Bool) -> CLIResult {
        if pathOnly {
            var lines: [String] = []
            var anyPath = false
            for payload in payloads {
                if let path = payload.logPath, !path.isEmpty {
                    lines.append("\(payload.processName)  \(path)")
                    anyPath = true
                } else {
                    lines.append("\(payload.processName)  (no log file yet)")
                }
            }
            if !anyPath {
                return CLIResult(exitCode: 1, stderr: lines.joined(separator: "\n") + "\n")
            }
            return CLIResult(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")
        }

        if errorsOnly {
            if payloads.isEmpty {
                return CLIResult(exitCode: 0, stdout: "(no errors recorded)\n")
            }
            var sections: [String] = []
            for payload in payloads {
                let header = "==> \(payload.projectName)/\(payload.processName) <=="
                if let excerpt = payload.lastErrorExcerpt, !excerpt.isEmpty {
                    let trimmed = excerpt.hasSuffix("\n") ? String(excerpt.dropLast()) : excerpt
                    sections.append("\(header)\n\(trimmed)")
                } else {
                    sections.append("\(header)\n(no error recorded for \(payload.projectName)/\(payload.processName))")
                }
            }
            return CLIResult(exitCode: 0, stdout: sections.joined(separator: "\n\n") + "\n")
        }

        var sections: [String] = []
        for payload in payloads {
            let header = "==> \(payload.projectName)/\(payload.processName) <=="
            if payload.lines.isEmpty {
                sections.append("\(header)\n(no logs yet for \(payload.projectName)/\(payload.processName))")
            } else {
                sections.append("\(header)\n\(payload.lines.joined(separator: "\n"))")
            }
        }
        return CLIResult(exitCode: 0, stdout: sections.joined(separator: "\n\n") + "\n")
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
            if proc.sdNotifyState == "reloading" {
                return "reloading"
            }
            if proc.isStarting == true {
                return "starting"
            }
            if let tp = proc.progress {
                switch tp.state {
                case .set:
                    if let pct = tp.progress { return "running \(pct)%" }
                case .indeterminate:
                    return "working"
                case .pause, .error:
                    break
                }
            }
            return proc.hasWarning ? "running (warn)" : "running"
        case "needs_attention":
            if proc.programStatus?.state != "blocked", let tp = proc.progress, tp.state == .pause {
                if let pct = tp.progress { return "PAUSE \(pct)%" }
                return "PAUSE"
            }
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
            if proc.programStatus?.state != "error", let tp = proc.progress, tp.state == .error, let pct = tp.progress {
                return "ERR \(pct)%"
            }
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
