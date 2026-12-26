import SwiftUI

/// Plain text editing is intentional. AppKit's rich text and quote substitution
/// would otherwise change proxy passwords and YAML punctuation.
struct YAMLSource: NSViewRepresentable {
    @Binding var source: String
    @Environment(\.isEnabled) private var enabled

    func makeCoordinator() -> Coordinator { Coordinator(source: $source) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isRichText = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.allowsUndo = true
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.isAutomaticTextCompletionEnabled = false
        view.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textContainerInset = NSSize(width: 7, height: 8)
        view.string = source
        view.delegate = context.coordinator
        context.coordinator.color(view)
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        view.isEditable = enabled
        if view.string != source {
            view.string = source
            context.coordinator.color(view)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var source: Binding<String>
        private let patterns: [(NSRegularExpression, NSColor)] = [
            (#"(?m)^\s*(?:-\s+)?[\p{L}0-9_-]+(?=:\s|:$)"#, NSColor.systemBlue),
            (#"\b(?:false|true|null|[0-9]+)\b"#, NSColor.systemPurple),
            (#"(?m)(?:^|\s)#.*$"#, NSColor.secondaryLabelColor),
        ].compactMap { pattern, color in
            guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
            return (expression, color)
        }
        private var pending: Task<Void, Never>?
        init(source: Binding<String>) { self.source = source }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            source.wrappedValue = view.string
            pending?.cancel()
            pending = Task { [weak self, weak view] in
                do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
                if let view { self?.color(view) }
            }
        }
        func color(_ view: NSTextView) {
            guard let layout = view.layoutManager else { return }
            let text = view.string
            let whole = NSRange(location: 0, length: text.utf16.count)
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
            guard whole.length < 180_000 else { return }
            for (expression, color) in patterns {
                for match in expression.matches(in: text, range: whole) {
                    layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: match.range)
                }
            }
        }
        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let selected = textView.selectedRange()
            if selector == #selector(NSResponder.insertTab(_:)) {
                textView.insertText("  ", replacementRange: selected)
                return true
            }
            if selector == #selector(NSResponder.insertNewline(_:)) {
                let string = textView.string as NSString
                let start = string.lineRange(for: NSRange(location: selected.location, length: 0)).location
                let prefix = string.substring(with: NSRange(location: start, length: selected.location - start))
                let inset = String(prefix.prefix(while: { $0 == " " }))
                let extra = prefix.trimmingCharacters(in: .whitespaces).hasSuffix(":") ? "  " : ""
                textView.insertText("\n" + inset + extra, replacementRange: selected)
                return true
            }
            return false
        }
    }
}
