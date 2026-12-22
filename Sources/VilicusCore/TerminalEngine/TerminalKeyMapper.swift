import Foundation
import GhosttyVt

/// Platform-neutral keyboard modifiers passed from AppKit (`NSEvent.ModifierFlags`) into `VilicusCore`.
public struct TerminalKeyModifiers: OptionSet, Sendable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    public static let shift = TerminalKeyModifiers(rawValue: 1 << 0)
    public static let control = TerminalKeyModifiers(rawValue: 1 << 1)
    public static let option = TerminalKeyModifiers(rawValue: 1 << 2)
    public static let command = TerminalKeyModifiers(rawValue: 1 << 3)
    public static let capsLock = TerminalKeyModifiers(rawValue: 1 << 4)
}

/// Maps macOS Carbon/AppKit virtual hardware key codes (`NSEvent.keyCode`, from `<HIToolbox/Events.h>`)
/// to W3C/Ghostty physical `GhosttyKey` values so `VilicusApp` stays decoupled from C headers.
public enum TerminalKeyMapper {
    public static func ghosttyMods(from modifiers: TerminalKeyModifiers) -> GhosttyMods {
        var result: GhosttyMods = 0
        if modifiers.contains(.shift) { result |= GhosttyMods(GHOSTTY_MODS_SHIFT) }
        if modifiers.contains(.control) { result |= GhosttyMods(GHOSTTY_MODS_CTRL) }
        if modifiers.contains(.option) { result |= GhosttyMods(GHOSTTY_MODS_ALT) }
        if modifiers.contains(.command) { result |= GhosttyMods(GHOSTTY_MODS_SUPER) }
        if modifiers.contains(.capsLock) { result |= GhosttyMods(GHOSTTY_MODS_CAPS_LOCK) }
        return result
    }

