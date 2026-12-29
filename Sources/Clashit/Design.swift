import ClashCore
import ClashL10n
import SwiftUI

// Use the property wrapper on CLT SDKs that don't ship the SwiftUI.State macro.
typealias LocalState<Value> = SwiftUI.State<Value>

extension Color {
    init(rgb: Int) {
        self.init(
            .sRGB, red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
            blue: Double(rgb & 255) / 255)
    }
}

enum InterfaceFont {
    static let windowTitle = Font.system(size: 15, weight: .medium)
    static let sectionTitle = Font.system(size: 14, weight: .medium)
    static let sheetTitle = Font.title2.weight(.medium)
    static let groupTitle = Font.body.weight(.medium)
    static let toolbar = Font.system(size: 12, weight: .regular)
    static let body = Font.body.weight(.regular)
}

enum Ink {
    static func pair(_ day: Int, _ night: Int) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? night : day
                return NSColor(
                    srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                    blue: CGFloat(value & 255) / 255, alpha: 1)
            })
    }
    @MainActor static var sheet: Color { Theme.shared.palette.surface.color }
    @MainActor static var rail: Color { Theme.shared.palette.rail.color }
    @MainActor static var label: Color { Theme.shared.palette.text.color }
    @MainActor static var sub: Color { Theme.shared.palette.secondary.color }
    @MainActor static var quiet: Color { Theme.shared.palette.muted.color }
    @MainActor static var line: Color { label.opacity(0.105) }
    @MainActor static var tone: Color { label.opacity(0.055) }
    @MainActor static var selected: Color { Theme.shared.palette.selected.color }
    @MainActor static var active: Color { Theme.shared.palette.accent.color }
    @MainActor static var blue: Color { active }
    static let green = pair(0x116c53, 0x79d4b6)
    @MainActor static var down: Color { active }
    @MainActor static var up: Color { Theme.shared.palette.upload.color }
}

enum Appearance: String, CaseIterable {
    case system
    case light
    case dark

    var title: String {
        switch self {
        case .system: L10n.t("appearance.system")
        case .light: L10n.t("appearance.light")
        case .dark: L10n.t("appearance.dark")
        }
    }

    init?(persisted raw: String) {
        if let direct = Self(rawValue: raw) {
            self = direct
            return
        }
        switch raw {
        case "跟随系统": self = .system
        case "浅色": self = .light
        case "深色": self = .dark
        default: return nil
        }
    }

    var scheme: ColorScheme? {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: nil
        }
    }
    var nsAppearance: NSAppearance? {
        switch self {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .system: nil
        }
    }
}

func amount(_ value: Double) -> (String, String) {
    let v = max(0, value)
    let i = min(4, Int(log2(max(v, 1)) / 10))
    let n = v / pow(1024, Double(i))
    return (String(format: i == 0 || n >= 100 ? "%.0f" : "%.1f", n), ["B", "KB", "MB", "GB", "TB"][i])
}
func bytes<T: BinaryInteger>(_ value: T) -> String {
    let (n, u) = amount(Double(value))
    return "\(n) \(u)"
}
func rate(_ value: Double) -> String {
    let (n, u) = amount(value)
    return "\(n) \(u)/s"
}

struct Symbol: View {
    let icon: String
    var size: CGFloat = 24
    init(_ icon: String, _ size: CGFloat = 24) {
        self.icon = icon
        self.size = size
    }
    var body: some View {
        Image(systemName: icon).font(.system(size: size * 0.55, weight: .regular))
            .foregroundStyle(Ink.sub)
            .frame(width: size, height: size)

    }
}

