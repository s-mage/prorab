import Darwin
import Dispatch
import Foundation

public enum ControlServerError: Error, LocalizedError, Sendable {
    case socketPathTooLong(String)
    case socketAlreadyActive(String)
    case syscallFailed(String, Int32)

    public var errorDescription: String? {
        switch self {
        case let .socketPathTooLong(path):
            return "Control socket path exceeds macOS limit (\(ControlSocketPath.maxUnixPathBytes) bytes): \(path)"
        case let .socketAlreadyActive(path):
            return "Another Vilicus instance is already listening on \(path)."
        case let .syscallFailed(call, code):
            return "\(call) failed: \(String(cString: strerror(code))) (errno \(code))"
        }
    }
}

/// Local Unix domain socket server (`0600`) hosted inside `Vilicus.app`.
/// Speaks newline-delimited JSON (`ControlRequest` -> `ControlResponse`) backed directly by `WorkspaceState`.
public final class ControlServer: @unchecked Sendable {
    public let socketURL: URL

    private let workspace: WorkspaceState
    private let acceptQueue = DispatchQueue(label: "local.vilicus.control.accept", qos: .userInitiated)
    private let clientQueue = DispatchQueue(
        label: "local.vilicus.control.client",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let stateLock = NSLock()
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var ownsSocketFile = false

    private static let maxRequestBytes = 64 * 1024
    private static let maxLogLines = 2_000
    private static let defaultLogLines = 80
    private static let maxWaitSeconds: Double = 60.0

    public init(workspace: WorkspaceState, socketURL: URL = ControlSocketPath.defaultURL) {
        self.workspace = workspace
        self.socketURL = socketURL
    }

    deinit {
        stop()
    }

    /// Binds and starts listening on `socketURL` (permissions `0600`).
    /// Cleans up stale sockets from crashed sessions while refusing to clobber an active listener.
    public func start() throws {
        stateLock.lock()
        defer { stateLock.unlock() }

        guard listenFD < 0 else { return }

        let path = socketURL.path
        guard path.utf8.count <= ControlSocketPath.maxUnixPathBytes else {
            throw ControlServerError.socketPathTooLong(path)
        }

        let parentDir = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        if FileManager.default.fileExists(atPath: path) {
            if Self.isSocketActivelyListening(path: path) {
                throw ControlServerError.socketAlreadyActive(path)
            }
            _ = unlink(path)
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw ControlServerError.syscallFailed("socket", errno)
        }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = try Self.makeUnixAddress(path: path)
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw ControlServerError.syscallFailed("bind", err)
        }

        // Restrict socket access strictly to the current user (owner read/write).
        _ = chmod(path, S_IRUSR | S_IWUSR)

        guard Darwin.listen(fd, 32) == 0 else {
            let err = errno
            Darwin.close(fd)
            _ = unlink(path)
            throw ControlServerError.syscallFailed("listen", err)
        }

        // Non-blocking accept loop driven by DispatchSourceRead.
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        self.listenFD = fd
        self.ownsSocketFile = true

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        self.acceptSource = source
        source.resume()
    }

    /// Stops accepting connections and removes the Unix socket file.
    public func stop() {
        stateLock.lock()
        let source = acceptSource
        let fd = listenFD
        let shouldUnlink = ownsSocketFile
        acceptSource = nil
        listenFD = -1
        ownsSocketFile = false
        stateLock.unlock()

        if let source {
            source.cancel()
        } else if fd >= 0 {
            Darwin.close(fd)
        }

        if shouldUnlink {
            _ = unlink(socketURL.path)
        }
    }

    // MARK: - Connection Handling

    private func acceptPendingConnections() {
        stateLock.lock()
        let fd = listenFD
        stateLock.unlock()
        guard fd >= 0 else { return }

        while true {
            var clientAddr = sockaddr_un()
            var addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(fd, sockPtr, &addrLen)
                }
            }

