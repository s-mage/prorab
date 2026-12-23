import SwiftUI

/// Brand colors derived from `assets/logo.svg`.
enum ProrabPalette {
    /// Warm Constructivist parchment wedge (`#F6EBCD`).
    static let wedgeCream = Color(red: 246.0 / 255.0, green: 235.0 / 255.0, blue: 205.0 / 255.0)
    /// Terracotta / vermilion wordmark (`#D24B2D`).
    static let vermilion = Color(red: 210.0 / 255.0, green: 75.0 / 255.0, blue: 45.0 / 255.0)
}

/// Crisp native vector rendering of the Prorab logos (`assets/logo.svg` and `assets/logo-header.svg`).
struct ProrabLogoView: View {
    enum Variant {
        /// Compact horizontal lockup (`261 × 79`, `assets/logo-header.svg`) for the sidebar top bar.
        case header
        /// Flat-bottom tilted Constructivist wedge (`264 × 90`, `assets/logo.svg`) for empty/welcome states.
        case hero

        var viewBox: CGSize {
            switch self {
            case .header:
                return CGSize(width: 261, height: 79)
            case .hero:
                return CGSize(width: 264, height: 90)
            }
        }

        var aspectRatio: CGFloat {
            viewBox.width / viewBox.height
        }
    }

    var variant: Variant = .header
    var height: CGFloat = 22

    var body: some View {
        let box = variant.viewBox
        let layers = variant == .hero ? Self.heroLayers : Self.headerLayers

        ZStack {
            ForEach(Array(layers.enumerated()), id: \.offset) { _, layer in
                SVGPathShape(commands: layer.commands, viewBox: box)
                    .fill(layer.color, style: FillStyle(eoFill: true))
            }
        }
        .frame(width: height * variant.aspectRatio, height: height)
        .accessibilityLabel("Prorab")
    }

    private struct VectorLayer: Sendable {
        let commands: [SVGCommand]
        let color: Color
    }

