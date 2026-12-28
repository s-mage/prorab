import CProrabPty
import Darwin
import Dispatch
import Foundation

/// Input mode inferred directly from the kernel PTY's `termios` flags (`ICANON` / `ECHO`).
/// Normal servers and watchers keep cooked mode (`ICANON=1, ECHO=1`), whereas debuggers
/// (`rdbg`, `irb`, `pry`, `pdb`), REPLs (`rails console`), and TUIs switch to non-canonical mode
/// (`ICANON=0`), and password prompts (`sudo`, `ssh`, `read -s`) disable echo (`ECHO=0`).
public enum PtyInputMode: Equatable, Sendable {
    case normal
    case interactive
    case password
}

/// Errors thrown when spawning or interacting with a POSIX PTY session.
public enum PtySessionError: Error, LocalizedError, Sendable {
    case spawnFailed(errno: Int32, shell: String, command: String)

    public var errorDescription: String? {
        switch self {
        case let .spawnFailed(code, shell, _):
            let message = String(cString: strerror(code))
            return "Failed to launch \(shell): \(message) (errno \(code))"
        }
    }
}

/// Manages one live child process running inside a dedicated POSIX pseudo-terminal
/// and its own process group (`pgid == pid`).
///
/// Design notes:
/// - `stdout` and `stderr` intentionally share the PTY slave so `isatty()` stays true for
///   colors and interactive Ruby debuggers (`binding.irb`, `debug`, `pry`).
/// - Because GUI apps on macOS do not inherit interactive terminal `PATH`, each command
///   runs via a fresh login shell (`<shell> -l -c <command>`) with common tool/shim paths
///   appended as fallbacks.
/// - Stopping targets the entire process group via `killpg()` (`SIGINT` -> `SIGTERM` -> `SIGKILL`).
///
/// POSIX references: `man 3 openpty`, `man 2 setsid`, `man 2 killpg`, `man 2 waitpid`.
public final class PtySession: @unchecked Sendable {
    public struct Configuration: Sendable {
        public let command: String
        public let workingDirectory: String
        public let shell: String
        public let cols: UInt16
        public let rows: UInt16
        public let widthPx: UInt16
        public let heightPx: UInt16
        public let extraEnvironment: [String: String]

        public init(
            command: String,
            workingDirectory: String,
            shell: String = PtySession.defaultShell(),
            cols: UInt16 = 80,
            rows: UInt16 = 24,
            widthPx: UInt16 = 0,
            heightPx: UInt16 = 0,
            extraEnvironment: [String: String] = [:]
        ) {
            self.command = command
            self.workingDirectory = workingDirectory
            self.shell = shell
            self.cols = max(1, cols)
            self.rows = max(1, rows)
            self.widthPx = widthPx
            self.heightPx = heightPx
            self.extraEnvironment = extraEnvironment
        }
    }

    public let pid: pid_t

    private let ioQueue = DispatchQueue(label: "local.prorab.pty.io", qos: .userInitiated)
    private let writeQueue = DispatchQueue(label: "local.prorab.pty.write", qos: .userInteractive)
    private let lock = NSLock()

    private var masterFd: Int32
    private var readSource: DispatchSourceRead?
    private var processSource: DispatchSourceProcess?
    private var inputModeTimer: DispatchSourceTimer?
    private var listeningPortsTimer: DispatchSourceTimer?
    private var hasExited = false
    private var exitCodeValue: Int32?

    // Accessed strictly on `ioQueue`.
    private var publishedInputMode: PtyInputMode = .normal
    private var pendingNonNormalMode: PtyInputMode?
    private var publishedListeningPorts: [Int] = []

