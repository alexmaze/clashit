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
        context.coordinator.attach(scroll: scroll, textView: view)
        context.coordinator.colorVisible(view)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        view.isEditable = enabled
        if view.string != source {
            view.string = source
            context.coordinator.colorVisible(view)
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var source: Binding<String>
        private let keyPattern = try? NSRegularExpression(pattern: #"(?m)^\s*(?:-\s+)?[\p{L}0-9_.-]+(?=:\s|:$)"#)
        private let valuePattern = try? NSRegularExpression(
            pattern: #"(?<=[:,\[\s])(?:false|true|null|-?[0-9]+(?:\.[0-9]+)?)(?=$|[\s,\]#])"#)
        private var pending: Task<Void, Never>?
        nonisolated(unsafe) private var scrollObserver: NSObjectProtocol?
        private weak var textView: NSTextView?

        init(source: Binding<String>) { self.source = source }

        deinit {
            if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        }

        func detach() {
            pending?.cancel()
            pending = nil
            if let scrollObserver {
                NotificationCenter.default.removeObserver(scrollObserver)
                self.scrollObserver = nil
            }
        }

        func attach(scroll: NSScrollView, textView: NSTextView) {
            self.textView = textView
            scroll.contentView.postsBoundsChangedNotifications = true
            if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let view = self.textView else { return }
                    self.scheduleColor(view, delay: .milliseconds(32))
                }
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            source.wrappedValue = view.string
            scheduleColor(view, delay: .milliseconds(120))
        }

        private func scheduleColor(_ view: NSTextView, delay: Duration) {
            pending?.cancel()
            pending = Task { [weak self, weak view] in
                do { try await Task.sleep(for: delay) } catch { return }
                if let view { self?.colorVisible(view) }
            }
        }

        func colorVisible(_ view: NSTextView) {
            guard let layout = view.layoutManager, let container = view.textContainer else { return }
            let text = view.string as NSString
            let totalLength = text.length
            guard totalLength > 0 else { return }

            let range: NSRange
            if totalLength <= 40_000 {
                range = NSRange(location: 0, length: totalLength)
            } else {
                let visible = view.visibleRect
                let pad = max(600, visible.height)
                let expanded = visible.insetBy(dx: 0, dy: -pad)
                let glyphs = layout.glyphRange(forBoundingRect: expanded, in: container)
                let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                let bounded = NSIntersectionRange(chars, NSRange(location: 0, length: totalLength))
                let lines = text.lineRange(for: bounded)
                range = NSRange(location: lines.location, length: min(lines.length, 200_000))
            }

            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
            let raw = view.string
            if let keyPattern {
                for match in keyPattern.matches(in: raw, range: range) {
                    layout.addTemporaryAttribute(.foregroundColor, value: NSColor.systemBlue, forCharacterRange: match.range)
                }
            }
            if let valuePattern {
                for match in valuePattern.matches(in: raw, range: range) {
                    layout.addTemporaryAttribute(.foregroundColor, value: NSColor.systemPurple, forCharacterRange: match.range)
                }
            }
            // Apply comment coloring last with quote tracking so '#' inside quoted strings is untouched.
            var cursor = range.location
            let end = NSMaxRange(range)
            while cursor < end {
                let lineRange = text.lineRange(for: NSRange(location: cursor, length: 0))
                let sliceEnd = min(NSMaxRange(lineRange), end)
                if let commentStart = commentOffset(in: text, from: lineRange.location, to: sliceEnd) {
                    let commentRange = NSRange(location: commentStart, length: sliceEnd - commentStart)
                    layout.addTemporaryAttribute(
                        .foregroundColor, value: NSColor.secondaryLabelColor, forCharacterRange: commentRange)
                }
                cursor = NSMaxRange(lineRange)
            }
        }

        private func commentOffset(in text: NSString, from start: Int, to end: Int) -> Int? {
            var inSingle = false
            var inDouble = false
            var escaped = false
            var idx = start
            while idx < end {
                let ch = text.character(at: idx)
                if inDouble {
                    if escaped {
                        escaped = false
                    } else if ch == 0x5C {  // '\'
                        escaped = true
                    } else if ch == 0x22 {  // '"'
                        inDouble = false
                    }
                } else if inSingle {
                    if ch == 0x27 {  // '''
                        if idx + 1 < end && text.character(at: idx + 1) == 0x27 {
                            idx += 1
                        } else {
                            inSingle = false
                        }
                    }
                } else {
                    if ch == 0x22 {
                        inDouble = true
                    } else if ch == 0x27 {
                        inSingle = true
                    } else if ch == 0x23 {  // '#'
                        if idx == start { return idx }
                        let prev = text.character(at: idx - 1)
                        if prev == 0x20 || prev == 0x09 { return idx }
                    }
                }
                idx += 1
            }
            return nil
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let selected = textView.selectedRange()
            if selector == #selector(NSResponder.insertTab(_:)) {
                textView.insertText("  ", replacementRange: selected)
                return true
            }
            if selector == #selector(NSResponder.insertBacktab(_:)) {
                let string = textView.string as NSString
                let lineStart = string.lineRange(for: NSRange(location: selected.location, length: 0)).location
                var removable = 0
                while removable < 2 && lineStart + removable < string.length
                    && string.character(at: lineStart + removable) == 0x20
                {
                    removable += 1
                }
                if removable > 0 {
                    textView.insertText("", replacementRange: NSRange(location: lineStart, length: removable))
                }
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
