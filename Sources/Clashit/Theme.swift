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
    // Chart strokes and switch tracks can be more vivid than small text.
    let downloadStroke: Shades
    let uploadStroke: Shades
    let mutedLight: Double

    var rail: Shades { surface.mixed(with: text, light: 0.046, dark: 0.045) }
    var raised: Shades { surface.mixed(with: text, light: 0.012, dark: 0.06) }
    var selected: Shades {
        let elevated = surface.mixed(with: text, light: 0, dark: 0.105)
        return Shades(0xffffff, elevated.dark)
    }
    var secondary: Shades { surface.mixed(with: text, light: max(0.80, mutedLight + 0.06), dark: 0.79) }
    var muted: Shades { surface.mixed(with: text, light: mutedLight, dark: 0.66) }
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
    private static let iconBlue = Shades(IconArtwork.deepBlue, IconArtwork.brightBlue)

    var palette: Palette {
        switch self {
        case .standard:
            Palette(
                surface: Shades(0xfcfcfe, 0x282a36), text: Shades(0x24252e, 0xf8f8f3),
                accent: Self.iconBlue, upload: Shades(0xc81c65, 0xff91b6),
                downloadStroke: Self.iconBlue, uploadStroke: Shades(0xff3984, 0xff80ac),
                mutedLight: 0.71)
        case .catppuccin:
            Palette(
                surface: Shades(0xf6f4ff, 0x211e33), text: Shades(0x423858, 0xe6defe),
                accent: Shades(0x7831de, 0xcda4ff), upload: Shades(0x006d78, 0x5de5da),
                downloadStroke: Shades(0x893bff, 0xc790ff), uploadStroke: Shades(0x029d9f, 0x4de6d5),
                mutedLight: 0.80)
        case .dracula:
            Palette(
                surface: Shades(0xfcf7ff, 0x282a36), text: Shades(0x362c46, 0xf8f8f2),
                accent: Shades(0xb3238b, 0xff86d6), upload: Shades(0x007448, 0x57f796),
                downloadStroke: Shades(0xe535ae, 0xff79cb), uploadStroke: Shades(0x00a467, 0x50fa7b),
                mutedLight: 0.74)
        case .everforest:
            Palette(
                surface: Shades(0xf6faed, 0x26342f), text: Shades(0x303f39, 0xe5f6dc),
                accent: Shades(0x277440, 0x9ae684), upload: Shades(0xa34306, 0xffbd74),
                downloadStroke: Shades(0x37a34d, 0x90e670), uploadStroke: Shades(0xd47620, 0xffb668),
                mutedLight: 0.78)
        case .gruvbox:
            Palette(
                surface: Shades(0xfff6df, 0x322c28), text: Shades(0x493620, 0xfff0cc),
                accent: Shades(0xb33c0b, 0xff974d), upload: Shades(0x216d61, 0x71e2b7),
                downloadStroke: Shades(0xf35c1a, 0xff8534), uploadStroke: Shades(0x00a080, 0x60dfab),
                mutedLight: 0.77)
        case .monokai:
            Palette(
                surface: Shades(0xfffaf4, 0x272823), text: Shades(0x32302e, 0xfaf9ee),
                accent: Shades(0xcb0751, 0xff73a1), upload: Shades(0x406f00, 0xb8ef55),
                downloadStroke: Shades(0xff1463, 0xff568b), uploadStroke: Shades(0x699f12, 0xb3f33b),
                mutedLight: 0.74)
        case .nord:
            Palette(
                surface: Shades(0xf1f7fc, 0x293445), text: Shades(0x283849, 0xecf5ff),
                accent: Shades(0x006a94, 0x6fddff), upload: Shades(0x7742ba, 0xc6a4ff),
                downloadStroke: Shades(0x0096cf, 0x60d8ff), uploadStroke: Shades(0x9954f9, 0xc099ff),
                mutedLight: 0.74)
        case .oneDark:
            Palette(
                surface: Shades(0xf9fbfe, 0x242a35), text: Shades(0x303644, 0xe5edff),
                accent: Shades(0x0061ca, 0x6db4ff), upload: Shades(0xa03a0b, 0xffb377),
                downloadStroke: Shades(0x077aff, 0x59acff), uploadStroke: Shades(0xe86d2b, 0xffa764),
                mutedLight: 0.74)
        case .tokyo:
            Palette(
                surface: Shades(0xf2f3ff, 0x1a1b2b), text: Shades(0x323652, 0xd9dfff),
                accent: Shades(0x5044db, 0x9b9aff), upload: Shades(0x007265, 0x44edd0),
                downloadStroke: Shades(0x6652ff, 0x928bff), uploadStroke: Shades(0x009e85, 0x3df0cc),
                mutedLight: 0.76)
        case .solarized:
            Palette(
                surface: Shades(0xfdf7e8, 0x002b36), text: Shades(0x3c5055, 0xd2e7e6),
                accent: Shades(0x007572, 0x43ded8), upload: Shades(0xb03552, 0xff92a1),
                downloadStroke: Shades(0x009f97, 0x39dfd6), uploadStroke: Shades(0xf54c70, 0xff8599),
                mutedLight: 0.84)
        case .vesper:
            Palette(
                surface: Shades(0xfcf9f4, 0x1b1919), text: Shades(0x322f2e, 0xf5f1ef),
                accent: Shades(0x9c5000, 0xffc477), upload: Shades(0x00735c, 0x69efd1),
                downloadStroke: Shades(0xca7f1b, 0xffbb5f), uploadStroke: Shades(0x00a283, 0x5df4cf),
                mutedLight: 0.73)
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

struct AppearanceOption: View {
    let mode: Appearance
    let selected: Bool
    let action: () -> Void
    @LocalState private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                thumbnail(dark: mode == .dark)
                    .overlay {
                        if mode == .system {
                            thumbnail(dark: true).mask {
                                HStack(spacing: 0) {
                                    Color.clear
                                    Color.black
                                }
                            }
                        }
                    }
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(Ink.line, lineWidth: 1) }
                    .padding(3)
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(selected ? Ink.active : hovered ? Ink.quiet : .clear, lineWidth: 2)
                    }
                Text(mode.title).font(.callout.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Ink.label : Ink.sub)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }
            .accessibilityLabel(mode.title).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func thumbnail(dark: Bool) -> some View {
        let palette = Theme.shared.palette
        func color(_ pair: Shades) -> Color { Color(rgb: dark ? pair.dark : pair.light) }
        let accent = color(palette.downloadStroke)
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 3) {
                    ForEach(0..<3) { _ in Circle().frame(width: 4, height: 4) }
                }.foregroundStyle(color(palette.muted))
                Spacer()
                Capsule().fill(accent).frame(height: 5)
                Capsule().fill(color(palette.muted).opacity(0.42)).frame(height: 4)
                Capsule().fill(color(palette.muted).opacity(0.42)).frame(width: 16, height: 4)
            }.frame(width: 26).padding(.vertical, 6)
            VStack(alignment: .leading, spacing: 6) {
                Capsule().fill(color(palette.text)).frame(width: 25, height: 5)
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach([10, 18, 12, 23, 8, 14, 20, 16], id: \.self) { height in
                        RoundedRectangle(cornerRadius: 2).fill(height > 16 ? color(palette.uploadStroke) : accent)
                            .frame(
                                minWidth: 3, idealWidth: 7, maxWidth: .infinity
                            ).frame(height: CGFloat(height))
                    }
                }
            }.padding(9).background(color(palette.surface), in: RoundedRectangle(cornerRadius: 5))
        }.padding(7).frame(height: 66).background(color(palette.rail))
            .accessibilityHidden(true)
    }
}

