import ClashL10n
import SwiftUI

struct Shades: Equatable {
    let light: Int
    let dark: Int
    init(_ light: Int, _ dark: Int) {
        self.light = light
        self.dark = dark
    }
    var color: Color { Ink.pair(light, dark) }

    // Derive opaque surfaces from the theme.
    func mixed(with other: Shades, light day: Double, dark night: Double) -> Shades {
        func mix(_ base: Int, _ tint: Int, _ fraction: Double) -> Int {
            var value = 0
            for shift in [16, 8, 0] {
                let a = Double((base >> shift) & 255)
                let b = Double((tint >> shift) & 255)
                value |= Int((a + (b - a) * fraction).rounded()) << shift
            }
            return value
        }
        return Shades(mix(light, other.light, day), mix(dark, other.dark, night))
    }
}

struct Palette {
    let surface: Shades
    let text: Shades
    let accent: Shades
    let upload: Shades
    let mutedLight: Double

    var rail: Shades { surface.mixed(with: text, light: 0.05, dark: 0.055) }
    var selected: Shades { surface.mixed(with: text, light: 0.11, dark: 0.12) }
    var secondary: Shades { surface.mixed(with: text, light: max(0.82, mutedLight + 0.06), dark: 0.84) }
    var muted: Shades { surface.mixed(with: text, light: mutedLight, dark: 0.73) }
}

enum ColorTheme: String, CaseIterable {
    case standard, catppuccin, dracula, everforest, gruvbox, monokai, nord, oneDark, tokyo, solarized, vesper
    var title: String {
        switch self {
        case .standard: L10n.t("theme.standard")
        case .catppuccin: "Catppuccin"
        case .dracula: "Dracula"
        case .everforest: "Everforest"
        case .gruvbox: "Gruvbox Material"
        case .monokai: "Monokai"
        case .nord: "Nord"
        case .oneDark: "One Dark Pro"
        case .tokyo: "Tokyo Night"
        case .solarized: "Solarized"
        case .vesper: "Vesper"
        }
    }
    var palette: Palette {
        switch self {
        case .standard:
            Palette(
                surface: Shades(0xf8f9fc, 0x282a35), text: Shades(0x222633, 0xf2f2f7),
                accent: Shades(0x5264c7, 0xa8b4ff), upload: Shades(0x127366, 0x72cabc), mutedLight: 0.71)
        case .catppuccin:
            Palette(
                surface: Shades(0xeff1f5, 0x1e1e2e), text: Shades(0x4c4f69, 0xcdd6f4),
                accent: Shades(0x8839ef, 0xcba6f7), upload: Shades(0x08756a, 0x94e2d5), mutedLight: 0.86)
        case .dracula:
            Palette(
                surface: Shades(0xf7f4fb, 0x282a36), text: Shades(0x343044, 0xf8f8f2),
                accent: Shades(0x8251b9, 0xbd93f9), upload: Shades(0x14754b, 0x75dbad), mutedLight: 0.73)
        case .everforest:
            Palette(
                surface: Shades(0xf5f5e9, 0x2b3336), text: Shades(0x424e45, 0xe6dfcb),
                accent: Shades(0x587536, 0xa7c080), upload: Shades(0x355e91, 0x8eb9dc), mutedLight: 0.83)
        case .gruvbox:
            Palette(
                surface: Shades(0xfbf1d7, 0x32302f), text: Shades(0x4e4134, 0xe2d3ab),
                accent: Shades(0xab511a, 0xe8a05e), upload: Shades(0x32695f, 0x89bca4), mutedLight: 0.8)
        case .monokai:
            Palette(
                surface: Shades(0xfaf9f3, 0x272822), text: Shades(0x383932, 0xf8f8f2),
                accent: Shades(0xb12062, 0xff6a9e), upload: Shades(0x476a13, 0xa6e22e), mutedLight: 0.75)
        case .nord:
            Palette(
                surface: Shades(0xeceff4, 0x2e3440), text: Shades(0x2e3440, 0xeceff4),
                accent: Shades(0x2c6a86, 0x88c0d0), upload: Shades(0x695193, 0xbda1d2), mutedLight: 0.74)
        case .oneDark:
            Palette(
                surface: Shades(0xfafafa, 0x282c34), text: Shades(0x383a42, 0xd6dce6),
                accent: Shades(0x2069b3, 0x61afef), upload: Shades(0x377143, 0x98c379), mutedLight: 0.75)
        case .tokyo:
            Palette(
                surface: Shades(0xe9ebf5, 0x1a1b26), text: Shades(0x343b58, 0xc0caf5),
                accent: Shades(0x425ac5, 0x7aa2f7), upload: Shades(0x006e61, 0x73daca), mutedLight: 0.78)
        case .solarized:
            Palette(
                surface: Shades(0xfdf6e3, 0x002b36), text: Shades(0x455c63, 0xb1c5c4),
                accent: Shades(0x087876, 0x48bdb4), upload: Shades(0x504ea3, 0xb4a7ff), mutedLight: 0.89)
        case .vesper:
            Palette(
                surface: Shades(0xf8f6f3, 0x161616), text: Shades(0x30302f, 0xe3e1de),
                accent: Shades(0x9c571e, 0xffc799), upload: Shades(0x22665e, 0x99d4ca), mutedLight: 0.72)
        }
    }
}