    private let onOutput: @Sendable (Data) -> Void
    private let onExit: @Sendable (Int32) -> Void
    private let onInputModeChange: (@Sendable (PtyInputMode) -> Void)?
    private let onListeningPortsChange: (@Sendable ([Int]) -> Void)?

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !hasExited
    }

    public var exitCode: Int32? {
        lock.lock()
        defer { lock.unlock() }
        return exitCodeValue
    }

    /// Returns the user's preferred shell from `$SHELL`, falling back to `/bin/zsh` or `/bin/bash`.
    public static func defaultShell() -> String {
        if let envShell = ProcessInfo.processInfo.environment["SHELL"],
           !envShell.isEmpty,
           FileManager.default.isExecutableFile(atPath: envShell)
        {
            return envShell
        }
        for candidate in ["/bin/zsh", "/opt/homebrew/bin/bash", "/bin/bash"] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return "/bin/sh"
    }

    public init(
        configuration: Configuration,
        onOutput: @escaping @Sendable (Data) -> Void,
        onExit: @escaping @Sendable (Int32) -> Void,
        onInputModeChange: (@Sendable (PtyInputMode) -> Void)? = nil,
        onListeningPortsChange: (@Sendable ([Int]) -> Void)? = nil
    ) throws {
        self.onOutput = onOutput
        self.onExit = onExit
        self.onInputModeChange = onInputModeChange
        self.onListeningPortsChange = onListeningPortsChange

        let env = Self.buildEnvironment(extra: configuration.extraEnvironment)
        let args = [configuration.shell, "-l", "-c", configuration.command]

        let spawnResult = Self.spawn(
            executable: configuration.shell,
            arguments: args,
            environment: env,
            workingDirectory: configuration.workingDirectory,
            cols: configuration.cols,
            rows: configuration.rows,
            widthPx: configuration.widthPx,
            heightPx: configuration.heightPx
        )

        guard spawnResult.err == 0, spawnResult.master_fd >= 0, spawnResult.pid > 0 else {
            throw PtySessionError.spawnFailed(
                errno: spawnResult.err,
                shell: configuration.shell,
                command: configuration.command
            )
        }

        self.masterFd = spawnResult.master_fd
        self.pid = spawnResult.pid

        startMonitors()
    }

    deinit {
        terminateSynchronously(graceSeconds: 0.2)
    }

    /// Writes input bytes (keyboard events, pasted text, DSR replies) to the PTY master.
    public func write(_ data: Data) {
        guard !data.isEmpty else { return }
        writeQueue.async { [weak self] in
            self?.writeSync(data)
            if self?.onInputModeChange != nil {
                self?.ioQueue.asyncAfter(deadline: .now() + .milliseconds(40)) { [weak self] in
                    self?.pollInputMode()
                }
            }
        }
    }

    /// Reads the current PTY slave input mode via `tcgetattr` on the master file descriptor.
    public func currentInputMode() -> PtyInputMode {
        lock.lock()
        let fd = hasExited ? -1 : masterFd
        lock.unlock()
        guard fd >= 0 else { return .normal }

        var tio = termios()
        guard tcgetattr(fd, &tio) == 0 else { return .normal }

        let isCanonical = (tio.c_lflag & tcflag_t(ICANON)) != 0
        let isEcho = (tio.c_lflag & tcflag_t(ECHO)) != 0

        if !isCanonical {
            return .interactive
        }
        if !isEcho {
            return .password
        }
        return .normal
    }

    /// Updates the PTY window size and sends `SIGWINCH` to the foreground process group.
    public func resize(cols: UInt16, rows: UInt16, widthPx: UInt16 = 0, heightPx: UInt16 = 0) {
        lock.lock()
        let fd = masterFd
        lock.unlock()
        guard fd >= 0 else { return }
        _ = prorab_pty_resize(fd, max(1, cols), max(1, rows), widthPx, heightPx)
    }

    /// Returns unique sorted TCP ports currently bound in `LISTEN` state by this process group or descendants.
    public func listeningPorts(maxPorts: Int = 16) -> [Int] {
        guard isRunning, maxPorts > 0 else { return [] }
        var ports = [UInt16](repeating: 0, count: maxPorts)
        let count = ports.withUnsafeMutableBufferPointer { buf -> Int in
            guard let base = buf.baseAddress else { return 0 }
            return Int(prorab_pty_listening_ports(pid, base, buf.count))
        }
        guard count > 0 else { return [] }
        return ports.prefix(count).map(Int.init)
    }

    /// Gracefully stops the entire process group (`SIGINT` -> `SIGTERM` -> `SIGKILL`) asynchronously.
    public func stop(graceSeconds: TimeInterval = 0.6) {
        guard isRunning else { return }
        let targetPid = pid
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            Self.escalateKillProcessGroup(pgid: targetPid, graceSeconds: graceSeconds)
            self?.reapIfExited()
        }
    }

    /// Synchronously stops the process group — used during `applicationWillTerminate` and `deinit`
    /// so quitting Prorab never leaves orphaned child processes behind.
    public func terminateSynchronously(graceSeconds: TimeInterval = 0.5) {
        let shouldKill: Bool = {
            lock.lock()
            defer { lock.unlock() }
            return !hasExited
        }()

        if shouldKill {
            Self.escalateKillProcessGroup(pgid: pid, graceSeconds: graceSeconds)
        }

        reapBlocking()
        closeMasterAndCancelSources()
    }

    // MARK: - Monitoring & I/O

    private func startMonitors() {
        let fd = masterFd

        let readSrc = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        readSrc.setEventHandler { [weak self] in
            self?.drainMasterFd()
        }
        readSrc.setCancelHandler { [weak self] in
            self?.closeMasterFdLocked()
        }

        let procSrc = DispatchSource.makeProcessSource(
            identifier: pid,
            eventMask: .exit,
            queue: ioQueue
        )
        procSrc.setEventHandler { [weak self] in
            // Drain any remaining bytes buffered in the PTY before reporting exit.
            self?.drainMasterFd()
            self?.reapIfExited()
        }

        var modeTimer: DispatchSourceTimer?
        if onInputModeChange != nil {
            let timer = DispatchSource.makeTimerSource(queue: ioQueue)
            timer.schedule(
                deadline: .now() + .milliseconds(150),
                repeating: .milliseconds(150),
                leeway: .milliseconds(40)
            )
            timer.setEventHandler { [weak self] in
                self?.pollInputMode()
            }
            modeTimer = timer
        }

        var portsTimer: DispatchSourceTimer?
        if onListeningPortsChange != nil {
            let timer = DispatchSource.makeTimerSource(queue: ioQueue)
            timer.schedule(
                deadline: .now() + .milliseconds(400),
                repeating: .milliseconds(1_500),
                leeway: .milliseconds(300)
            )
            timer.setEventHandler { [weak self] in
                self?.pollListeningPorts()
            }
            portsTimer = timer
        }

        lock.lock()
        self.readSource = readSrc
        self.processSource = procSrc
        self.inputModeTimer = modeTimer
        self.listeningPortsTimer = portsTimer
        lock.unlock()

        readSrc.resume()
        procSrc.resume()
        modeTimer?.resume()
        portsTimer?.resume()

        // Check immediately in case an ultra-fast command exited before the dispatch source armed.
        ioQueue.async { [weak self] in
            self?.reapIfExited()
        }
    }

    private func pollInputMode() {
        guard let onInputModeChange else { return }
        let current = currentInputMode()
        if current == publishedInputMode {
            pendingNonNormalMode = nil
            return
        }

        if current == .normal {
            // Returning to cooked mode clears immediately with zero latency.
            pendingNonNormalMode = nil
            publishedInputMode = .normal
            onInputModeChange(.normal)
        } else if pendingNonNormalMode == current {
            // Confirmed across two consecutive samples (~150 ms) so brief terminal queries never flicker.
            pendingNonNormalMode = nil
            publishedInputMode = current
            onInputModeChange(current)
        } else {
            pendingNonNormalMode = current
        }
    }

    private func pollListeningPorts() {
        guard let onListeningPortsChange else { return }
        let current = listeningPorts()
        if current != publishedListeningPorts {
            publishedListeningPorts = current
            onListeningPortsChange(current)
        }
    }

    private func drainMasterFd() {
        var buffer = [UInt8](repeating: 0, count: 65_536)

        while true {
            lock.lock()
            let fd = masterFd
            lock.unlock()
            guard fd >= 0 else { return }

            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                let chunk = Data(bytes: buffer, count: count)
                onOutput(chunk)
                continue
            }

            if count == 0 {
                // EOF: slave side closed.
                cancelReadSource()
                reapIfExited()
                return
            }

            let err = errno
            if err == EINTR {
                continue
            }
            if err == EAGAIN || err == EWOULDBLOCK {
                return
            }

            // macOS PTY masters commonly return EIO once all slave fds close.
            cancelReadSource()
            reapIfExited()
            return
        }
    }

    private func writeSync(_ data: Data) {
        data.withUnsafeBytes { rawBuffer in
            guard let basePtr = rawBuffer.baseAddress else { return }
            var offset = 0
            let total = rawBuffer.count

            while offset < total {
                lock.lock()
                let fd = masterFd
                lock.unlock()
                guard fd >= 0 else { return }

                let written = Darwin.write(fd, basePtr.advanced(by: offset), total - offset)
                if written > 0 {
                    offset += written
                    continue
                }
                let err = errno
                if err == EINTR {
                    continue
                }
                if err == EAGAIN || err == EWOULDBLOCK {
                    usleep(1_000)
                    continue
                }
                return
            }
        }
    }

    private func reapIfExited() {
        var status: Int32 = 0
        let waited = waitpid(pid, &status, WNOHANG)
        if waited == pid {
            markExited(status: status)
        } else if waited < 0 && errno == ECHILD {
            markExited(status: 0)
        }
    }

    private func reapBlocking() {
        var status: Int32 = 0
        while true {
            let waited = waitpid(pid, &status, 0)
            if waited == pid {
                markExited(status: status)
                return
            }
            if waited < 0 && errno == EINTR {
                continue
            }
            return
        }
    }

    private func markExited(status: Int32) {
        let decoded = Self.decodeWaitStatus(status)
        let shouldNotify: Bool
        let procSrc: DispatchSourceProcess?
        let modeTimer: DispatchSourceTimer?
        let portsTimer: DispatchSourceTimer?

        lock.lock()
        if hasExited {
            shouldNotify = false
            procSrc = nil
            modeTimer = nil
            portsTimer = nil
        } else {
            hasExited = true
            exitCodeValue = decoded
            shouldNotify = true
            procSrc = processSource
            processSource = nil
            modeTimer = inputModeTimer
            inputModeTimer = nil
            portsTimer = listeningPortsTimer
            listeningPortsTimer = nil
        }
        lock.unlock()

        modeTimer?.cancel()
        portsTimer?.cancel()
        procSrc?.cancel()
        if shouldNotify {
            onExit(decoded)
        }
    }

    private func cancelReadSource() {
        lock.lock()
        let src = readSource
        readSource = nil
        lock.unlock()
        src?.cancel()
    }

    private func closeMasterAndCancelSources() {
        lock.lock()
        let rSrc = readSource
        let pSrc = processSource
        let modeTimer = inputModeTimer
        let portsTimer = listeningPortsTimer
        readSource = nil
        processSource = nil
        inputModeTimer = nil
        listeningPortsTimer = nil
        lock.unlock()

        modeTimer?.cancel()
        portsTimer?.cancel()
        pSrc?.cancel()
        if let rSrc {
            rSrc.cancel()
        } else {
            closeMasterFdLocked()
        }
    }

    private func closeMasterFdLocked() {
        lock.lock()
        let fd = masterFd
        masterFd = -1
        lock.unlock()
        if fd >= 0 {
            Darwin.close(fd)
        }
    }

    // MARK: - Helpers

    private static func decodeWaitStatus(_ status: Int32) -> Int32 {
        let signal = status & 0x7f
        if signal == 0 {
            return (status >> 8) & 0xff
        }
        return 128 + signal
    }

    private static func escalateKillProcessGroup(pgid: pid_t, graceSeconds: TimeInterval) {
        guard pgid > 0 else { return }

        // Check if any process in the group is still alive before signaling.
        if killpg(pgid, 0) != 0 && errno == ESRCH {
            return
        }

        _ = killpg(pgid, SIGINT)
        if waitForGroupGone(pgid: pgid, timeout: graceSeconds * 0.5) { return }

        _ = killpg(pgid, SIGTERM)
        if waitForGroupGone(pgid: pgid, timeout: graceSeconds * 0.5) { return }

        _ = killpg(pgid, SIGKILL)
        _ = waitForGroupGone(pgid: pgid, timeout: 0.2)
    }

    private static func waitForGroupGone(pgid: pid_t, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(max(0.05, timeout))
        while Date() < deadline {
            if killpg(pgid, 0) != 0 && errno == ESRCH {
                return true
            }
            usleep(15_000)
        }
        return killpg(pgid, 0) != 0 && errno == ESRCH
    }

    private static func buildEnvironment(extra: [String: String]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Prorab"
        if env["LANG"] == nil {
            env["LANG"] = "en_US.UTF-8"
        }

        // Append common macOS developer/shim paths if present on disk so tools work even when
        // launched from Finder without an interactive terminal's inherited PATH.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let fallbackDirs = [
            "\(home)/.local/share/mise/shims",
            "\(home)/.rbenv/shims",
            "\(home)/.asdf/shims",
            "\(home)/.nodenv/shims",
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        var pathParts = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        for dir in fallbackDirs where !pathParts.contains(dir) && FileManager.default.fileExists(atPath: dir) {
            pathParts.append(dir)
        }
        env["PATH"] = pathParts.joined(separator: ":")

        for (key, value) in extra {
            env[key] = value
        }
        return env
    }

    private static func spawn(
        executable: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: String,
        cols: UInt16,
        rows: UInt16,
        widthPx: UInt16,
        heightPx: UInt16
    ) -> ProrabPtySpawnResult {
        var cArgs = arguments.map { strdup($0) }
        cArgs.append(nil)
        defer {
            for ptr in cArgs where ptr != nil {
                free(ptr)
            }
        }

        let envStrings = environment.map { "\($0.key)=\($0.value)" }
        var cEnv = envStrings.map { strdup($0) }
        cEnv.append(nil)
        defer {
            for ptr in cEnv where ptr != nil {
                free(ptr)
            }
        }

        return executable.withCString { execPtr in
            workingDirectory.withCString { cwdPtr in
                cArgs.withUnsafeMutableBufferPointer { argsBuf in
                    cEnv.withUnsafeMutableBufferPointer { envBuf in
                        prorab_pty_spawn(
                            execPtr,
                            argsBuf.baseAddress,
                            envBuf.baseAddress,
                            cwdPtr,
                            cols,
                            rows,
                            widthPx,
                            heightPx
                        )
                    }
                }
            }
        }
    }
}
