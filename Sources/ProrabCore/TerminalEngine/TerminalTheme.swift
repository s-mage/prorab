import Foundation
import GhosttyVt

/// Platform-neutral light/dark appearance selector used to resolve default terminal themes
/// and respond to terminal color-scheme queries (`CSI ? 996 n` / mode `2031`).
public enum TerminalColorScheme: String, Equatable, Sendable {
    case light
    case dark
}

/// Full terminal color scheme translated cleanly into `libghostty-vt` terminal options
/// (`COLOR_FOREGROUND`, `COLOR_BACKGROUND`, `COLOR_CURSOR`, and the 256-entry `COLOR_PALETTE`)
/// plus renderer-side cursor text and selection colors.
public struct TerminalTheme: Equatable, Sendable {
    public let name: String
    public let isDark: Bool
    public let foreground: TerminalRGB
    public let background: TerminalRGB
    public let cursorBackground: TerminalRGB
    public let cursorForeground: TerminalRGB
    public let selectionBackground: TerminalRGB
    public let selectionForeground: TerminalRGB
    /// Exactly 256 RGB colors: ANSI 0–7, brights 8–15, 6x6x6 cube 16–231, grayscale 232–255.
    public let palette: [TerminalRGB]

    public init(
        name: String,
        isDark: Bool = false,
        foreground: TerminalRGB,
        background: TerminalRGB,
        cursorBackground: TerminalRGB,
        cursorForeground: TerminalRGB,
        selectionBackground: TerminalRGB,
        selectionForeground: TerminalRGB,
        palette: [TerminalRGB]
    ) {
        self.name = name
        self.isDark = isDark
        self.foreground = foreground
        self.background = background
        self.cursorBackground = cursorBackground
        self.cursorForeground = cursorForeground
        self.selectionBackground = selectionBackground
        self.selectionForeground = selectionForeground
        self.palette = palette
    }

    public static func defaultTheme(for colorScheme: TerminalColorScheme) -> TerminalTheme {
        switch colorScheme {
        case .light:
            return .boringTomorrow
        case .dark:
            return .defaultDark
        }
    }

    /// Initial dark theme using Prorab's original default colors (`#1C1E26` / `#E6E8EE`)
    /// paired with `libghostty-vt`'s built-in 256-color palette (`ghostty_color_palette_default`).
    public static let defaultDark: TerminalTheme = {
        var rawPalette = [GhosttyColorRgb](
            repeating: GhosttyColorRgb(r: 0, g: 0, b: 0),
            count: 256
        )
        rawPalette.withUnsafeMutableBufferPointer { buf in
            if let base = buf.baseAddress {
                ghostty_color_palette_default(base)
            }
        }
        return TerminalTheme(
            name: "Default Dark",
            isDark: true,
            foreground: TerminalRGB(hex: 0xE6E8EE),
            background: TerminalRGB(hex: 0x1C1E26),
            cursorBackground: TerminalRGB(hex: 0xE6E8EE),
            cursorForeground: TerminalRGB(hex: 0x1C1E26),
            selectionBackground: TerminalRGB(hex: 0x3D4C6B),
            selectionForeground: TerminalRGB(hex: 0xE6E8EE),
            palette: rawPalette.map { TerminalRGB(r: $0.r, g: $0.g, b: $0.b) }
        )
    }()