    // Verbatim paths from `assets/logo-header.svg`.
    private static let headerLayers: [VectorLayer] = [
        VectorLayer(
            commands: SVGPathParser.parse("M0 40.0002L261 0V78.5L0 40.0002Z"),
            color: ProrabPalette.wedgeCream
        ),
        VectorLayer(
            commands: SVGPathParser.parse(
                "M37.35 57.5V22.6H65.1V57.5H57.5V29.35H44.95V57.5H37.35ZM80.3992 57.5H72.7992V22.6H89.2992C91.4659 22.6 93.3326 23.0667 94.8992 24C96.4992 24.9333 97.7326 26.25 98.5992 27.95C99.4659 29.6167 99.8992 31.55 99.8992 33.75C99.8992 35.95 99.4659 37.8833 98.5992 39.55C97.7326 41.2167 96.4992 42.5333 94.8992 43.5C93.3326 44.4333 91.4659 44.9 89.2992 44.9H80.3992V57.5ZM80.3992 29.2V38.3H88.3992C89.1659 38.3 89.8159 38.1667 90.3492 37.9C90.8826 37.6333 91.2992 37.25 91.5992 36.75C91.8992 36.2167 92.0492 35.5833 92.0492 34.85V32.65C92.0492 31.8833 91.8992 31.25 91.5992 30.75C91.2992 30.25 90.8826 29.8667 90.3492 29.6C89.8159 29.3333 89.1659 29.2 88.3992 29.2H80.3992ZM119.612 58.1C116.545 58.1 113.845 57.4167 111.512 56.05C109.212 54.6833 107.428 52.6667 106.162 50C104.895 47.3 104.262 43.9833 104.262 40.05C104.262 36.0833 104.895 32.7667 106.162 30.1C107.428 27.4333 109.212 25.4167 111.512 24.05C113.845 22.6833 116.545 22 119.612 22C122.712 22 125.412 22.6833 127.712 24.05C130.012 25.4167 131.795 27.4333 133.062 30.1C134.328 32.7667 134.962 36.0833 134.962 40.05C134.962 43.9833 134.328 47.3 133.062 50C131.795 52.6667 130.012 54.6833 127.712 56.05C125.412 57.4167 122.712 58.1 119.612 58.1ZM119.612 51.35C121.145 51.35 122.445 51.0167 123.512 50.35C124.612 49.65 125.445 48.65 126.012 47.35C126.612 46.05 126.912 44.4833 126.912 42.65V37.45C126.912 35.5833 126.612 34.0167 126.012 32.75C125.445 31.45 124.612 30.4667 123.512 29.8C122.445 29.1 121.145 28.75 119.612 28.75C118.112 28.75 116.812 29.1 115.712 29.8C114.612 30.4667 113.762 31.45 113.162 32.75C112.595 34.0167 112.312 35.5833 112.312 37.45V42.65C112.312 44.4833 112.595 46.05 113.162 47.35C113.762 48.65 114.612 49.65 115.712 50.35C116.812 51.0167 118.112 51.35 119.612 51.35ZM148.905 57.5H141.305V22.6H157.805C159.972 22.6 161.838 23.0667 163.405 24C165.005 24.9333 166.238 26.25 167.105 27.95C167.972 29.6167 168.405 31.55 168.405 33.75C168.405 35.95 167.972 37.8833 167.105 39.55C166.238 41.2167 165.005 42.5333 163.405 43.5C161.838 44.4333 159.972 44.9 157.805 44.9H148.905V57.5ZM148.905 29.2V38.3H156.905C157.672 38.3 158.322 38.1667 158.855 37.9C159.388 37.6333 159.805 37.25 160.105 36.75C160.405 36.2167 160.555 35.5833 160.555 34.85V32.65C160.555 31.8833 160.405 31.25 160.105 30.75C159.805 30.25 159.388 29.8667 158.855 29.6C158.322 29.3333 157.672 29.2 156.905 29.2H148.905ZM199.855 57.5H191.955L189.455 49.2H177.805L175.305 57.5H167.605L179.105 22.6H188.505L199.855 57.5ZM187.605 42.75L185.455 35.5L183.705 29.5H183.455L181.755 35.5L179.605 42.75H187.605ZM204.684 57.5V22.6H228.284V29.35H212.284V35.9H221.184C223.351 35.9 225.217 36.3667 226.784 37.3C228.384 38.2333 229.617 39.5167 230.484 41.15C231.351 42.7833 231.784 44.65 231.784 46.75C231.784 48.8167 231.351 50.6667 230.484 52.3C229.617 53.9 228.384 55.1667 226.784 56.1C225.217 57.0333 223.351 57.5 221.184 57.5H204.684ZM212.284 50.9H220.284C221.051 50.9 221.701 50.7667 222.234 50.5C222.767 50.2333 223.184 49.85 223.484 49.35C223.784 48.8167 223.934 48.1833 223.934 47.45V45.95C223.934 45.1833 223.784 44.55 223.484 44.05C223.184 43.55 222.767 43.1667 222.234 42.9C221.701 42.6333 221.051 42.5 220.284 42.5H212.284V50.9Z"
            ),
            color: ProrabPalette.vermilion
        ),
    ]

