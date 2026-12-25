import SwiftUI

/// Brand colors derived from `assets/logo.svg` plus adaptive light/dark chrome surfaces.
enum ProrabPalette {
    /// Warm Constructivist parchment wedge (`#F6EBCD`).
    static let wedgeCream = Color(red: 246.0 / 255.0, green: 235.0 / 255.0, blue: 205.0 / 255.0)
    /// Terracotta / vermilion wordmark (`#D24B2D`).
    static let vermilion = Color(red: 210.0 / 255.0, green: 75.0 / 255.0, blue: 45.0 / 255.0)
    /// Brighter vermilion (`#EE6B4D`) for legible small text/links on dark surfaces.
    static let vermilionDark = Color(red: 238.0 / 255.0, green: 107.0 / 255.0, blue: 77.0 / 255.0)
    /// Dark window/chrome surface matching `TerminalTheme.defaultDark.background` (`#1C1E26`).
    static let darkSurface = Color(red: 0x1C / 255.0, green: 0x1E / 255.0, blue: 0x26 / 255.0)

    static func surfaceBackground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? darkSurface : Color(nsColor: .textBackgroundColor)
    }

    static func vermilionText(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? vermilionDark : vermilion
    }
}

/// Crisp native vector rendering of the Prorab logos (`assets/logo.svg` and `assets/logo-header.svg`).
struct ProrabLogoView: View {
    enum Variant {
        /// Clipped Latin PRORAB on wedge (`176.666 × 42.1343`, `assets/logo-header.svg`) for the sidebar top bar.
        case header
        /// Flat-bottom tilted Constructivist wedge (`264 × 90`, `assets/logo.svg`) for empty/welcome states.
        case hero

        var viewBox: CGSize {
            switch self {
            case .header:
                return CGSize(width: 176.666, height: 42.1343)
            case .hero:
                return CGSize(width: 264, height: 90)
            }
        }

        var aspectRatio: CGFloat {
            viewBox.width / viewBox.height
        }
    }

    var variant: Variant = .header
    var height: CGFloat? = 22

    var body: some View {
        let box = variant.viewBox
        let layers = variant == .hero ? Self.heroLayers : Self.headerLayers

        let graphic = ZStack {
            ForEach(Array(layers.enumerated()), id: \.offset) { _, layer in
                SVGPathShape(commands: layer.commands, viewBox: box)
                    .fill(layer.color, style: FillStyle(eoFill: true))
            }
        }
        .aspectRatio(variant.aspectRatio, contentMode: .fit)
        .clipped()
        .accessibilityLabel("Prorab")

        if let height {
            graphic.frame(width: height * variant.aspectRatio, height: height)
        } else {
            graphic
        }
    }

    private struct VectorLayer: Sendable {
        let commands: [SVGCommand]
        let color: Color
    }

