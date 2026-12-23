import Foundation

/// Strips VT/ANSI escape sequences (CSI, OSC, DCS/APC/PM/SOS, 2-byte ESC) from raw PTY bytes
/// so watcher detectors and rolling log files see clean plain text.
///
/// Stateful across chunks so an escape sequence split across two `read()` calls is never leaked.
public struct AnsiStripper: Sendable {
    private enum State: Sendable {
        case ground
        case escape
        case csi
        case osc
        case oscEscape
        case stringSeq
        case stringEscape
    }

    private var state: State = .ground

    public init() {}

    /// Consumes a raw UTF-8 chunk and returns plain text with ANSI escape sequences removed.
    public mutating func strip(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }

        var output = [UInt8]()
        output.reserveCapacity(data.count)

        for byte in data {
            switch state {
            case .ground:
                if byte == 0x1B { // ESC
                    state = .escape
                } else if byte == 0x07 || byte == 0x08 || byte == 0x00 {
                    // Skip BEL, BS, NUL noise in plain logs.
                    continue
                } else {
                    output.append(byte)
                }

            case .escape:
                switch byte {
                case 0x5B: // '[' -> CSI
                    state = .csi
                case 0x5D: // ']' -> OSC
                    state = .osc
                case 0x50, 0x58, 0x5E, 0x5F: // P (DCS), X (SOS), ^ (PM), _ (APC)
                    state = .stringSeq
                case 0x20...0x2F:
                    // Intermediate bytes (e.g. charset designations like ESC ( B); stay in escape until final.
                    continue
                default:
                    // 2-byte escape sequence finished.
                    state = .ground
                }

            case .csi:
                // Final byte of CSI is 0x40..0x7E (ECMA-48 §5.4).
                if byte >= 0x40 && byte <= 0x7E {
                    state = .ground
                }

            case .osc:
                if byte == 0x07 { // BEL terminates OSC
                    state = .ground
                } else if byte == 0x1B {
                    state = .oscEscape
                }

            case .oscEscape:
                if byte == 0x5C { // '\' completes ST (ESC \)
                    state = .ground
                } else {
                    state = .osc
                }

            case .stringSeq:
                if byte == 0x1B {
                    state = .stringEscape
                }

            case .stringEscape:
                if byte == 0x5C {
                    state = .ground
                } else {
                    state = .stringSeq
                }
            }
        }

        return String(decoding: output, as: UTF8.self)
    }

    /// Convenience one-shot helper for tests and complete strings.
    public static func strip(_ text: String) -> String {
        var stripper = AnsiStripper()
        return stripper.strip(Data(text.utf8))
    }
}