    // Verbatim paths from `assets/logo.svg` (flat-bottom Constructivist wedge).
    private static let heroLayers: [VectorLayer] = [
        VectorLayer(
            commands: SVGPathParser.parse("M0.000104753 77.258L252.492 -0.000211969L263.824 77.6776L0.000104753 77.258Z"),
            color: ProrabPalette.wedgeCream
        ),
        VectorLayer(
            commands: SVGPathParser.parse("M39.4851 89.1828L34.4471 54.6483L61.9064 50.6425L66.9444 85.1769L59.424 86.274L55.3604 58.4189L42.9419 60.2305L47.0055 88.0857L39.4851 89.1828Z"),
            color: ProrabPalette.vermilion
        ),
        VectorLayer(
            commands: SVGPathParser.parse("M82.0834 82.9684L74.563 84.0655L69.525 49.531L85.8522 47.1491C87.9961 46.8364 89.9106 47.0287 91.5956 47.7261C93.3136 48.4187 94.7241 49.5435 95.8271 51.1006C96.9252 52.6247 97.6331 54.4752 97.9507 56.6522C98.2683 58.8291 98.1186 60.8048 97.5016 62.5791C96.8846 64.3534 95.8542 65.8343 94.4106 67.0218C92.995 68.1716 91.2153 68.9028 89.0713 69.2156L80.2645 70.5003L82.0834 82.9684ZM77.9981 54.9648L79.3118 63.9695L87.228 62.8146C87.9866 62.7039 88.6106 62.4782 89.0998 62.1373C89.5891 61.7964 89.946 61.357 90.1707 60.8189C90.3906 60.2479 90.4476 59.5995 90.3417 58.8739L90.0241 56.6969C89.9135 55.9383 89.6736 55.3332 89.3046 54.8818C88.9355 54.4303 88.4679 54.1111 87.9017 53.9242C87.3354 53.7374 86.673 53.6993 85.9143 53.8099L77.9981 54.9648Z"),
            color: ProrabPalette.vermilion
        ),
        VectorLayer(
            commands: SVGPathParser.parse("M120.972 77.9015C117.937 78.3442 115.167 78.0578 112.661 77.0423C110.188 76.0219 108.132 74.2838 106.493 71.8279C104.85 69.3391 103.745 66.1486 103.177 62.2564C102.604 58.3313 102.752 54.958 103.621 52.1364C104.489 49.3148 105.963 47.0618 108.041 45.3774C110.153 43.6883 112.726 42.6223 115.761 42.1796C118.828 41.7321 121.598 42.0185 124.072 43.0389C126.545 44.0592 128.601 45.7973 130.239 48.2532C131.877 50.7091 132.983 53.8996 133.555 57.8247C134.123 61.7168 133.975 65.0902 133.112 67.9448C132.243 70.7663 130.77 73.0193 128.691 74.7037C126.612 76.3881 124.039 77.454 120.972 77.9015ZM119.997 71.2222C121.515 71.0009 122.753 70.4834 123.712 69.6697C124.7 68.8182 125.38 67.7084 125.753 66.3402C126.159 64.9672 126.23 63.3737 125.965 61.5595L125.214 56.414C124.945 54.5669 124.422 53.0599 123.645 51.8932C122.897 50.6886 121.93 49.8358 120.746 49.3349C119.589 48.7963 118.252 48.6376 116.735 48.8589C115.251 49.0755 114.015 49.6095 113.027 50.4609C112.035 51.2794 111.336 52.3751 110.93 53.7481C110.552 55.0833 110.498 56.6745 110.767 58.5216L111.518 63.6671C111.783 65.4813 112.289 66.9906 113.038 68.1952C113.819 69.395 114.804 70.2618 115.994 70.7957C117.179 71.2966 118.513 71.4387 119.997 71.2222Z"),
            color: ProrabPalette.vermilion
        ),
        VectorLayer(
            commands: SVGPathParser.parse("M149.872 73.0791L142.351 74.1762L137.313 39.6418L153.64 37.2599C155.784 36.9471 157.699 37.1394 159.384 37.8368C161.102 38.5294 162.512 39.6543 163.615 41.2113C164.714 42.7354 165.421 44.586 165.739 46.7629C166.057 48.9399 165.907 50.9155 165.29 52.6898C164.673 54.4642 163.643 55.9451 162.199 57.1326C160.783 58.2823 159.004 59.0136 156.86 59.3263L148.053 60.6111L149.872 73.0791ZM145.786 45.0755L147.1 54.0802L155.016 52.9254C155.775 52.8147 156.399 52.5889 156.888 52.2481C157.377 51.9072 157.734 51.4677 157.959 50.9297C158.179 50.3586 158.236 49.7103 158.13 48.9846L157.812 46.8076C157.702 46.049 157.462 45.444 157.093 44.9925C156.724 44.5411 156.256 44.2219 155.69 44.035C155.124 43.8481 154.461 43.81 153.703 43.9207L145.786 45.0755Z"),
            color: ProrabPalette.vermilion
        ),
        VectorLayer(
            commands: SVGPathParser.parse("M200.288 65.7241L192.471 66.8645L188.799 59.0124L177.271 60.6941L175.996 69.2681L168.376 70.3796L174.718 34.1851L184.019 32.8281L200.288 65.7241ZM186.038 52.897L182.863 46.0333L180.266 40.3487L180.018 40.3848L179.202 46.5674L178.121 54.0518L186.038 52.897Z"),
            color: ProrabPalette.vermilion
        ),
        VectorLayer(
            commands: SVGPathParser.parse("M205.066 65.0271L200.028 30.4926L223.381 27.0858L224.356 33.7651L208.523 36.0748L209.469 42.5562L218.275 41.2714C220.419 40.9587 222.334 41.151 224.019 41.8484C225.737 42.541 227.143 43.6328 228.236 45.1239C229.329 46.6151 230.028 48.3996 230.331 50.4776C230.629 52.5227 230.467 54.4158 229.846 56.1572C229.219 57.8655 228.181 59.2969 226.733 60.4515C225.317 61.6012 223.538 62.3324 221.394 62.6452L205.066 65.0271ZM211.634 57.3991L219.55 56.2443C220.309 56.1336 220.933 55.9078 221.422 55.567C221.911 55.2261 222.268 54.7866 222.493 54.2486C222.713 53.6775 222.77 53.0291 222.664 52.3035L222.447 50.8192C222.337 50.0606 222.097 49.4555 221.728 49.0041C221.359 48.5526 220.891 48.2334 220.325 48.0466C219.759 47.8597 219.096 47.8216 218.338 47.9322L210.421 49.0871L211.634 57.3991Z"),
            color: ProrabPalette.vermilion
        ),
    ]
}

