import SwiftUI

enum EmptyStateKind: Equatable {
    case feature(String)
    case noMatches
    case failure

    var symbol: String {
        switch self {
        case .feature(let symbol): symbol
        case .noMatches: "magnifyingglass"
        case .failure: "exclamationmark.triangle"
        }
    }
}

/// Shared by full pages, table overlays and smaller sections inside sheets.
struct EmptyState<Actions: View>: View {
    let kind: EmptyStateKind
    let title: String
    let note: String?
    let compact: Bool
    let actions: Actions

    init(
        _ kind: EmptyStateKind, _ title: String, note: String? = nil, compact: Bool = false,
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.kind = kind
        self.title = title
        self.note = note
        self.compact = compact
        self.actions = actions()
    }

    private var icon: some View {
        Image(systemName: kind.symbol)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: compact ? 21 : kind == .noMatches ? 23 : 36, weight: .light))
            .foregroundStyle(Ink.sub)
            .accessibilityHidden(true)
    }

    var body: some View {
        VStack(spacing: compact ? 7 : 10) {
            if kind == .noMatches {
                if compact {
                    HStack(spacing: 8) {
                        icon.imageScale(.small)
                        Text(title)
                    }
                } else {
                    icon
                    Text(title).lineLimit(1).truncationMode(.middle)
                }
            } else {
                icon.padding(.bottom, compact ? 2 : 5)
                Text(title)
                    .font(compact ? InterfaceFont.sectionTitle : .system(size: 17, weight: .medium))
                    .foregroundStyle(Ink.label)
                if let note {
                    Text(note).lineSpacing(3).frame(maxWidth: 340)
                        .fixedSize(horizontal: false, vertical: true)
                }
                actions.buttonStyle(EmptyActionStyle())
                    .padding(.top, compact ? 4 : 8)
            }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(Ink.sub)
        .padding(compact ? 16 : 22)
        .frame(maxWidth: .infinity, maxHeight: compact ? nil : .infinity)
    }
}

private struct EmptyActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(InterfaceFont.body)
            .foregroundStyle(Ink.sheet)
            .padding(.horizontal, 13)
            .frame(minHeight: 29)
            .background(Ink.active, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.45)
    }
}