    public static func ghosttyKey(forMacKeyCode keyCode: UInt16) -> GhosttyKey {
        switch keyCode {
        // Letters (ANSI layout physical codes)
        case 0x00: return GHOSTTY_KEY_A
        case 0x0B: return GHOSTTY_KEY_B
        case 0x08: return GHOSTTY_KEY_C
        case 0x02: return GHOSTTY_KEY_D
        case 0x0E: return GHOSTTY_KEY_E
        case 0x03: return GHOSTTY_KEY_F
        case 0x05: return GHOSTTY_KEY_G
        case 0x04: return GHOSTTY_KEY_H
        case 0x22: return GHOSTTY_KEY_I
        case 0x26: return GHOSTTY_KEY_J
        case 0x28: return GHOSTTY_KEY_K
        case 0x25: return GHOSTTY_KEY_L
        case 0x2E: return GHOSTTY_KEY_M
        case 0x2D: return GHOSTTY_KEY_N
        case 0x1F: return GHOSTTY_KEY_O
        case 0x23: return GHOSTTY_KEY_P
        case 0x0C: return GHOSTTY_KEY_Q
        case 0x0F: return GHOSTTY_KEY_R
        case 0x01: return GHOSTTY_KEY_S
        case 0x11: return GHOSTTY_KEY_T
        case 0x20: return GHOSTTY_KEY_U
        case 0x09: return GHOSTTY_KEY_V
        case 0x0D: return GHOSTTY_KEY_W
        case 0x07: return GHOSTTY_KEY_X
        case 0x10: return GHOSTTY_KEY_Y
        case 0x06: return GHOSTTY_KEY_Z

        // Digits
        case 0x1D: return GHOSTTY_KEY_DIGIT_0
        case 0x12: return GHOSTTY_KEY_DIGIT_1
        case 0x13: return GHOSTTY_KEY_DIGIT_2
        case 0x14: return GHOSTTY_KEY_DIGIT_3
        case 0x15: return GHOSTTY_KEY_DIGIT_4
        case 0x17: return GHOSTTY_KEY_DIGIT_5
        case 0x16: return GHOSTTY_KEY_DIGIT_6
        case 0x1A: return GHOSTTY_KEY_DIGIT_7
        case 0x1C: return GHOSTTY_KEY_DIGIT_8
        case 0x19: return GHOSTTY_KEY_DIGIT_9

        // Punctuation
        case 0x18: return GHOSTTY_KEY_EQUAL
        case 0x1B: return GHOSTTY_KEY_MINUS
        case 0x1E: return GHOSTTY_KEY_BRACKET_RIGHT
        case 0x21: return GHOSTTY_KEY_BRACKET_LEFT
        case 0x27: return GHOSTTY_KEY_QUOTE
        case 0x29: return GHOSTTY_KEY_SEMICOLON
        case 0x2A: return GHOSTTY_KEY_BACKSLASH
        case 0x2B: return GHOSTTY_KEY_COMMA
        case 0x2C: return GHOSTTY_KEY_SLASH
        case 0x2F: return GHOSTTY_KEY_PERIOD
        case 0x32: return GHOSTTY_KEY_BACKQUOTE

        // Functional & Editing
        case 0x24: return GHOSTTY_KEY_ENTER
        case 0x30: return GHOSTTY_KEY_TAB
        case 0x31: return GHOSTTY_KEY_SPACE
        case 0x33: return GHOSTTY_KEY_BACKSPACE
        case 0x35: return GHOSTTY_KEY_ESCAPE
        case 0x4C: return GHOSTTY_KEY_NUMPAD_ENTER
        case 0x75: return GHOSTTY_KEY_DELETE
        case 0x73: return GHOSTTY_KEY_HOME
        case 0x77: return GHOSTTY_KEY_END
        case 0x74: return GHOSTTY_KEY_PAGE_UP
        case 0x79: return GHOSTTY_KEY_PAGE_DOWN

        // Arrows
        case 0x7B: return GHOSTTY_KEY_ARROW_LEFT
        case 0x7C: return GHOSTTY_KEY_ARROW_RIGHT
        case 0x7D: return GHOSTTY_KEY_ARROW_DOWN
        case 0x7E: return GHOSTTY_KEY_ARROW_UP

        // Function keys
        case 0x7A: return GHOSTTY_KEY_F1
        case 0x78: return GHOSTTY_KEY_F2
        case 0x63: return GHOSTTY_KEY_F3
        case 0x76: return GHOSTTY_KEY_F4
        case 0x60: return GHOSTTY_KEY_F5
        case 0x61: return GHOSTTY_KEY_F6
        case 0x62: return GHOSTTY_KEY_F7
        case 0x64: return GHOSTTY_KEY_F8
        case 0x65: return GHOSTTY_KEY_F9
        case 0x6D: return GHOSTTY_KEY_F10
        case 0x67: return GHOSTTY_KEY_F11
        case 0x6F: return GHOSTTY_KEY_F12

        default:
            return GHOSTTY_KEY_UNIDENTIFIED
        }
    }

    /// Strips C0 controls and macOS Private Use Area function key scalars (U+F700–U+F8FF)
    /// as required by `ghostty_key_event_set_utf8()`.
    public static func sanitizedUtf8Text(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        let filtered = raw.unicodeScalars.filter { scalar in
            let v = scalar.value
            if v < 0x20 || v == 0x7F { return false }
            if v >= 0xF700 && v <= 0xF8FF { return false }
            return true
        }
        return String(String.UnicodeScalarView(filtered))
    }

    /// Extracts the first printable unshifted scalar for `ghostty_key_event_set_unshifted_codepoint()`.
    public static func unshiftedCodepoint(from charactersIgnoringModifiers: String?) -> UInt32 {
        guard let scalar = charactersIgnoringModifiers?.unicodeScalars.first else { return 0 }
        let v = scalar.value
        if v < 0x20 || v == 0x7F || (v >= 0xF700 && v <= 0xF8FF) {
            return 0
        }
        return v
    }
}
