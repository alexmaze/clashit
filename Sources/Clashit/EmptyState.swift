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
            .font(.system(size: compact ? 20 : 27, weight: .regular))
            .foregroundStyle(kind == .failure ? Color.orange : Ink.active)
            .frame(width: compact ? 36 : 58, height: compact ? 36 : 58)
            .background(Ink.active.opacity(0.08), in: Circle())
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
                    .font(compact ? InterfaceFont.sectionTitle : InterfaceFont.sheetTitle)
                    .foregroundStyle(Ink.label)
                if let note {
                    Text(note).lineSpacing(3).frame(maxWidth: 340)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            actions.buttonStyle(PrimaryActionStyle())
                .padding(.top, compact ? 4 : 8)
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(Ink.sub)
        .padding(compact ? 16 : 22)
        .frame(maxWidth: .infinity, maxHeight: compact ? nil : .infinity)
    }
}