struct ThemePicker: View {
    @LocalState private var hovered: ColorTheme?
    var body: some View {
        let theme = Theme.shared
        VStack(spacing: 10) {
            HStack {
                Text(L10n.t("theme.name")).font(InterfaceFont.groupTitle)
                Spacer()
                Text((hovered ?? theme.choice).title).foregroundStyle(Ink.sub)
            }
            HStack(spacing: 4) {
                ForEach(ColorTheme.allCases, id: \.self) { item in
                    let chosen = item == theme.choice
                    let accent = item.palette.accent.color
                    Button {
                        theme.choice = item
                    } label: {
                        Circle().fill(
                            LinearGradient(
                                colors: [
                                    item.palette.downloadStroke.color, accent, item.palette.uploadStroke.color,
                                ],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            )
                        )
                        .overlay {
                            Circle().strokeBorder(.white.opacity(0.32), lineWidth: 0.75)
                        }
                        .shadow(color: accent.opacity(0.21), radius: 2, y: 1)
                        .frame(width: 28, height: 28)
                        .overlay {
                            if chosen {
                                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(item.palette.surface.color)
                            }
                        }
                        .padding(3).overlay {
                            Circle().strokeBorder(
                                chosen ? accent : hovered == item ? Ink.quiet : .clear,
                                lineWidth: chosen ? 2 : 1)
                        }
                        .frame(maxWidth: .infinity).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .onHover { over in
                            if over { hovered = item } else if hovered == item { hovered = nil }
                        }
                        .help(item.title).accessibilityLabel(item.title)
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
        }.padding(.vertical, 5)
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
