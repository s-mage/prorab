import SwiftUI

/// Custom sharp-cornered geometric icon set for Prorab, drawn on a unified `16 × 16` optical keyline grid.
///
/// Design principles:
/// - **No rounded corners:** sharp 90° miter joins and butt/square line caps throughout.
/// - **Uniform visual weight:** all action icons (`play`, `stop`, `reload`, `copyLog`, `copyError`,
///   `close`, `plus`) use the same outlined stroke weight so filled and stroked icons never clash.
/// - **Optical sizing & alignment:** heavy squares (`stop`: `8.6 × 8.6`) sit slightly inset relative to
///   open circles (`reload`: `9.8 × 9.8`) and asymmetric triangles (`play`: shifted `+0.6` right) so
///   neighboring buttons feel identical in size and centered on one axis.
enum ProrabGlyph: Sendable {
    // Action icons (outlined, uniform weight)
    case play
    case stop
    case reload
    case copyLog
    case copyError
    case close
    case plus
    case search
    case chevronUp
    case chevronDown

    // Status icons (sharp geometric industrial & Constructivist glove indicators)
    case statusRunning
    case statusStopped
    case statusStopping
    case statusDone
    case statusAttention
    case statusWarning
    case statusError
    case statusFailed
}

struct ProrabIcon: View {
    let glyph: ProrabGlyph
    var size: CGFloat = 12
    /// Stroke thickness on the `16 × 16` design grid (scaled proportionally to `size`).
    var gridStrokeWidth: CGFloat = 1.6

