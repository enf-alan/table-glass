import AppKit
import SwiftUI

/// The editor of a query tab: plain text in a fixed-width font, with SQL coloured.
struct SQLTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange
    let style: AppStyle
    let backslashEscapes: Bool
    /// Counts up when the text was set from outside; the selection is then taken from the binding.
    var revision = 0

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.delegate = context.coordinator
        view.isRichText = false
        view.allowsUndo = true
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.drawsBackground = false
        view.font = Self.font
        view.textContainerInset = NSSize(width: 8, height: 8)
        // SQL is typed as it is: no curly quotes, no long dashes, no corrections.
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.smartInsertDeleteEnabled = false
        view.setAccessibilityIdentifier("query.editor")
        view.string = text
        context.coordinator.view = view
        context.coordinator.colour()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        let styleChanged = coordinator.parent.style.id != style.id
        let placed = coordinator.parent.revision != revision
        coordinator.parent = self
        guard let view = coordinator.view else { return }
        if view.string != text {
            view.string = text
            coordinator.colour()
        } else if styleChanged {
            coordinator.colour()
        }
        if placed {
            let length = (view.string as NSString).length
            let location = min(selection.location, length)
            view.setSelectedRange(NSRange(location: location, length: min(selection.length, length - location)))
            view.scrollRangeToVisible(view.selectedRange())
        }
        view.insertionPointColor = NSColor(style.foreground.color)
        view.selectedTextAttributes = [.backgroundColor: NSColor(style.accent.color).withAlphaComponent(0.30)]
    }

    static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SQLTextView
        weak var view: NSTextView?

        init(_ parent: SQLTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let view else { return }
            parent.text = view.string
            colour()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view else { return }
            let range = view.selectedRange()
            if range != parent.selection { parent.selection = range }
        }

        /// Colours keywords, strings, numbers and comments. Only colours change, so undo and the caret stay as they are.
        func colour() {
            guard let view, let storage = view.textStorage else { return }
            let style = parent.style
            let whole = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.setAttributes([.font: SQLTextView.font, .foregroundColor: NSColor(style.foreground.color)], range: whole)
            let text = storage.string as NSString
            for token in SQLScanner.tokens(in: storage.string, backslashEscapes: parent.backslashEscapes) {
                let colour: NSColor?
                switch token.kind {
                case .word:
                    colour = SQLScanner.keywords.contains(text.substring(with: token.range).lowercased()) ? NSColor(style.keyword.color) : nil
                case .string: colour = NSColor(style.string.color)
                case .number: colour = NSColor(style.number.color)
                case .comment: colour = NSColor(style.muted.color)
                case .quotedName: colour = NSColor(style.function.color)
                case .semicolon, .other: colour = nil
                }
                if let colour, token.range.location + token.range.length <= whole.length {
                    storage.addAttribute(.foregroundColor, value: colour, range: token.range)
                }
            }
            storage.endEditing()
            view.typingAttributes = [.font: SQLTextView.font, .foregroundColor: NSColor(style.foreground.color)]
        }
    }
}
