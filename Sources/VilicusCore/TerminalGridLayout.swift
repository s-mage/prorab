import Foundation

/// Pure layout math for the adaptive multi-pane terminal grid.
///
/// Layout targets (at wide desktop widths):
/// - 1 pane  -> 1 full pane
/// - 2 panes -> 2 columns x 1 row
/// - 3 panes -> 2 panes on row 1, 1 full-width pane on row 2 (no dead whitespace)
/// - 4 panes -> 2 x 2
/// - 5 panes -> 3 panes on row 1, 2 panes on row 2
/// - 6 panes -> 3 x 2
/// - 7+      -> 3 columns per row (clamped when window is narrower)
public struct TerminalGridLayout: Equatable, Sendable {
    public let rows: [[Int]]
    public let rowHeight: Double
    public let needsVerticalScroll: Bool

    public init(rows: [[Int]], rowHeight: Double, needsVerticalScroll: Bool) {
        self.rows = rows
        self.rowHeight = rowHeight
        self.needsVerticalScroll = needsVerticalScroll
    }

    public static func compute(
        paneCount: Int,
        availableWidth: Double,
        availableHeight: Double,
        minPaneWidth: Double = 360,
        minPaneHeight: Double = 220
    ) -> TerminalGridLayout {
        guard paneCount > 0 else {
            return TerminalGridLayout(rows: [], rowHeight: max(0, availableHeight), needsVerticalScroll: false)
        }

        let idealColumns: Int
        switch paneCount {
        case 1: idealColumns = 1
        case 2...4: idealColumns = 2
        default: idealColumns = 3
        }

        let maxFittingColumns = max(1, Int(floor(max(availableWidth, minPaneWidth) / minPaneWidth)))
        let columns = min(idealColumns, maxFittingColumns)

        var rows: [[Int]] = []
        var index = 0
        while index < paneCount {
            let end = min(paneCount, index + columns)
            rows.append(Array(index..<end))
            index = end
        }

        let rowCount = max(1, rows.count)
        let idealRowHeight = availableHeight / Double(rowCount)
        let needsScroll = idealRowHeight < minPaneHeight
        let rowHeight = max(minPaneHeight, idealRowHeight)

        return TerminalGridLayout(
            rows: rows,
            rowHeight: rowHeight,
            needsVerticalScroll: needsScroll
        )
    }
}