    var body: some View {
        Canvas { context, canvasSize in
            let s = min(canvasSize.width, canvasSize.height) / 16.0
            let ox = (canvasSize.width - 16.0 * s) / 2.0
            let oy = (canvasSize.height - 16.0 * s) / 2.0

            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: ox + x * s, y: oy + y * s)
            }

            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
                CGRect(x: ox + x * s, y: oy + y * s, width: w * s, height: h * s)
            }

            let stroke = StrokeStyle(
                lineWidth: max(1.0, gridStrokeWidth * s),
                lineCap: .butt,
                lineJoin: .miter,
                miterLimit: 4
            )
            let squareStroke = StrokeStyle(
                lineWidth: max(1.0, gridStrokeWidth * s),
                lineCap: .square,
                lineJoin: .miter,
                miterLimit: 4
            )

            switch glyph {
            case .play:
                // Optically shifted +0.6 right so triangle centroid sits dead-center.
                var p = Path()
                p.move(to: pt(4.6, 3.0))
                p.addLine(to: pt(12.9, 8.0))
                p.addLine(to: pt(4.6, 13.0))
                p.closeSubpath()
                context.stroke(p, with: .foreground, style: stroke)

            case .stop:
                // Inset slightly (`8.6 × 8.6`) to match optical mass of circular `reload` and `play`.
                let p = Path(rect(3.7, 3.7, 8.6, 8.6))
                context.stroke(p, with: .foreground, style: stroke)

            case .reload:
                // 280° clockwise arc with Figma-tuned directional arrowhead (`assets/icons/reload.svg`).
                let radius = 5.0 * s
                let center = pt(8.0, 8.0)
                var arc = Path()
                arc.addArc(
                    center: center,
                    radius: radius,
                    startAngle: .degrees(35),
                    endAngle: .degrees(315),
                    clockwise: false
                )
                context.stroke(arc, with: .foreground, style: stroke)

                var head = Path()
                head.move(to: pt(12.0, 1.5))
                head.addLine(to: pt(12.2758, 5.28912))
                head.addLine(to: pt(8.98891, 5.80971))
                context.stroke(head, with: .foreground, style: stroke)

            case .copyLog:
                // Sharp rectangular log sheet (`8.6 × 10.4`) with two crisp lines.
                let sheet = Path(rect(3.7, 2.8, 8.6, 10.4))
                context.stroke(sheet, with: .foreground, style: stroke)

                var lines = Path()
                lines.move(to: pt(5.8, 6.4))
                lines.addLine(to: pt(10.2, 6.4))
                lines.move(to: pt(5.8, 9.6))
                lines.addLine(to: pt(9.2, 9.6))
                context.stroke(lines, with: .foreground, style: stroke)

            case .copyError:
                // Sharp-cornered outlined warning triangle + crisp `!` bar and square dot.
                var tri = Path()
                tri.move(to: pt(8.0, 2.6))
                tri.addLine(to: pt(13.8, 13.0))
                tri.addLine(to: pt(2.2, 13.0))
                tri.closeSubpath()
                context.stroke(tri, with: .foreground, style: stroke)

                var bang = Path()
                bang.move(to: pt(8.0, 6.3))
                bang.addLine(to: pt(8.0, 9.5))
                context.stroke(bang, with: .foreground, style: stroke)

                context.fill(Path(rect(7.2, 10.4, 1.6, 1.5)), with: .foreground)

            case .close:
                // Sharp diagonal cross matching `stop`'s `8.6 × 8.6` optical footprint.
                var xPath = Path()
                xPath.move(to: pt(3.7, 3.7))
                xPath.addLine(to: pt(12.3, 12.3))
                xPath.move(to: pt(12.3, 3.7))
                xPath.addLine(to: pt(3.7, 12.3))
                context.stroke(xPath, with: .foreground, style: squareStroke)

            case .plus:
                // Sharp geometric plus (`9.2 × 9.2`).
                var plus = Path()
                plus.move(to: pt(8.0, 3.4))
                plus.addLine(to: pt(8.0, 12.6))
                plus.move(to: pt(3.4, 8.0))
                plus.addLine(to: pt(12.6, 8.0))
                context.stroke(plus, with: .foreground, style: stroke)

            case .search:
                // Crisp geometric lens (`7.4 × 7.4`) + sharp 45° handle.
                let lens = Path(ellipseIn: rect(2.6, 2.6, 7.6, 7.6))
                context.stroke(lens, with: .foreground, style: stroke)

                var handle = Path()
                handle.move(to: pt(9.2, 9.2))
                handle.addLine(to: pt(13.4, 13.4))
                context.stroke(handle, with: .foreground, style: stroke)

            case .chevronUp:
                // Sharp 90° mitered up chevron (`^`).
                var up = Path()
                up.move(to: pt(3.5, 10.2))
                up.addLine(to: pt(8.0, 5.7))
                up.addLine(to: pt(12.5, 10.2))
                context.stroke(up, with: .foreground, style: stroke)

            case .chevronDown:
                // Sharp 90° mitered down chevron (`v`).
                var down = Path()
                down.move(to: pt(3.5, 5.8))
                down.addLine(to: pt(8.0, 10.3))
                down.addLine(to: pt(12.5, 5.8))
                context.stroke(down, with: .foreground, style: stroke)

            // MARK: - Status Icons

            case .statusRunning:
                // Construction-worker glove thumbs-up (`assets/icons/status-thumb-up.svg`).
                context.fill(Path(rect(1.2, 6.8, 2.6, 7.4)), with: .foreground)
                var hand = Path()
                hand.move(to: pt(4.7, 6.8))
                hand.addLine(to: pt(7.2, 3.8))
                hand.addLine(to: pt(7.2, 1.6))
                hand.addLine(to: pt(9.8, 1.6))
                hand.addLine(to: pt(9.8, 5.6))
                hand.addLine(to: pt(14.8, 5.6))
                hand.addLine(to: pt(14.8, 8.0))
                hand.addLine(to: pt(10.6, 8.0))
                hand.addLine(to: pt(10.6, 8.7))
                hand.addLine(to: pt(14.4, 8.7))
                hand.addLine(to: pt(14.4, 11.1))
                hand.addLine(to: pt(10.6, 11.1))
                hand.addLine(to: pt(10.6, 11.8))
                hand.addLine(to: pt(13.8, 11.8))
                hand.addLine(to: pt(13.8, 14.2))
                hand.addLine(to: pt(4.7, 14.2))
                hand.closeSubpath()
                context.fill(hand, with: .foreground)

            case .statusStopped:
                // Crisp hollow square sized to match 12 pt monospace x-height.
                context.stroke(Path(rect(3.0, 3.0, 10.0, 10.0)), with: .foreground, style: stroke)

            case .statusStopping:
                // Hollow square with centered inner square (transitional state).
                context.stroke(Path(rect(3.0, 3.0, 10.0, 10.0)), with: .foreground, style: stroke)
                context.fill(Path(rect(6.4, 6.4, 3.2, 3.2)), with: .foreground)

            case .statusDone:
                // Sharp-cornered geometric checkmark (square cap, miter join).
                var check = Path()
                check.move(to: pt(2.8, 8.4))
                check.addLine(to: pt(6.5, 12.0))
                check.addLine(to: pt(13.4, 4.2))
                context.stroke(check, with: .foreground, style: squareStroke)

            case .statusAttention:
                // Geometric sharp-edged raised palm (Constructivist halt glove, `assets/icons/status-attention.svg`).
                // 4 vertical finger bars + right-angled thumb + solid rectangular palm.
                context.fill(Path(rect(4.0, 3.0, 1.8, 5.4)), with: .foreground)  // index
                context.fill(Path(rect(6.5, 1.8, 1.8, 6.6)), with: .foreground)  // middle
                context.fill(Path(rect(9.0, 2.4, 1.8, 6.0)), with: .foreground)  // ring
                context.fill(Path(rect(11.5, 4.0, 1.7, 4.4)), with: .foreground) // pinky
                // Thumb jutting cleanly to the left
                context.fill(Path(rect(1.6, 7.6, 2.6, 2.0)), with: .foreground)
                context.fill(Path(rect(2.4, 9.2, 2.2, 2.2)), with: .foreground)
                // Solid rectangular palm base
                context.fill(Path(rect(4.0, 8.0, 9.2, 6.2)), with: .foreground)

            case .statusWarning:
                // Solid sharp-cornered warning triangle with punched-out `!` (even-odd fill).
                var p = Path()
                p.move(to: pt(8.0, 1.8))
                p.addLine(to: pt(14.8, 13.8))
                p.addLine(to: pt(1.2, 13.8))
                p.closeSubpath()
                // Cutout `!` bar + square dot
                p.addRect(rect(7.1, 5.8, 1.8, 4.2))
                p.addRect(rect(7.1, 10.9, 1.8, 1.7))
                context.fill(p, with: .foreground, style: FillStyle(eoFill: true))

            case .statusError:
                // Construction-worker glove clenched fist (`assets/icons/status-fist.svg`).
                context.fill(Path(rect(2.0, 3.0, 2.4, 3.6)), with: .foreground)  // index
                context.fill(Path(rect(5.1, 2.4, 2.4, 4.2)), with: .foreground)  // middle
                context.fill(Path(rect(8.2, 2.8, 2.4, 3.8)), with: .foreground)  // ring
                context.fill(Path(rect(11.3, 3.6, 2.3, 3.0)), with: .foreground) // pinky

                var palm = Path()
                palm.move(to: pt(2.0, 7.4))
                palm.addLine(to: pt(10.2, 7.4))
                palm.addLine(to: pt(10.2, 9.7))
                palm.addLine(to: pt(5.4, 9.7))
                palm.addLine(to: pt(5.4, 10.5))
                palm.addLine(to: pt(11.0, 10.5))
                palm.addLine(to: pt(11.0, 7.4))
                palm.addLine(to: pt(13.6, 7.4))
                palm.addLine(to: pt(13.6, 12.2))
                palm.addLine(to: pt(11.8, 14.2))
                palm.addLine(to: pt(3.8, 14.2))
                palm.addLine(to: pt(2.0, 12.2))
                palm.closeSubpath()
                context.fill(palm, with: .foreground)

            case .statusFailed:
                // Solid sharp square with punched-out diagonal `×` (non-zero exit).
                var p = Path()
                p.addRect(rect(2.4, 2.4, 11.2, 11.2))
                context.fill(p, with: .foreground)

                // Punch out a crisp `×` using destinationOut blend so it reveals row background.
                var xCut = Path()
                xCut.move(to: pt(5.0, 5.0))
                xCut.addLine(to: pt(11.0, 11.0))
                xCut.move(to: pt(11.0, 5.0))
                xCut.addLine(to: pt(5.0, 11.0))
                context.blendMode = .destinationOut
                context.stroke(xCut, with: .foreground, style: squareStroke)
            }
        }
        .frame(width: size, height: size)
        .compositingGroup()
        .accessibilityHidden(true)
    }
}