    // Verbatim paths from `assets/logo-header.svg` (clipped `176.666 × 42.1343` Latin PRORAB wedge).
    private static let headerLayers: [VectorLayer] = [
        VectorLayer(
            commands: SVGPathParser.parse("M28.3573 57.8846L28.2258 42.2069L185.656 2.19598L194.32 52.1742L30.7249 63.6025L28.3573 57.8846Z"),
            color: ProrabPalette.wedgeCream
        ),
        VectorLayer(
            commands: SVGPathParser.parse(
                "M11.9855 42.4451L5.46539 42.901L3.37171 12.9602L17.5271 11.9703C19.3859 11.8403 21.0154 12.1287 22.4154 12.8354C23.844 13.5402 24.9811 14.5957 25.8266 16.0022C26.6701 17.38 27.1579 19.0127 27.2898 20.9001C27.4218 22.7874 27.166 24.4721 26.5225 25.9539C25.879 27.4357 24.8999 28.6393 23.5852 29.5646C22.2972 30.4593 20.7237 30.9716 18.8649 31.1016L11.2296 31.6355L11.9855 42.4451ZM10.2877 18.1664L10.8336 25.9733L17.6969 25.4934C18.3546 25.4474 18.9043 25.294 19.3458 25.0333C19.7874 24.7725 20.1218 24.4186 20.3492 23.9717C20.5746 23.4961 20.6653 22.9438 20.6213 22.3147L20.4893 20.4273C20.4433 19.7696 20.2766 19.2352 19.9893 18.8243C19.7019 18.4133 19.3214 18.1094 18.8479 17.9127C18.3743 17.7159 17.8087 17.6405 17.151 17.6865L10.2877 18.1664ZM39.3676 29.4955L40.1355 40.4767L33.6154 40.9326L31.5217 10.9917L45.7201 9.99887C47.5788 9.86889 49.2083 10.1573 50.6083 10.864C52.0084 11.5707 53.1301 12.613 53.9736 13.9909C54.8171 15.3687 55.3059 17.0156 55.4398 18.9316C55.5798 20.9334 55.2463 22.7384 54.4391 24.3466C53.6586 25.9242 52.3773 27.1202 50.5951 27.9345L57.2936 39.2769L50.0443 39.7838L44.0432 29.1685L39.3676 29.4955ZM38.9837 24.0049L45.8469 23.525C46.5046 23.479 47.0543 23.3256 47.4958 23.0648C47.9374 22.8041 48.2718 22.4502 48.4992 22.0032C48.7246 21.5277 48.8153 20.9754 48.7713 20.3462L48.6393 18.4588C48.5933 17.8011 48.4266 17.2668 48.1393 16.8558C47.8519 16.4449 47.4714 16.141 46.9979 15.9442C46.5243 15.7474 45.9587 15.672 45.301 15.718L38.4377 16.198L38.9837 24.0049ZM74.1472 38.6156C71.5163 38.7996 69.159 38.3753 67.0752 37.3428C65.02 36.3083 63.3691 34.6852 62.1224 32.4734C60.8738 30.2331 60.1315 27.4257 59.8955 24.0513C59.6576 20.6482 60.0019 17.7649 60.9286 15.4011C61.8553 13.0374 63.2643 11.2003 65.1555 9.88986C67.0753 8.57741 69.3506 7.8292 71.9815 7.64523C74.641 7.45926 76.9984 7.88352 79.0535 8.91801C81.1087 9.9525 82.7596 11.5756 84.0063 13.7874C85.2529 15.9991 85.9952 18.8065 86.2332 22.2096C86.4692 25.584 86.1248 28.4674 85.2001 30.8597C84.2734 33.2234 82.8644 35.0605 80.9732 36.371C79.0821 37.6814 76.8067 38.4296 74.1472 38.6156ZM73.7423 32.8247C75.0577 32.7328 76.153 32.3688 77.0281 31.7329C77.9298 31.0664 78.5847 30.1585 78.9929 29.0092C79.4296 27.8579 79.593 26.4959 79.483 24.923L79.1711 20.4619C79.0591 18.8605 78.7078 17.5345 78.117 16.4838C77.5529 15.4025 76.779 14.6089 75.7953 14.1029C74.8382 13.5664 73.7019 13.3441 72.3865 13.4361C71.0996 13.5261 70.0053 13.9043 69.1036 14.5708C68.1999 15.2088 67.5297 16.1034 67.0929 17.2546C66.6828 18.3753 66.5337 19.7364 66.6457 21.3378L66.9576 25.7989C67.0676 27.3717 67.4047 28.6988 67.9688 29.7801C68.5615 30.8593 69.3507 31.6663 70.3364 32.2008C71.3201 32.7067 72.4554 32.9147 73.7423 32.8247ZM98.4742 25.3623L99.2421 36.3435L92.722 36.7995L90.6284 6.85857L104.827 5.86573C106.685 5.73575 108.315 6.02412 109.715 6.73085C111.115 7.43758 112.237 8.47986 113.08 9.85771C113.924 11.2356 114.413 12.8825 114.546 14.7985C114.686 16.8002 114.353 18.6052 113.546 20.2135C112.765 21.7911 111.484 22.9871 109.702 23.8014L116.4 35.1437L109.151 35.6506L103.15 25.0354L98.4742 25.3623ZM98.0903 19.8718L104.954 19.3918C105.611 19.3458 106.161 19.1925 106.602 18.9317C107.044 18.6709 107.378 18.3171 107.606 17.8701C107.831 17.3946 107.922 16.8422 107.878 16.2131L107.746 14.3257C107.7 13.668 107.533 13.1336 107.246 12.7227C106.959 12.3117 106.578 12.0079 106.105 11.8111C105.631 11.6143 105.065 11.5389 104.408 11.5849L97.5444 12.0648L98.0903 19.8718ZM146.848 33.0146L140.071 33.4885L137.428 26.5179L127.434 27.2168L125.787 34.4873L119.181 34.9493L126.953 4.31849L135.018 3.75458L146.848 33.0146ZM135.454 21.0954L133.175 15.0045L131.314 9.96208L131.099 9.97708L130.001 15.2265L128.591 21.5753L135.454 21.0954ZM150.991 32.7249L148.897 2.78402L163.439 1.76718C165.898 1.59521 167.877 2.16085 169.377 3.46411C170.876 4.76737 171.706 6.57717 171.868 8.89351C171.974 10.4091 171.803 11.6568 171.354 12.6365C170.932 13.5856 170.307 14.3046 169.479 14.7936C168.68 15.2805 167.767 15.5886 166.742 15.7177L166.76 15.9751C167.475 15.9251 168.227 16.0018 169.017 16.2052C169.808 16.4086 170.565 16.7579 171.289 17.2533C172.013 17.7486 172.622 18.4389 173.115 19.324C173.606 20.1805 173.896 21.2522 173.986 22.539C174.096 24.1118 173.853 25.5657 173.257 26.9005C172.689 28.2334 171.846 29.3269 170.728 30.181C169.638 31.0331 168.349 31.5111 166.862 31.6151L150.991 32.7249ZM156.647 19.9151L157.127 26.7784L164.634 26.2535C165.206 26.2135 165.685 26.0794 166.071 25.8512C166.484 25.5924 166.791 25.2549 166.992 24.8385C167.193 24.4222 167.273 23.928 167.233 23.3561L167.131 21.8977C167.091 21.3257 166.943 20.8476 166.686 20.4632C166.429 20.0789 166.079 19.8016 165.636 19.6314C165.22 19.4306 164.726 19.3502 164.154 19.3902L156.647 19.9151ZM155.801 7.81868L156.275 14.5961L162.752 14.1432C163.324 14.1032 163.803 13.9691 164.19 13.741C164.603 13.4822 164.895 13.1456 165.067 12.7313C165.266 12.2863 165.346 11.7779 165.306 11.2059L165.216 9.91908C165.176 9.34714 165.027 8.869 164.771 8.48464C164.54 8.06968 164.204 7.77711 163.761 7.60693C163.345 7.40615 162.85 7.32576 162.278 7.36575L155.801 7.81868Z"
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
