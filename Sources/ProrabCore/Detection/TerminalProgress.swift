import Foundation

/// Progress bar state reported by a running program via `OSC 9;4`
/// (ConEmu / Windows Terminal / Ghostty progress sequence).
public enum TerminalProgressState: String, Codable, Equatable, Sendable {
    case set
    case error
    case indeterminate
    case pause
}

/// Active `OSC 9;4` progress bar state for a terminal session.
public struct TerminalProgress: Codable, Equatable, Sendable {
    public let state: TerminalProgressState
    /// Determinate percentage in `0...100`, or `nil` when omitted / indeterminate.
    public let progress: Int?

    public init(state: TerminalProgressState, progress: Int? = nil) {
        self.state = state
        if state == .indeterminate {
            self.progress = nil
        } else {
            self.progress = progress.map { max(0, min(100, $0)) }
        }
    }
}