struct Panel<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder var content: () -> Content
    var body: some View {
        content().frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background(Ink.tone.opacity(0.62), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct StatusDot: View {
    let on: Bool
    var body: some View {
        let color = on ? Ink.green : .gray
        Circle().fill(color).frame(width: 7, height: 7)

            .padding(3)
            .accessibilityHidden(true)
    }
}

struct SectionTitle<Trailing: View>: View {
    let title: String
    let icon: String
    @ViewBuilder var trailing: () -> Trailing
    init(_ title: String, _ icon: String, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.icon = icon
        self.trailing = trailing
    }
    var body: some View {
        HStack(spacing: 9) {
            Symbol(icon, 25)
            Text(title).font(InterfaceFont.sectionTitle)
            Spacer(minLength: 2)
            trailing()
        }
    }
}

struct PairRow<Value: View>: View {
    let title: String
    @ViewBuilder var value: () -> Value
    init(_ title: String, @ViewBuilder value: @escaping () -> Value) {
        self.title = title
        self.value = value
    }
    var body: some View {
        HStack(spacing: 12) {
            Text(title).foregroundStyle(Ink.sub).fixedSize()
            Spacer(minLength: 2)
            value().lineLimit(1).truncationMode(.middle)
        }.font(InterfaceFont.body).frame(minHeight: 24)
    }
}

struct PowerButton: View {
    let client: Client
    var body: some View {
        Button(action: client.toggle) {
            Label(client.running ? L10n.t("command.stop") : L10n.t("command.start"), systemImage: "power")
                .labelStyle(.titleAndIcon).font(InterfaceFont.body).padding(.horizontal, 4)
        }
        .disabled(client.busy || !client.canSave)
        .help(client.running ? L10n.t("command.stopCoreShortcutHelp") : L10n.t("command.startCoreShortcutHelp"))
    }
}

struct ProxySwitch: View {
    let client: Client
    var body: some View {
        Toggle(
            L10n.t("menubar.systemProxy"),
            isOn: Binding(get: { client.proxyEnabled }, set: { _ in client.toggleProxy() })
        )
        .toggleStyle(CompactSwitchStyle())
        .disabled(client.tunnel.active || client.busy || (!client.running && !client.proxyEnabled))
        .help(client.running ? L10n.t("menubar.systemProxyHelp") : L10n.t("menubar.systemProxyDisabledHelp"))
    }
}

struct AddMenu: View {
    let client: Client
    var body: some View {
        Menu {
            Button(L10n.t("addMenu.subscription"), systemImage: "link") { client.showSubscription = true }
            Button(L10n.t("addMenu.importYAML"), systemImage: "folder") { client.chooseFile() }
            Button(L10n.t("addMenu.newProfile"), systemImage: "square.and.pencil") {
                client.composer = Profile(name: L10n.t("profile.newDefaultName"), yaml: Profile.example)
            }
        } label: {
            Label(L10n.t("addMenu.label"), systemImage: "plus").labelStyle(.titleAndIcon)
        }
        .disabled(client.busy || !client.canSave).fixedSize()
    }
}

struct LightButtonStyle: ButtonStyle {
    var selected = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        configuration.label.padding(.horizontal, 4).frame(minWidth: 28, minHeight: 28)
            .contentShape(Rectangle()).modifier(ToolHighlight(selected: selected, pressed: configuration.isPressed))
            .opacity(enabled ? 1 : 0.48)
    }
}

private struct ToolHighlight: ViewModifier {
    let selected: Bool
    let pressed: Bool
    @LocalState private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    func body(content: Content) -> some View {
        content
            .softSelection(selected, hovered: hovered && enabled, pressed: pressed)
            .overlay {
                if focused {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Ink.active, lineWidth: 1.5)
                }
            }
            .animation(reduced ? nil : .easeOut(duration: 0.12), value: hovered)
            .onHover { hovered = $0 }
    }
}

extension View {
    // Apply once, after sizing, so selection and pointer feedback share a single silhouette.
    @MainActor func softSelection(
        _ selected: Bool, hovered: Bool = false, pressed: Bool = false,
        radius: CGFloat = 6, idle: Color = .clear
    ) -> some View {
        background {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(selected || pressed ? Ink.selected : hovered ? Ink.tone : idle)
                .shadow(color: .black.opacity(selected && !pressed ? 0.085 : 0), radius: 2, y: 1)
        }
    }

    @MainActor func themedSheet() -> some View {
        background(Ink.sheet).foregroundStyle(Ink.label).tint(Ink.active)
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Ink.line).frame(height: 0.5) }
}

struct ChoiceMenu<Content: View>: View {
    let title: String
    var swatch: Color?
    @ViewBuilder var content: () -> Content
    var body: some View {
        Menu {
            content()
        } label: {
            HStack(spacing: 8) {
                if let swatch { Circle().fill(swatch).frame(width: 12, height: 12) }
                Text(title).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 10)).foregroundStyle(Ink.quiet)
            }.frame(minHeight: 28).contentShape(Rectangle())
        }.menuStyle(.button).buttonStyle(LightButtonStyle()).menuIndicator(.hidden).help(title)
    }
}

struct CompactSwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    func makeBody(configuration: ToggleStyleConfiguration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 10) {
                configuration.label
                Capsule().fill(configuration.isOn ? Ink.active : Ink.label.opacity(0.23))
                    .frame(width: 31, height: 18)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).frame(width: 14, height: 14)
                            .shadow(color: .black.opacity(0.18), radius: 1, y: 1).padding(2)
                    }
                    .animation(reduced ? nil : .easeOut(duration: 0.12), value: configuration.isOn)
            }.frame(minHeight: 28).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityRepresentation { Toggle(configuration).toggleStyle(.switch) }
    }
}

struct FieldSurface: ViewModifier {
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        content.textFieldStyle(.plain).focused($focused)
            .padding(.horizontal, 9).frame(minHeight: 28)
            .background(Ink.tone, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                if focused { RoundedRectangle(cornerRadius: 6).strokeBorder(Ink.active, lineWidth: 1.5) }
            }
    }
}