    /// Boring Tomorrow light theme translated from `boring-tomorrow/wezterm/Boring Tomorrow.toml`.
    public static let boringTomorrow: TerminalTheme = {
        let paletteHex: [UInt32] = [
            // ANSI 0..7
            0x000000, 0xc82829, 0x718c00, 0xf5871f, 0x4271ae, 0x8959a8, 0x3e999f, 0xefefef,
            // Brights 8..15
            0x8e908c, 0xffc1bf, 0xaaf2bb, 0xfee2ae, 0xa9ddff, 0xd7005f, 0x27bbbb, 0xffffff,
            // Indexed 16..231 (6x6x6 light-mode cube)
            0xffffff, 0xdbe1ef, 0xb7c3df, 0x93a7ce, 0x6d8bbe, 0x4271ae,
            0xe4e7cf, 0xc7d0c8, 0xa9b9c1, 0x8aa3ba, 0x698eb3, 0x4379ab,
            0xc9d09f, 0xb2bfa2, 0x9aafa4, 0x819fa6, 0x6590a7, 0x4381a8,
            0xacb971, 0x9caf7d, 0x8ba588, 0x789b92, 0x61929c, 0x4289a5,
            0x8fa243, 0x869e58, 0x7b9b6c, 0x6d977e, 0x5b9490, 0x4191a2,
            0x718c00, 0x6f8e32, 0x6a9150, 0x63936b, 0x559685, 0x3e999f,
            0xfdd7d0, 0xddc0ca, 0xbdabc3, 0x9d95bc, 0x7b81b4, 0x556dad,
            0xe8c8ab, 0xccb5aa, 0xb0a3a9, 0x9391a7, 0x7480a5, 0x5070a3,
            0xd2b987, 0xbaaa8b, 0xa29b90, 0x888d93, 0x6c7f97, 0x4b729a,
            0xbcaa62, 0xa89f6d, 0x949477, 0x7d8980, 0x647e88, 0x447490,
            0xa59b3c, 0x96944e, 0x858c5e, 0x72856c, 0x5c7d79, 0x3d7686,
            0x8e8d06, 0x82892e, 0x758445, 0x668059, 0x527c6b, 0x35787d,
            0xf5afa3, 0xdba0a6, 0xc091a8, 0xa483a9, 0x8676ab, 0x6569ac,
            0xe7a889, 0xcd9a8d, 0xb38c91, 0x987f95, 0x7b7298, 0x5a669b,
            0xd8a16e, 0xbf9475, 0xa6877c, 0x8c7b81, 0x706f86, 0x4f638b,
            0xc89b53, 0xb18e5d, 0x998266, 0x80776e, 0x656b75, 0x44607b,
            0xb99436, 0xa28845, 0x8c7d50, 0x74725a, 0x596763, 0x385d6c,
            0xa88d0d, 0x93832a, 0x7e783a, 0x676e47, 0x4d6352, 0x2b595d,
            0xea8678, 0xd57f83, 0xbf788d, 0xa87197, 0x8f6aa1, 0x7264aa,
            0xe38868, 0xcc7f71, 0xb4767b, 0x9b6d83, 0x81648b, 0x625c93,
            0xdb8956, 0xc27e60, 0xa87368, 0x8e6970, 0x725e77, 0x51547d,
            0xd38a44, 0xb87d4e, 0x9d7156, 0x81645c, 0x635862, 0x414c67,
            0xcb8b30, 0xae7d3b, 0x916e43, 0x736049, 0x55524e, 0x314452,
            0xc28c14, 0xa37c26, 0x846b30, 0x655b36, 0x464b3b, 0x203c3e,
            0xdb5c50, 0xcc5d62, 0xbc5d74, 0xab5e86, 0x975e97, 0x7e5fa9,
            0xdb6648, 0xc76257, 0xb35e65, 0x9c5a72, 0x84567f, 0x68528c,
            0xdc703f, 0xc2674b, 0xa95e55, 0x8e565e, 0x724e67, 0x52466f,
            0xdc7935, 0xbd6c3f, 0x9e5e46, 0x80524b, 0x604550, 0x3d3954,
            0xdc8229, 0xb77031, 0x945e36, 0x714d39, 0x4e3d3a, 0x292d3a,
            0xdc8a19, 0xb27422, 0x895e25, 0x624926, 0x3c3424, 0x152122,
            0xc82829, 0xc03543, 0xb7405c, 0xac4975, 0x9d518e, 0x8959a8,
            0xd14028, 0xc1423d, 0xaf444f, 0x9c4561, 0x864772, 0x6c4784,
            0xda5327, 0xc14e37, 0xa74843, 0x8c424e, 0x703c58, 0x513762,
            0xe36526, 0xc15830, 0x9e4b36, 0x7d3e3b, 0x5b323f, 0x372641,
            0xec7623, 0xc06228, 0x964e29, 0x6d3a29, 0x462827, 0x1f1723,
            0xf5871f, 0xc06b1d, 0x8d501a, 0x5d3616, 0x311e0f, 0x000000,
            // Indexed 232..255 (grayscale ramp)
            0xf3f3f3, 0xe8e8e8, 0xdddddd, 0xd1d1d1, 0xc6c6c6, 0xbbbbbb,
            0xb0b0b0, 0xa6a6a6, 0x9b9b9b, 0x919191, 0x868686, 0x7c7c7c,
            0x727272, 0x686868, 0x5e5e5e, 0x555555, 0x4b4b4b, 0x424242,
            0x393939, 0x303030, 0x282828, 0x1f1f1f, 0x181818, 0x0e0e0e
        ]

        return TerminalTheme(
            name: "Boring Tomorrow",
            isDark: false,
            foreground: TerminalRGB(hex: 0x000000),
            background: TerminalRGB(hex: 0xffffff),
            cursorBackground: TerminalRGB(hex: 0x0064bc),
            cursorForeground: TerminalRGB(hex: 0xffffff),
            selectionBackground: TerminalRGB(hex: 0xfee2ae),
            selectionForeground: TerminalRGB(hex: 0x000000),
            palette: paletteHex.map(TerminalRGB.init(hex:))
        )
    }()
}