            if clientFD < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                    break
                }
                break
            }

            // macOS/BSD `accept()` inherits `O_NONBLOCK` from the listening socket; restore
            // blocking mode on the accepted client fd so `read`/`write` honor `SO_RCVTIMEO`/`SO_SNDTIMEO`.
            let clientFlags = fcntl(clientFD, F_GETFL, 0)
            if clientFlags >= 0 {
                _ = fcntl(clientFD, F_SETFL, clientFlags & ~O_NONBLOCK)
            }

            var noSigPipe: Int32 = 1
            _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            // Bounded socket read/write timeout so a stalled peer cannot hold a worker indefinitely.
            var timeout = timeval(tv_sec: 10, tv_usec: 0)
            _ = setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            _ = setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

            clientQueue.async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    private func handleClient(fd: Int32) {
        let requestData = Self.readRequestLine(fd: fd, maxBytes: Self.maxRequestBytes)
        guard !requestData.isEmpty else {
            Self.writeResponse(.failure("Empty request."), to: fd)
            Darwin.close(fd)
            return
        }

        let request: ControlRequest
        do {
            request = try JSONDecoder().decode(ControlRequest.self, from: requestData)
        } catch {
            Self.writeResponse(.failure("Invalid request JSON: \(error.localizedDescription)"), to: fd)
            Darwin.close(fd)
            return
        }

        Task { [workspace] in
            let response = await Self.dispatch(request: request, workspace: workspace)
            Self.writeResponse(response, to: fd)
            Darwin.close(fd)
        }
    }

    // MARK: - Request Dispatch (@MainActor)

    @MainActor
    private static func dispatch(
        request: ControlRequest,
        workspace: WorkspaceState
    ) async -> ControlResponse {
        switch request.method {
        case .status:
            return handleStatus(request: request, workspace: workspace)
        case .check:
            return await handleCheck(request: request, workspace: workspace)
        case .logs:
            return handleLogs(request: request, workspace: workspace)
        case .start:
            return await handleLifecycle(action: .start, request: request, workspace: workspace)
        case .stop:
            return await handleLifecycle(action: .stop, request: request, workspace: workspace)
        case .restart:
            return await handleLifecycle(action: .restart, request: request, workspace: workspace)
        case .reload:
            return await handleLifecycle(action: .reload, request: request, workspace: workspace)
        }
    }

    @MainActor
    private static func handleStatus(
        request: ControlRequest,
        workspace: WorkspaceState
    ) -> ControlResponse {
        switch resolveProjects(request: request, workspace: workspace, fallbackToAllWhenUnmatched: true) {
        case let .failure(message):
            return .failure(message)
        case let .success(projects):
            let payload = makeStatusPayload(projects: projects, processFilter: request.process, workspace: workspace)
            if let filter = request.process, !filter.isEmpty,
               payload.projects.allSatisfy({ $0.processes.isEmpty })
            {
                return .failure("No process named '\(filter)' found in matched project(s).")
            }
            return ControlResponse(ok: true, status: payload)
        }
    }

    @MainActor
    private static func handleCheck(
        request: ControlRequest,
        workspace: WorkspaceState
    ) async -> ControlResponse {
        switch resolveProjects(request: request, workspace: workspace, fallbackToAllWhenUnmatched: true) {
        case let .failure(message):
            return .failure(message)
        case let .success(projects):
            let waitSeconds = clampedWaitSeconds(request.waitSeconds)
            if waitSeconds > 0 {
                await waitForCheckToSettle(
                    projects: projects,
                    processFilter: request.process,
                    workspace: workspace,
                    timeout: waitSeconds
                )
            }

            let payload = makeStatusPayload(projects: projects, processFilter: request.process, workspace: workspace)
            if let filter = request.process, !filter.isEmpty,
               payload.projects.allSatisfy({ $0.processes.isEmpty })
            {
                return .failure("No process named '\(filter)' found in matched project(s).")
            }
            let healthy = payload.unhealthyCount == 0
                && payload.projects.allSatisfy { $0.loadError == nil }
            return ControlResponse(ok: true, status: payload, healthy: healthy)
        }
    }

    @MainActor
    private static func handleLogs(
        request: ControlRequest,
        workspace: WorkspaceState
    ) -> ControlResponse {
        guard let processName = request.process, !processName.isEmpty else {
            return .failure("Missing required process name for logs.")
        }

        let projects: [ProjectEntry]
        switch resolveProjects(request: request, workspace: workspace, fallbackToAllWhenUnmatched: false) {
        case let .failure(message):
            return .failure(message)
        case let .success(matched):
            projects = matched
        }

        guard let project = projects.first else {
            return .failure("No matching project found.")
        }

        guard let entry = findEntry(named: processName, in: project.id, workspace: workspace) else {
            let available = (workspace.loadedProcesses[project.id] ?? []).map(\.name).joined(separator: ", ")
            return .failure("Process '\(processName)' not found in \(project.displayName). Available: \(available)")
        }

        let selection = ProcessSelection(projectID: project.id, entryID: entry.id)
        let session = workspace.session(for: selection)
        session?.flushLog()

        let logURL = session?.logFileURL
        let lastError = session?.lastErrorExcerpt

        if request.errorsOnly {
            let errorLines = lastError.map { $0.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) } ?? []
            let payload = LogsPayload(
                projectName: project.displayName,
                processName: entry.name,
                logPath: logURL?.path,
                lastErrorExcerpt: lastError,
                lines: errorLines
            )
            return ControlResponse(ok: true, logs: payload)
        }

        let lineLimit = max(1, min(Self.maxLogLines, request.lines ?? Self.defaultLogLines))
        let lines = readTailLines(from: logURL, maxLines: lineLimit)
        let payload = LogsPayload(
            projectName: project.displayName,
            processName: entry.name,
            logPath: logURL?.path,
            lastErrorExcerpt: lastError,
            lines: lines
        )
        return ControlResponse(ok: true, logs: payload)
    }

    private enum LifecycleAction {
        case start
        case stop
        case restart
        case reload
    }

    @MainActor
    private static func handleLifecycle(
        action: LifecycleAction,
        request: ControlRequest,
        workspace: WorkspaceState
    ) async -> ControlResponse {
        // Optional `start <procfile-path>` / `restart <procfile-path>`: register if needed and run/restart.
        if let rawPath = request.procfilePath, !rawPath.isEmpty {
            guard action == .start || action == .restart else {
                return .failure("Procfile path argument is only supported for start and restart.")
            }
            return await handleProcfilePathAction(
                action: action,
                rawPath: rawPath,
                request: request,
                workspace: workspace
            )
        }

        if request.all && (request.project == nil || request.project?.isEmpty == true) && (request.process == nil || request.process?.isEmpty == true) {
            switch action {
            case .start:
                workspace.runAllProjects()
            case .stop:
                workspace.stopAllProjects()
            case .restart, .reload:
                for project in workspace.projects {
                    workspace.restartProject(id: project.id)
                }
            }

            let waitSeconds = clampedWaitSeconds(request.waitSeconds)
            if waitSeconds > 0 && action != .stop {
                await waitAfterLifecycleChange(
                    projects: workspace.projects,
                    processFilter: nil,
                    workspace: workspace,
                    timeout: waitSeconds
                )
            }
            let payload = makeStatusPayload(projects: workspace.projects, processFilter: nil, workspace: workspace)
            return ControlResponse(ok: true, status: payload, healthy: payload.unhealthyCount == 0)
        }

        let projects: [ProjectEntry]
        switch resolveProjects(request: request, workspace: workspace, fallbackToAllWhenUnmatched: false) {
        case let .failure(message):
            return .failure(message)
        case let .success(matched):
            projects = matched
        }

        guard let project = projects.first else {
            return .failure("No matching project found.")
        }

        if let processName = request.process, !processName.isEmpty {
            guard let entry = findEntry(named: processName, in: project.id, workspace: workspace) else {
                let available = (workspace.loadedProcesses[project.id] ?? []).map(\.name).joined(separator: ", ")
                return .failure("Process '\(processName)' not found in \(project.displayName). Available: \(available)")
            }
            let selection = ProcessSelection(projectID: project.id, entryID: entry.id)

            switch action {
            case .start:
                if workspace.status(for: selection).isRunning {
                    // Already running — leave running cleanly.
                } else {
                    workspace.restartProcess(selection: selection)
                }
            case .stop:
                workspace.stopProcess(selection: selection)
            case .restart, .reload:
                workspace.restartProcess(selection: selection)
            }

            let waitSeconds = clampedWaitSeconds(request.waitSeconds)
            if waitSeconds > 0 && action != .stop {
                await waitAfterLifecycleChange(
                    projects: [project],
                    processFilter: entry.id,
                    workspace: workspace,
                    timeout: waitSeconds
                )
            }

            let payload = makeStatusPayload(projects: [project], processFilter: entry.id, workspace: workspace)
            return ControlResponse(ok: true, status: payload, healthy: payload.unhealthyCount == 0)
        } else {
            switch action {
            case .start:
                workspace.runProject(id: project.id)
            case .stop:
                workspace.stopProject(id: project.id)
            case .restart, .reload:
                workspace.restartProject(id: project.id)
            }

            let waitSeconds = clampedWaitSeconds(request.waitSeconds)
            if waitSeconds > 0 && action != .stop {
                await waitAfterLifecycleChange(
                    projects: [project],
                    processFilter: nil,
                    workspace: workspace,
                    timeout: waitSeconds
                )
            }

            let payload = makeStatusPayload(projects: [project], processFilter: nil, workspace: workspace)
            return ControlResponse(ok: true, status: payload, healthy: payload.unhealthyCount == 0)
        }
    }

    @MainActor
    private static func handleProcfilePathAction(
        action: LifecycleAction,
        rawPath: String,
        request: ControlRequest,
        workspace: WorkspaceState
    ) async -> ControlResponse {
        let resolvedURL = resolvePath(rawPath, relativeTo: request.cwd)
        let standardizedPath = resolvedURL.standardizedFileURL.path

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardizedPath, isDirectory: &isDir), !isDir.boolValue else {
            return .failure("Procfile not found at \(standardizedPath).")
        }

        let project: ProjectEntry
        if let existing = workspace.projects.first(where: { $0.procfilePath == standardizedPath }) {
            project = existing
        } else if let added = workspace.addProject(url: resolvedURL) {
            project = added
        } else {
            return .failure("Failed to register Procfile at \(standardizedPath).")
        }

        switch action {
        case .start:
            workspace.runProject(id: project.id)
        case .restart:
            workspace.restartProject(id: project.id)
        case .stop, .reload:
            break
        }

        let waitSeconds = clampedWaitSeconds(request.waitSeconds)
        if waitSeconds > 0 {
            await waitAfterLifecycleChange(
                projects: [project],
                processFilter: nil,
                workspace: workspace,
                timeout: waitSeconds
            )
        }

        let payload = makeStatusPayload(projects: [project], processFilter: nil, workspace: workspace)
        return ControlResponse(ok: true, status: payload, healthy: payload.unhealthyCount == 0)
    }

    // MARK: - Wait Helpers

    @MainActor
    private static func waitForCheckToSettle(
        projects: [ProjectEntry],
        processFilter: String?,
        workspace: WorkspaceState,
        timeout: Double
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let payload = makeStatusPayload(projects: projects, processFilter: processFilter, workspace: workspace)
            if payload.unhealthyCount > 0 {
                return
            }
            let hasInFlight = payload.projects.contains { project in
                project.processes.contains { proc in
                    proc.state == "stopping" || proc.programStatus?.state == "working"
                }
            }
            if !hasInFlight {
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    @MainActor
    private static func waitAfterLifecycleChange(
        projects: [ProjectEntry],
        processFilter: String?,
        workspace: WorkspaceState,
        timeout: Double
    ) async {
        let startTime = Date()
        let deadline = startTime.addingTimeInterval(timeout)
        let minGrace = min(timeout, 0.35)
        var sawWorking = false

        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            let payload = makeStatusPayload(projects: projects, processFilter: processFilter, workspace: workspace)

            // Return immediately on failure or attention prompt.
            if payload.unhealthyCount > 0 {
                return
            }

            let anyWorking = payload.projects.contains { project in
                project.processes.contains { $0.programStatus?.state == "working" }
            }
            if anyWorking {
                sawWorking = true
            }

            // If an OSC 7501 process finished working cleanly after the brief grace window, return early.
            if sawWorking && !anyWorking && Date().timeIntervalSince(startTime) >= minGrace {
                return
            }
        }
    }

    // MARK: - Resolution & Snapshot Helpers

    private enum ProjectResolution {
        case success([ProjectEntry])
        case failure(String)
    }

    @MainActor
    private static func resolveProjects(
        request: ControlRequest,
        workspace: WorkspaceState,
        fallbackToAllWhenUnmatched: Bool
    ) -> ProjectResolution {
        if request.all && (request.project == nil || request.project?.isEmpty == true) {
            return .success(workspace.projects)
        }

        if let query = request.project, !query.isEmpty {
            if let uuid = UUID(uuidString: query),
               let exact = workspace.projects.first(where: { $0.id == uuid })
            {
                return .success([exact])
            }

            let normalizedQuery = resolvePath(query, relativeTo: request.cwd).standardizedFileURL.path
            let matches = workspace.projects.filter { project in
                project.displayName.caseInsensitiveCompare(query) == .orderedSame
                    || project.procfilePath == normalizedQuery
                    || project.workingDirectory == normalizedQuery
            }

            if matches.count == 1 {
                return .success(matches)
            }
            if matches.count > 1 {
                let paths = matches.map(\.procfilePath).joined(separator: ", ")
                return .failure("Project name '\(query)' is ambiguous (\(paths)). Pass the full Procfile path.")
            }

            let known = workspace.projects.map(\.displayName).joined(separator: ", ")
            let suffix = known.isEmpty ? "No projects are registered in Vilicus." : "Registered projects: \(known)"
            return .failure("Project '\(query)' not found. \(suffix)")
        }

        if let cwd = request.cwd, !cwd.isEmpty {
            let standardizedCwd = URL(fileURLWithPath: cwd).standardizedFileURL.path
            // Prefer the most specific (longest) registered project directory containing `cwd`.
            let matching = workspace.projects
                .filter { project in
                    let dir = project.workingDirectory
                    return standardizedCwd == dir || standardizedCwd.hasPrefix(dir + "/")
                }
                .sorted { $0.workingDirectory.count > $1.workingDirectory.count }

            if let best = matching.first {
                let bestLength = best.workingDirectory.count
                let tied = matching.filter { $0.workingDirectory.count == bestLength }
                return .success(tied)
            }
        }

        if fallbackToAllWhenUnmatched {
            return .success(workspace.projects)
        }

        let location = request.cwd ?? "current directory"
        return .failure("No registered Vilicus project matches \(location). Pass --project <name>, a Procfile path, or --all.")
    }

    @MainActor
    private static func findEntry(
        named query: String,
        in projectID: UUID,
        workspace: WorkspaceState
    ) -> ProcfileEntry? {
        let entries = workspace.loadedProcesses[projectID] ?? []
        return entries.first(where: { $0.id == query })
            ?? entries.first(where: { $0.name == query })
    }

    @MainActor
    private static func makeStatusPayload(
        projects: [ProjectEntry],
        processFilter: String?,
        workspace: WorkspaceState
    ) -> StatusPayload {
        let snapshots: [ProjectStatusSnapshot] = projects.map { project in
            let allEntries = workspace.loadedProcesses[project.id] ?? []
            let filteredEntries: [ProcfileEntry]
            if let processFilter, !processFilter.isEmpty {
                filteredEntries = allEntries.filter { $0.id == processFilter || $0.name == processFilter }
            } else {
                filteredEntries = allEntries
            }

            let processSnapshots = filteredEntries.map { entry in
                let selection = ProcessSelection(projectID: project.id, entryID: entry.id)
                let session = workspace.session(for: selection)
                return ProcessStatusSnapshot(
                    entry: entry,
                    status: session?.status ?? .stopped,
                    hasWarning: session?.hasWarning ?? false,
                    programStatus: session?.programStatus,
                    lastErrorExcerpt: session?.lastErrorExcerpt,
                    logPath: session?.logFileURL?.path
                )
            }

            let issues = (workspace.parseIssues[project.id] ?? []).map {
                "Line \($0.lineNumber): \($0.message)"
            }

            return ProjectStatusSnapshot(
                id: project.id,
                name: project.displayName,
                procfilePath: project.procfilePath,
                workingDirectory: project.workingDirectory,
                fileExists: project.fileExists,
                loadError: workspace.loadErrors[project.id],
                parseIssues: issues,
                processes: processSnapshots
            )
        }

        return StatusPayload(projects: snapshots)
    }

    private static func resolvePath(_ path: String, relativeTo cwd: String?) -> URL {
        if path.hasPrefix("/") {
            return URL(fileURLWithPath: path).standardizedFileURL
        }
        if path.hasPrefix("~") {
            let expanded = NSString(string: path).expandingTildeInPath
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        if let cwd, !cwd.isEmpty {
            return URL(fileURLWithPath: cwd, isDirectory: true)
                .appendingPathComponent(path)
                .standardizedFileURL
        }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    private static func clampedWaitSeconds(_ raw: Double?) -> Double {
        guard let raw, raw.isFinite, raw > 0 else { return 0 }
        return min(Self.maxWaitSeconds, raw)
    }

    private static func readTailLines(from url: URL?, maxLines: Int) -> [String] {
        guard let url, FileManager.default.fileExists(atPath: url.path) else {
            return []
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else {
            return []
        }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" {
            lines.removeLast()
        }
        if lines.count <= maxLines {
            return lines
        }
        return Array(lines.suffix(maxLines))
    }

    // MARK: - Low-level POSIX Socket I/O

    private static func makeUnixAddress(path: String) throws -> sockaddr_un {
        let utf8 = Array(path.utf8)
        guard utf8.count <= ControlSocketPath.maxUnixPathBytes else {
            throw ControlServerError.socketPathTooLong(path)
        }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
            buffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in utf8.enumerated() {
                buffer[index] = byte
            }
        }
        return addr
    }

    private static func isSocketActivelyListening(path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        guard var addr = try? makeUnixAddress(path: path) else { return false }
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result == 0 {
            return true
        }
        // Only treat ECONNREFUSED / ENOENT / ENOTSOCK as stale and safe to unlink.
        let err = errno
        return err != ECONNREFUSED && err != ENOENT && err != ENOTSOCK
    }

    private static func readRequestLine(fd: Int32, maxBytes: Int) -> Data {
        var accumulated = Data()
        var chunk = [UInt8](repeating: 0, count: 4_096)

        while accumulated.count < maxBytes {
            let remaining = min(chunk.count, maxBytes - accumulated.count)
            let count = Darwin.read(fd, &chunk, remaining)
            if count > 0 {
                if let newlineIdx = chunk[0..<count].firstIndex(of: 0x0A) {
                    accumulated.append(contentsOf: chunk[0..<newlineIdx])
                    break
                }
                accumulated.append(contentsOf: chunk[0..<count])
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
        return accumulated
    }

    private static func writeResponse(_ response: ControlResponse, to fd: Int32) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard var data = try? encoder.encode(response) else { return }
        data.append(0x0A)

        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuf.count {
                let written = Darwin.write(fd, base.advanced(by: totalWritten), rawBuf.count - totalWritten)
                if written > 0 {
                    totalWritten += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }
}
