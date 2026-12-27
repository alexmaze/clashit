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
    static let sheet = pair(0xfdfdfe, 0x1c2028)
    static let label = pair(0x1e293d, 0xf0f3f9)
    static let sub = pair(0x52627a, 0xb7c2d4)
    static let quiet = pair(0x697991, 0x9faec5)
    static let line = pair(0x192f55, 0xdfedff).opacity(0.105)
    static let tone = pair(0x2d496a, 0xcddfff).opacity(0.05)
    @MainActor static var selected: Color { Theme.shared.accent.selection }
    @MainActor static var active: Color { Theme.shared.accent.ink }
    @MainActor static var blue: Color { Theme.shared.accent.ink }
    static let cyan = pair(0x188f8d, 0x57d7c1)
    static let green = pair(0x169973, 0x48d9ae)
    @MainActor static var down: Color { blue }
    @MainActor static var up: Color { Theme.shared.accent == .jade ? pair(0x315ec9, 0x85baff) : cyan }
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
        Image(systemName: icon).font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(Ink.blue)
            .frame(width: size, height: size)
            .background(Ink.blue.opacity(0.09), in: RoundedRectangle(cornerRadius: size * 0.28))
    }
}

struct Panel<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder var content: () -> Content
    var body: some View {
        content().frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background(Ink.tone.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Ink.line))
    }
}

struct StatusDot: View {
    let on: Bool
    var body: some View {
        let color = on ? Ink.green : .gray
        Circle().fill(color).frame(width: 7, height: 7)
            .background(Circle().fill(color.opacity(0.16)).padding(-3))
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
            Text(title).font(.system(size: 15, weight: .semibold))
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
            Text(title).foregroundStyle(.secondary).fixedSize()
            Spacer(minLength: 2)
            value().lineLimit(1).truncationMode(.middle)
        }.frame(minHeight: 24)
    }
}

struct PowerButton: View {
    let client: Client
    var body: some View {
        Button(action: client.toggle) {
            Label(client.running ? L10n.t("command.stop") : L10n.t("command.start"), systemImage: "power")
                .labelStyle(.titleAndIcon).fontWeight(.semibold).padding(.horizontal, 4)
        }
        .buttonStyle(.borderedProminent).tint(client.running ? Color.secondary : Ink.blue)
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
        .toggleStyle(.switch).controlSize(.small)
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
