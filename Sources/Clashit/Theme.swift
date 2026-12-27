import ClashL10n
import SwiftUI

enum Accent: String, CaseIterable {
    case blue
    case jade
    case violet
    case amber
    case rose
    case graphite

    var title: String {
        switch self {
        case .blue: L10n.t("accent.blue")
        case .jade: L10n.t("accent.jade")
        case .violet: L10n.t("accent.violet")
        case .amber: L10n.t("accent.amber")
        case .rose: L10n.t("accent.rose")
        case .graphite: L10n.t("accent.graphite")
        }
    }

    init?(persisted raw: String) {
        if let direct = Self(rawValue: raw) {
            self = direct
            return
        }
        switch raw {
        case "霁蓝": self = .blue
        case "松绿": self = .jade
        case "鸢紫": self = .violet
        case "琥珀": self = .amber
        case "蔷薇": self = .rose
        case "石墨": self = .graphite
        default: return nil
        }
    }
    var colors: (light: Int, dark: Int, dayRail: Int, nightRail: Int, daySelection: Int, nightSelection: Int) {
        switch self {
        case .blue: (0x205fb9, 0x8bbdff, 0xe8eff9, 0x293546, 0xcbdff8, 0x345375)
        case .jade: (0x096b56, 0x65d7b4, 0xe6f2ef, 0x233834, 0xc3e8dc, 0x205647)
        case .violet: (0x7045c4, 0xbca1ff, 0xeeeaf8, 0x302c41, 0xddd1f8, 0x4d3a72)
        case .amber: (0x965009, 0xffb76a, 0xf8efe5, 0x39312c, 0xf7dcbc, 0x664527)
        case .rose: (0xad365c, 0xff99b9, 0xf8ecf1, 0x3c2b36, 0xf8cfe0, 0x6a364c)
        case .graphite: (0x47576d, 0xb8c7db, 0xedeff2, 0x2a3039, 0xd5dce6, 0x414e63)
        }
    }
    var ink: Color { Ink.pair(colors.light, colors.dark) }
    var sidebar: Color { Ink.pair(colors.dayRail, colors.nightRail) }
    var selection: Color { Ink.pair(colors.daySelection, colors.nightSelection) }
}

@MainActor @Observable final class Theme {
    static let shared = Theme()
    var accent = Accent(persisted: UserDefaults.standard.string(forKey: "accent") ?? "") ?? .blue {
        didSet { UserDefaults.standard.set(accent.rawValue, forKey: "accent") }
    }
}

struct ThemePicker: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let current = Theme.shared.accent
        VStack(alignment: .leading, spacing: 13) {
            ZStack(alignment: .leading) {
                current.sidebar
                LandscapeView(scene: .summit, night: scheme == .dark).opacity(0.86)
                PeakMark().frame(width: 153, height: 38).padding(.leading, 21)
            }.frame(height: 126).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            HStack {
                ForEach(Accent.allCases, id: \.self) { item in
                    Button {
                        Theme.shared.accent = item
                    } label: {
                        VStack(spacing: 7) {
                            Circle().fill(
                                LinearGradient(
                                    colors: [Color(rgb: item.colors.dark), Color(rgb: item.colors.light)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing)
                            )
                            .frame(width: 26, height: 26)
                            .overlay {
                                if current == item {
                                    Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(.white).shadow(radius: 1)
                                    Circle().strokeBorder(item.ink, lineWidth: 1.7).padding(-4)
                                }
                            }
                            Text(item.title).font(.caption).foregroundStyle(current == item ? item.ink : Ink.sub)
                        }.frame(maxWidth: .infinity).padding(.vertical, 5).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(item == current ? .isSelected : [])
                }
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
