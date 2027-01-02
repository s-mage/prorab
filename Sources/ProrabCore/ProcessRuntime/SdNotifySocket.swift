import Darwin
import Dispatch
import Foundation

/// Lifecycle states reported by a child daemon via the systemd `sd_notify(3)` protocol (`NOTIFY_SOCKET`).
public enum SdNotifyLifecycle: String, Codable, Equatable, Sendable {
    case ready
    case reloading
    case stopping
}

/// Parsed fields from one `sd_notify(3)` UTF-8 datagram (newline-separated `KEY=VALUE` pairs).
public struct SdNotifyMessage: Equatable, Sendable {
    public var ready: Bool
    public var reloading: Bool
    public var stopping: Bool
    public var status: String?
    public var errnoCode: Int32?
    public var watchdog: Bool

    public init(
        ready: Bool = false,
        reloading: Bool = false,
        stopping: Bool = false,
        status: String? = nil,
        errnoCode: Int32? = nil,
        watchdog: Bool = false
    ) {
        self.ready = ready
        self.reloading = reloading
        self.stopping = stopping
        self.status = status
        self.errnoCode = errnoCode
        self.watchdog = watchdog
    }

    public var isEmpty: Bool {
        !ready && !reloading && !stopping && status == nil && errnoCode == nil && !watchdog
    }

    /// Parses a raw `sd_notify(3)` payload containing newline-delimited `KEY=VALUE` assignments.
    public static func parse(_ text: String) -> SdNotifyMessage {
        var message = SdNotifyMessage()
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")

        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let eq = rawLine.firstIndex(of: "=") else { continue }
            let key = rawLine[..<eq]
            let value = String(rawLine[rawLine.index(after: eq)...])

            switch key {
            case "READY":
                if value == "1" {
                    message.ready = true
                }
            case "RELOADING":
                if value == "1" {
                    message.reloading = true
                }
            case "STOPPING":
                if value == "1" {
                    message.stopping = true
                }
            case "STATUS":
                message.status = value
            case "ERRNO":
                if let code = Int32(value) {
                    message.errnoCode = code
                }
            case "WATCHDOG":
                if value == "1" {
                    message.watchdog = true
                }
            default:
                break
            }
        }

        return message
    }
}

/// Per-process `AF_UNIX` `SOCK_DGRAM` listener (`0600`) implementing the supervisor side of `sd_notify(3)`.
/// Exposes `socketURL.path` as `NOTIFY_SOCKET` so daemons like Puma, Postgres, and AnyCable report
/// authoritative `READY=1`, `RELOADING=1`, `STOPPING=1`, and `STATUS=...` notifications on macOS.
public final class SdNotifySocket: @unchecked Sendable {
    public let socketURL: URL

    private let queue = DispatchQueue(label: "local.prorab.sdnotify", qos: .utility)
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var ownsFile = false
    private let onMessage: @Sendable (SdNotifyMessage) -> Void

    public init(
        socketURL: URL? = nil,
        onMessage: @escaping @Sendable (SdNotifyMessage) -> Void
    ) throws {
        self.socketURL = socketURL ?? Self.makeUniqueSocketURL()
        self.onMessage = onMessage
        try startListening()
    }

    deinit {
        stop()
    }

    /// Stops listening, closes the descriptor, and unlinks the socket file.
    public func stop() {
        lock.lock()
        let source = readSource
        let currentFD = fd
        let shouldUnlink = ownsFile
        readSource = nil
        fd = -1
        ownsFile = false
        lock.unlock()

        if let source {
            source.cancel()
        } else if currentFD >= 0 {
            Darwin.close(currentFD)
        }

        if shouldUnlink {
            _ = unlink(socketURL.path)
        }
    }

    // MARK: - Private

    private func startListening() throws {
        let path = socketURL.path
        let utf8 = Array(path.utf8)
        guard utf8.count <= ControlSocketPath.maxUnixPathBytes else {
            throw ControlServerError.socketPathTooLong(path)
        }

        let parentDir = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        _ = unlink(path)

        let sockFD = socket(AF_UNIX, SOCK_DGRAM, 0)
        guard sockFD >= 0 else {
            throw ControlServerError.syscallFailed("socket", errno)
        }

        // Prevent child processes spawned via fork/exec from inheriting the listening fd.
        let fdFlags = fcntl(sockFD, F_GETFD, 0)
        if fdFlags >= 0 {
            _ = fcntl(sockFD, F_SETFD, fdFlags | FD_CLOEXEC)
        }

        let flFlags = fcntl(sockFD, F_GETFL, 0)
        if flFlags >= 0 {
            _ = fcntl(sockFD, F_SETFL, flFlags | O_NONBLOCK)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
            buffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in utf8.enumerated() {
                buffer[index] = byte
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(sockFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(sockFD)
            throw ControlServerError.syscallFailed("bind", err)
        }

        _ = chmod(path, S_IRUSR | S_IWUSR)

        let source = DispatchSource.makeReadSource(fileDescriptor: sockFD, queue: queue)
        source.setEventHandler { [weak self] in
            self?.drainDatagrams()
        }
        source.setCancelHandler {
            Darwin.close(sockFD)
        }

        lock.lock()
        self.fd = sockFD
        self.readSource = source
        self.ownsFile = true
        lock.unlock()

        source.resume()
    }

    private func drainDatagrams() {
        var buffer = [UInt8](repeating: 0, count: 4_096)

        while true {
            lock.lock()
            let currentFD = fd
            lock.unlock()
            guard currentFD >= 0 else { return }

            let count = Darwin.recv(currentFD, &buffer, buffer.count, 0)
            if count > 0 {
                let text = String(decoding: buffer.prefix(count), as: UTF8.self)
                let message = SdNotifyMessage.parse(text)
                if !message.isEmpty {
                    onMessage(message)
                }
                continue
            }

            if count < 0 && errno == EINTR {
                continue
            }
            return
        }
    }

    private static func makeUniqueSocketURL() -> URL {
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        let filename = "prorab-sd-\(token).sock"
        let tempCandidate = FileManager.default.temporaryDirectory
            .appendingPathComponent(filename, isDirectory: false)
        if tempCandidate.path.utf8.count <= ControlSocketPath.maxUnixPathBytes {
            return tempCandidate
        }
        return URL(fileURLWithPath: "/tmp/\(filename)", isDirectory: false)
    }
}