@MainActor @Observable final class Theme {
    static let shared = Theme()
    private let defaults: UserDefaults
    var choice: ColorTheme {
        didSet { defaults.set(choice.rawValue, forKey: "colorTheme") }
    }
    var palette: Palette { choice.palette }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        choice = ColorTheme(rawValue: defaults.string(forKey: "colorTheme") ?? "") ?? .standard
    }
}

struct ThemePicker: View {
    var body: some View {
        @Bindable var theme = Theme.shared
        PairRow(L10n.t("theme.name")) {
            ChoiceMenu(title: theme.choice.title, swatch: Ink.active) {
                Picker(L10n.t("theme.name"), selection: $theme.choice) {
                    ForEach(ColorTheme.allCases, id: \.self) { item in Text(item.title).tag(item) }
                }.pickerStyle(.inline)
            }
        }
    }
}

struct PeakMark: View {
    var body: some View {
        let ink = Ink.active
        Canvas { context, size in
            let scale = min(size.width / 304, size.height / 72)
            context.translateBy(x: (size.width - 304 * scale) / 2, y: (size.height - 72 * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            context.fill(Self.letters, with: .color(Ink.label), style: FillStyle(eoFill: true))
            context.fill(Self.summit, with: .color(ink))
        }.accessibilityElement(children: .ignore).accessibilityLabel("Clashit")
    }

    private static let letters = Path { p in
        p.move(to: .init(x: 64.5, y: 16.6))
        p.addLine(to: .init(x: 54, y: 23.1))
        p.addCurve(to: .init(x: 36.2, y: 13.9), control1: .init(x: 50.1, y: 17), control2: .init(x: 44.5, y: 13.9))
        p.addCurve(
            to: .init(x: 13.7, y: 36.3), control1: .init(x: 22.8, y: 13.9), control2: .init(x: 13.7, y: 23.5))
        p.addCurve(to: .init(x: 36.2, y: 58.6), control1: .init(x: 13.7, y: 49.1), control2: .init(x: 23, y: 58.6))
        p.addCurve(to: .init(x: 54.3, y: 49), control1: .init(x: 44.6, y: 58.6), control2: .init(x: 50.5, y: 55.1))
        p.addLine(to: .init(x: 65, y: 55.3))
        p.addCurve(to: .init(x: 35.9, y: 70.9), control1: .init(x: 59, y: 65.3), control2: .init(x: 48.4, y: 70.9))
        p.addCurve(to: .init(x: 0.7, y: 36.3), control1: .init(x: 16.1, y: 70.9), control2: .init(x: 0.7, y: 56.1))
        p.addCurve(to: .init(x: 35.9, y: 1.7), control1: .init(x: 0.7, y: 16.5), control2: .init(x: 15.9, y: 1.7))
        p.addCurve(to: .init(x: 64.5, y: 16.6), control1: .init(x: 48.3, y: 1.7), control2: .init(x: 59, y: 7.4))
        p.closeSubpath()
        p.move(to: .init(x: 72, y: 5))
        p.addLine(to: .init(x: 84, y: 0))
        p.addLine(to: .init(x: 84, y: 69.5))
        p.addLine(to: .init(x: 72, y: 69.5))
        p.closeSubpath()
        p.move(to: .init(x: 131.7, y: 20))
        p.addLine(to: .init(x: 143.5, y: 20))
        p.addLine(to: .init(x: 143.5, y: 69.5))
        p.addLine(to: .init(x: 131.7, y: 69.5))
        p.addLine(to: .init(x: 131.7, y: 63.1))
        p.addCurve(
            to: .init(x: 115, y: 70.9), control1: .init(x: 128.1, y: 67.9), control2: .init(x: 122.5, y: 70.9))
        p.addCurve(to: .init(x: 91.2, y: 44.8), control1: .init(x: 101.8, y: 70.9), control2: .init(x: 91.2, y: 60))
        p.addCurve(
            to: .init(x: 115, y: 18.6), control1: .init(x: 91.2, y: 29.6), control2: .init(x: 101.8, y: 18.6))
        p.addCurve(
            to: .init(x: 131.7, y: 26.3), control1: .init(x: 122.4, y: 18.6), control2: .init(x: 128.2, y: 21.5))
        p.closeSubpath()
        p.move(to: .init(x: 117.5, y: 59.9))
        p.addCurve(to: .init(x: 132, y: 44.8), control1: .init(x: 126, y: 59.9), control2: .init(x: 132, y: 53.5))
        p.addCurve(to: .init(x: 117.5, y: 29.6), control1: .init(x: 132, y: 36), control2: .init(x: 126, y: 29.6))
        p.addCurve(
            to: .init(x: 103.1, y: 44.8), control1: .init(x: 109, y: 29.6), control2: .init(x: 103.1, y: 36.1))
        p.addCurve(
            to: .init(x: 117.5, y: 59.9), control1: .init(x: 103.1, y: 53.5), control2: .init(x: 109, y: 59.9))
        p.closeSubpath()
        p.move(to: .init(x: 189.2, y: 30.5))
        p.addLine(to: .init(x: 179.5, y: 35.5))
        p.addQuadCurve(to: .init(x: 169.6, y: 28.4), control: .init(x: 176.9, y: 28.4))
        p.addCurve(
            to: .init(x: 162.9, y: 33.3), control1: .init(x: 165.5, y: 28.4), control2: .init(x: 162.9, y: 30.3))
        p.addCurve(
            to: .init(x: 190.5, y: 55), control1: .init(x: 162.9, y: 41.4), control2: .init(x: 190.5, y: 36.6))
        p.addCurve(
            to: .init(x: 170.5, y: 70.9), control1: .init(x: 190.5, y: 64.7), control2: .init(x: 182.9, y: 70.9))
        p.addCurve(to: .init(x: 149.4, y: 58), control1: .init(x: 160, y: 70.9), control2: .init(x: 152.6, y: 66.3))
        p.addLine(to: .init(x: 159.4, y: 52.9))
        p.addQuadCurve(to: .init(x: 170.8, y: 61), control: .init(x: 162.1, y: 61))
        p.addCurve(
            to: .init(x: 178.9, y: 55.8), control1: .init(x: 175.5, y: 61), control2: .init(x: 178.9, y: 59.3))
        p.addCurve(
            to: .init(x: 151.4, y: 34.2), control1: .init(x: 178.9, y: 47.3), control2: .init(x: 151.4, y: 52.6))
        p.addCurve(
            to: .init(x: 169.9, y: 18.6), control1: .init(x: 151.4, y: 25), control2: .init(x: 159.2, y: 18.6))
        p.addCurve(
            to: .init(x: 189.2, y: 30.5), control1: .init(x: 179.6, y: 18.6), control2: .init(x: 186.2, y: 23.4))
        p.closeSubpath()
        p.move(to: .init(x: 197, y: 5))
        p.addLine(to: .init(x: 209, y: 0))
        p.addLine(to: .init(x: 209, y: 25.9))
        p.addCurve(
            to: .init(x: 224.2, y: 18.6), control1: .init(x: 212.3, y: 21.6), control2: .init(x: 217.2, y: 18.6))
        p.addCurve(
            to: .init(x: 242.5, y: 38.7), control1: .init(x: 235.6, y: 18.6), control2: .init(x: 242.5, y: 26))
        p.addLine(to: .init(x: 242.5, y: 69.5))
        p.addLine(to: .init(x: 230.5, y: 69.5))
        p.addLine(to: .init(x: 230.5, y: 40.4))
        p.addQuadCurve(to: .init(x: 220.6, y: 29.6), control: .init(x: 230.5, y: 29.6))
        p.addCurve(to: .init(x: 209, y: 43), control1: .init(x: 213.5, y: 29.6), control2: .init(x: 209, y: 34.5))
        p.addLine(to: .init(x: 209, y: 69.5))
        p.addLine(to: .init(x: 197, y: 69.5))
        p.closeSubpath()
        p.move(to: .init(x: 252, y: 20))
        p.addLine(to: .init(x: 264, y: 20))
        p.addLine(to: .init(x: 264, y: 69.5))
        p.addLine(to: .init(x: 252, y: 69.5))
        p.closeSubpath()
        p.move(to: .init(x: 277.5, y: 9.8))
        p.addLine(to: .init(x: 289.5, y: 4.8))
        p.addLine(to: .init(x: 289.5, y: 20))
        p.addLine(to: .init(x: 303, y: 20))
        p.addLine(to: .init(x: 303, y: 30.8))
        p.addLine(to: .init(x: 289.5, y: 30.8))
        p.addLine(to: .init(x: 289.5, y: 51.7))
        p.addQuadCurve(to: .init(x: 297.4, y: 59), control: .init(x: 289.5, y: 59))
        p.addLine(to: .init(x: 303, y: 59))
        p.addLine(to: .init(x: 303, y: 69.3))
        p.addQuadCurve(to: .init(x: 294.6, y: 70.1), control: .init(x: 298.7, y: 70.1))
        p.addQuadCurve(to: .init(x: 277.5, y: 53), control: .init(x: 277.5, y: 70.1))
        p.addLine(to: .init(x: 277.5, y: 30.8))
        p.addLine(to: .init(x: 270, y: 30.8))
        p.addLine(to: .init(x: 270, y: 20))
        p.addLine(to: .init(x: 277.5, y: 20))
        p.closeSubpath()
    }
    private static let summit = Path { p in
        p.move(to: .init(x: 251.7, y: 13.1))
        p.addQuadCurve(to: .init(x: 250.1, y: 10.4), control: .init(x: 248.6, y: 13.1))
        p.addLine(to: .init(x: 255.5, y: 1.9))
        p.addQuadCurve(to: .init(x: 260.5, y: 1.9), control: .init(x: 258, y: -1.6))
        p.addLine(to: .init(x: 265.9, y: 10.4))
        p.addQuadCurve(to: .init(x: 264.3, y: 13.1), control: .init(x: 267.5, y: 13.1))
        p.closeSubpath()
    }
}
