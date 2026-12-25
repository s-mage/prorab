import Foundation

/// 8-bit RGB color decoded from libghostty-vt.
public struct TerminalRGB: Equatable, Hashable, Sendable {
    public let r: UInt8
    public let g: UInt8
    public let b: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    public init(hex: UInt32) {
        self.r = UInt8((hex >> 16) & 0xFF)
        self.g = UInt8((hex >> 8) & 0xFF)
        self.b = UInt8(hex & 0xFF)
    }

    public static let defaultBackground = TerminalTheme.boringTomorrow.background
    public static let defaultForeground = TerminalTheme.boringTomorrow.foreground
    public static let defaultCursor = TerminalTheme.boringTomorrow.cursorBackground
}

public enum TerminalCursorStyle: Equatable, Sendable {
    case block
    case bar
    case underline
    case hollowBlock
}

public struct TerminalCursor: Equatable, Sendable {
    public let isVisible: Bool
    public let x: Int
    public let y: Int
    public let style: TerminalCursorStyle
    public let color: TerminalRGB

    public init(isVisible: Bool, x: Int, y: Int, style: TerminalCursorStyle, color: TerminalRGB) {
        self.isVisible = isVisible
        self.x = x
        self.y = y
        self.style = style
        self.color = color
    }
}

public struct TerminalCellStyle: Equatable, Hashable, Sendable {
    public let foreground: TerminalRGB
    public let background: TerminalRGB
    public let isBold: Bool
    public let isItalic: Bool
    public let isFaint: Bool
    public let isUnderline: Bool
    public let isStrikethrough: Bool
    public let isInvisible: Bool
    public let isSelected: Bool

    public init(
        foreground: TerminalRGB,
        background: TerminalRGB,
        isBold: Bool = false,
        isItalic: Bool = false,
        isFaint: Bool = false,
        isUnderline: Bool = false,
        isStrikethrough: Bool = false,
        isInvisible: Bool = false,
        isSelected: Bool = false
    ) {
        self.foreground = foreground
        self.background = background
        self.isBold = isBold
        self.isItalic = isItalic
        self.isFaint = isFaint
        self.isUnderline = isUnderline
        self.isStrikethrough = isStrikethrough
        self.isInvisible = isInvisible
        self.isSelected = isSelected
    }
}

/// One cell in a rendered terminal viewport snapshot.
/// `width == 2` is the leading cell of a wide character (e.g. CJK/emoji);
/// `width == 0` is the trailing spacer cell that follows a wide character.
public struct TerminalCell: Equatable, Sendable {
    public let text: String
    public let width: Int
    public let style: TerminalCellStyle

    public init(text: String, width: Int, style: TerminalCellStyle) {
        self.text = text
        self.width = width
        self.style = style
    }
}

/// One contiguous horizontal search highlight span inside the visible terminal viewport.
public struct TerminalSearchHighlight: Equatable, Sendable {
    public let row: Int
    public let startCol: Int
    public let endCol: Int
    public let isSelected: Bool

    public init(row: Int, startCol: Int, endCol: Int, isSelected: Bool) {
        self.row = row
        self.startCol = startCol
        self.endCol = endCol
        self.isSelected = isSelected
    }
}

/// Summary of the active terminal search query (count and 0-based selected index, newest to oldest).
public struct TerminalSearchStatus: Equatable, Sendable {
    public let query: String
    public let totalMatches: Int
    public let selectedIndex: Int?

    public init(query: String, totalMatches: Int, selectedIndex: Int?) {
        self.query = query
        self.totalMatches = totalMatches
        self.selectedIndex = selectedIndex
    }

    public static let empty = TerminalSearchStatus(query: "", totalMatches: 0, selectedIndex: nil)
}

/// Immutable frame snapshot produced by `GhosttyTerminalEngine` for lock-free CoreText drawing.
public struct TerminalSnapshot: Equatable, Sendable {
    public let cols: Int
    public let rows: Int
    public let isDark: Bool
    public let defaultBackground: TerminalRGB
    public let defaultForeground: TerminalRGB
    public let cursorForeground: TerminalRGB
    public let selectionBackground: TerminalRGB
    public let selectionForeground: TerminalRGB
    public let cursor: TerminalCursor
    public let grid: [[TerminalCell]]
    public let totalRows: Int
    public let viewportOffsetFromTop: Int
    public let scrollOffsetFromBottom: Int
    public let searchHighlights: [TerminalSearchHighlight]

    public init(
        cols: Int,
        rows: Int,
        isDark: Bool = false,
        defaultBackground: TerminalRGB,
        defaultForeground: TerminalRGB,
        cursorForeground: TerminalRGB = TerminalTheme.boringTomorrow.cursorForeground,
        selectionBackground: TerminalRGB = TerminalTheme.boringTomorrow.selectionBackground,
        selectionForeground: TerminalRGB = TerminalTheme.boringTomorrow.selectionForeground,
        cursor: TerminalCursor,
        grid: [[TerminalCell]],
        totalRows: Int,
        viewportOffsetFromTop: Int,
        scrollOffsetFromBottom: Int,
        searchHighlights: [TerminalSearchHighlight] = []
    ) {
        self.cols = cols
        self.rows = rows
        self.isDark = isDark
        self.defaultBackground = defaultBackground
        self.defaultForeground = defaultForeground
        self.cursorForeground = cursorForeground
        self.selectionBackground = selectionBackground
        self.selectionForeground = selectionForeground
        self.cursor = cursor
        self.grid = grid
        self.totalRows = totalRows
        self.viewportOffsetFromTop = viewportOffsetFromTop
        self.scrollOffsetFromBottom = scrollOffsetFromBottom
        self.searchHighlights = searchHighlights
    }
}
