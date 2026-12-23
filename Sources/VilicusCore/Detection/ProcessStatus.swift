import Foundation

/// Reliable process lifecycle, watcher build state, and OSC 7501 program status
/// shown in the sidebar and detail header.
public enum ProcessStatus: Equatable, Sendable {
    /// Never started, or cleanly stopped by the user.
    case stopped
    /// Stop was requested by the user and the process group is shutting down.
    case stopping
    /// Actively running with no detected compilation failures or attention prompts.
    case running
    /// Running process signaled via OSC 7501 that it is blocked waiting on human input.
    case needsAttention(kind: ProgramStatusKind)
    /// Running process signaled a failure via OSC 7501 (`state=error`).
    case programError
    /// Still running (e.g. `tsc --watch` or `esbuild --watch`), but the latest build failed.
    case buildError(count: Int)
    /// Process terminated on its own (non-user stop) with an exit code.
    case exited(code: Int32)

    public var isRunning: Bool {
        switch self {
        case .running, .needsAttention, .programError, .buildError:
            return true
        case .stopped, .stopping, .exited:
            return false
        }
    }

    public var isActiveOrStopping: Bool {
        switch self {
        case .running, .needsAttention, .programError, .buildError, .stopping:
            return true
        case .stopped, .exited:
            return false
        }
    }

    /// True when the process needs developer attention (failed build, OSC 7501 error/blocked, or non-zero exit).
    public var isUnhealthy: Bool {
        switch self {
        case .needsAttention, .programError, .buildError:
            return true
        case let .exited(code):
            return code != 0
        case .stopped, .stopping, .running:
            return false
        }
    }
}
