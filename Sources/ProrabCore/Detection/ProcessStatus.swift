import Foundation

/// Process lifecycle and structured protocol status (`OSC 7501`, `OSC 9;4`, `sd_notify`,
/// PTY `termios` input mode, and exit code) shown in the sidebar and detail header.
public enum ProcessStatus: Equatable, Sendable {
    /// Never started, or cleanly stopped by the user.
    case stopped
    /// Stop was requested by the user (or `sd_notify` `STOPPING=1`) and the process group is shutting down.
    case stopping
    /// Actively running with no active protocol error or attention prompt.
    case running
    /// Running process needs human attention (OSC 7501 `blocked`, OSC 9;4 `pause`, or PTY non-canonical / no-echo mode).
    case needsAttention(kind: ProgramStatusKind)
    /// Running process signaled a failure via OSC 7501 (`state=error`) or OSC 9;4 (`error`).
    case programError
    /// Process terminated on its own (non-user stop) with an exit code.
    case exited(code: Int32)

    public var isRunning: Bool {
        switch self {
        case .running, .needsAttention, .programError:
            return true
        case .stopped, .stopping, .exited:
            return false
        }
    }

    public var isActiveOrStopping: Bool {
        switch self {
        case .running, .needsAttention, .programError, .stopping:
            return true
        case .stopped, .exited:
            return false
        }
    }

    /// True when the process needs developer attention (protocol error, attention prompt, or non-zero exit).
    public var isUnhealthy: Bool {
        switch self {
        case .needsAttention, .programError:
            return true
        case let .exited(code):
            return code != 0
        case .stopped, .stopping, .running:
            return false
        }
    }
}
