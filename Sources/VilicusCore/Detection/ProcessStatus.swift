import Foundation

/// Reliable process lifecycle & watcher build state shown in the sidebar and detail header.
public enum ProcessStatus: Equatable, Sendable {
    /// Never started, or cleanly stopped by the user.
    case stopped
    /// Stop was requested by the user and the process group is shutting down.
    case stopping
    /// Actively running with no detected compilation failures.
    case running
    /// Still running (e.g. `tsc --watch` or `esbuild --watch`), but the latest build failed.
    case buildError(count: Int)
    /// Process terminated on its own (non-user stop) with an exit code.
    case exited(code: Int32)

    public var isRunning: Bool {
        switch self {
        case .running, .buildError:
            return true
        case .stopped, .stopping, .exited:
            return false
        }
    }

    public var isActiveOrStopping: Bool {
        switch self {
        case .running, .buildError, .stopping:
            return true
        case .stopped, .exited:
            return false
        }
    }

    public var isUnhealthy: Bool {
        switch self {
        case .buildError:
            return true
        case let .exited(code):
            return code != 0
        case .stopped, .stopping, .running:
            return false
        }
    }
}