private enum SVGCommand: Sendable {
    case move(CGPoint)
    case line(CGPoint)
    case curve(CGPoint, CGPoint, CGPoint)
    case close
}

private struct SVGPathShape: Shape {
    let commands: [SVGCommand]
    let viewBox: CGSize

    func path(in rect: CGRect) -> Path {
        let sx = rect.width / viewBox.width
        let sy = rect.height / viewBox.height

        func pt(_ p: CGPoint) -> CGPoint {
            CGPoint(x: rect.minX + p.x * sx, y: rect.minY + p.y * sy)
        }

        var path = Path()
        for command in commands {
            switch command {
            case let .move(p):
                path.move(to: pt(p))
            case let .line(p):
                path.addLine(to: pt(p))
            case let .curve(c1, c2, end):
                path.addCurve(to: pt(end), control1: pt(c1), control2: pt(c2))
            case .close:
                path.closeSubpath()
            }
        }
        return path
    }
}

private enum SVGPathParser {
    /// Parses absolute SVG path commands (`M`, `L`, `H`, `V`, `C`, `Z`), including scientific notation.
    static func parse(_ data: String) -> [SVGCommand] {
        var commands: [SVGCommand] = []
        var index = data.startIndex
        var current = CGPoint.zero
        var lastOp: Character = "M"

        func skipSeparators() {
            while index < data.endIndex, data[index].isWhitespace || data[index] == "," {
                index = data.index(after: index)
            }
        }

        func readNumber() -> CGFloat? {
            skipSeparators()
            guard index < data.endIndex else { return nil }
            let start = index
            if data[index] == "-" || data[index] == "+" {
                index = data.index(after: index)
            }
            var hasDot = false
            while index < data.endIndex {
                let ch = data[index]
                if ch.isNumber {
                    index = data.index(after: index)
                } else if ch == "." && !hasDot {
                    hasDot = true
                    index = data.index(after: index)
                } else {
                    break
                }
            }
            if index < data.endIndex, data[index] == "e" || data[index] == "E" {
                let expIndex = data.index(after: index)
                if expIndex < data.endIndex {
                    index = expIndex
                    if data[index] == "-" || data[index] == "+" {
                        index = data.index(after: index)
                    }
                    while index < data.endIndex, data[index].isNumber {
                        index = data.index(after: index)
                    }
                }
            }
            guard index > start, let value = Double(data[start..<index]) else { return nil }
            return CGFloat(value)
        }

        while index < data.endIndex {
            skipSeparators()
            guard index < data.endIndex else { break }

            let ch = data[index]
            if ch.isLetter {
                lastOp = ch
                index = data.index(after: index)
                if ch == "Z" || ch == "z" {
                    commands.append(.close)
                    continue
                }
            }

            switch lastOp {
            case "M":
                guard let x = readNumber(), let y = readNumber() else { return commands }
                current = CGPoint(x: x, y: y)
                commands.append(.move(current))
                lastOp = "L"
            case "L":
                guard let x = readNumber(), let y = readNumber() else { return commands }
                current = CGPoint(x: x, y: y)
                commands.append(.line(current))
            case "H":
                guard let x = readNumber() else { return commands }
                current = CGPoint(x: x, y: current.y)
                commands.append(.line(current))
            case "V":
                guard let y = readNumber() else { return commands }
                current = CGPoint(x: current.x, y: y)
                commands.append(.line(current))
            case "C":
                guard let x1 = readNumber(), let y1 = readNumber(),
                      let x2 = readNumber(), let y2 = readNumber(),
                      let x = readNumber(), let y = readNumber()
                else { return commands }
                current = CGPoint(x: x, y: y)
                commands.append(.curve(CGPoint(x: x1, y: y1), CGPoint(x: x2, y: y2), current))
            default:
                return commands
            }
        }

        return commands
    }
}
