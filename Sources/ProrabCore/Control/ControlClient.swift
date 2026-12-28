import Darwin
import Foundation

public enum ControlClientError: Error, LocalizedError, Sendable {
    case socketPathTooLong(String)
    case appNotRunning(String)
    case permissionDenied(String, Int32)
    case transportError(String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case let .socketPathTooLong(path):
            return "Control socket path is too long: \(path)"
        case let .appNotRunning(path):
            return "Prorab.app is not running (could not connect to \(path)). Launch Prorab first."
        case let .permissionDenied(path, code):
            return "Permission denied connecting to Prorab control socket at \(path) (errno \(code)). If running inside a sandbox, allowlist this socket path or set \(ControlSocketPath.envVarName) to a permitted path."
        case let .transportError(detail):
            return "Control socket error: \(detail)"
        case let .invalidResponse(detail):
            return "Invalid response from Prorab: \(detail)"
        }
    }
}

/// Synchronous Unix domain socket client used by `prorab` CLI and integration tests.
public struct ControlClient: Sendable {
    public let socketURL: URL

    public init(socketURL: URL = ControlSocketPath.defaultURL) {
        self.socketURL = socketURL
    }

    /// Sends one `ControlRequest` over the local Unix domain socket and decodes `ControlResponse`.
    public func send(_ request: ControlRequest, timeoutSeconds: Double = 65.0) throws -> ControlResponse {
        let path = socketURL.path
        let utf8 = Array(path.utf8)
        guard utf8.count <= ControlSocketPath.maxUnixPathBytes else {
            throw ControlClientError.socketPathTooLong(path)
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw ControlClientError.transportError("socket() failed (errno \(errno))")
        }
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let clampedTimeout = max(1, Int(ceil(timeoutSeconds)))
        var timeout = timeval(tv_sec: clampedTimeout, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
            buffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in utf8.enumerated() {
                buffer[index] = byte
            }
        }

        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            let err = errno
            if err == ENOENT || err == ECONNREFUSED {
                throw ControlClientError.appNotRunning(path)
            }
            if err == EPERM || err == EACCES {
                throw ControlClientError.permissionDenied(path, err)
            }
            throw ControlClientError.transportError("\(String(cString: strerror(err))) (errno \(err))")
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var payload = try encoder.encode(request)
        payload.append(0x0A)

        try payload.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuf.count {
                let written = Darwin.write(fd, base.advanced(by: totalWritten), rawBuf.count - totalWritten)
                if written > 0 {
                    totalWritten += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    let err = errno
                    throw ControlClientError.transportError("write failed: \(String(cString: strerror(err)))")
                }
            }
        }

        var responseData = Data()
        var chunk = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count > 0 {
                if let newlineIdx = chunk[0..<count].firstIndex(of: 0x0A) {
                    responseData.append(contentsOf: chunk[0..<newlineIdx])
                    break
                }
                responseData.append(contentsOf: chunk[0..<count])
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                let err = errno
                throw ControlClientError.transportError("read failed: \(String(cString: strerror(err)))")
            }
        }

        guard !responseData.isEmpty else {
            throw ControlClientError.invalidResponse("Server closed connection without a response.")
        }

        do {
            return try JSONDecoder().decode(ControlResponse.self, from: responseData)
        } catch {
            throw ControlClientError.invalidResponse(error.localizedDescription)
        }
    }
}
