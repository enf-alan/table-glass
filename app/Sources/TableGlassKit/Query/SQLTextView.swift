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
    /// A change to make through the text view (so it can be undone); made once per `editRevision`.
    var edit: TextEdit?
    var editRevision = 0
    var fontSize: Double = 13
    var wrapLines = true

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
        view.font = font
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
        context.coordinator.editRevision = editRevision
        context.coordinator.colour()
        applyWrap(scroll, view)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        let styleChanged = coordinator.parent.style.id != style.id
        let placed = coordinator.parent.revision != revision
        let fontChanged = coordinator.parent.fontSize != fontSize
        let wrapChanged = coordinator.parent.wrapLines != wrapLines
        coordinator.parent = self
        guard let view = coordinator.view else { return }
        if view.string != text {
            view.string = text
            coordinator.colour()
        } else if styleChanged || fontChanged {
            coordinator.colour()
        }
        if placed {
            let length = (view.string as NSString).length
            let location = min(selection.location, length)
            view.setSelectedRange(NSRange(location: location, length: min(selection.length, length - location)))
            view.scrollRangeToVisible(view.selectedRange())
        }
        if wrapChanged { applyWrap(scroll, view) }
        if coordinator.editRevision != editRevision, let edit {
            coordinator.editRevision = editRevision
            // After this update: the change sets the text binding.
            DispatchQueue.main.async { coordinator.apply(edit) }
        }
        view.insertionPointColor = NSColor(style.foreground.color)
        view.selectedTextAttributes = [.backgroundColor: NSColor(style.accent.color).withAlphaComponent(0.30)]
    }

    var font: NSFont { NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular) }

    private func applyWrap(_ scroll: NSScrollView, _ view: NSTextView) {
        let endless = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scroll.hasHorizontalScroller = !wrapLines
        view.maxSize = endless
        if wrapLines {
            view.isHorizontallyResizable = false
            view.autoresizingMask = [.width]
            view.textContainer?.widthTracksTextView = true
            view.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: endless.height)
            view.setFrameSize(NSSize(width: scroll.contentSize.width, height: view.frame.height))
        } else {
            view.isHorizontallyResizable = true
            view.autoresizingMask = []
            view.textContainer?.widthTracksTextView = false
            view.textContainer?.containerSize = endless
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SQLTextView
        weak var view: NSTextView?

        init(_ parent: SQLTextView) {
            self.parent = parent
        }

        var editRevision = 0

        /// Makes a change the way typing does, so ⌘Z takes it back.
        func apply(_ edit: TextEdit) {
            guard let view, let storage = view.textStorage else { return }
            let range = NSRange(location: min(edit.range.location, storage.length), length: min(edit.range.length, storage.length - min(edit.range.location, storage.length)))
            guard view.shouldChangeText(in: range, replacementString: edit.replacement) else { return }
            storage.replaceCharacters(in: range, with: edit.replacement)
            view.didChangeText()
            let location = min(edit.selection.location, storage.length)
            view.setSelectedRange(NSRange(location: location, length: min(edit.selection.length, storage.length - location)))
            view.scrollRangeToVisible(view.selectedRange())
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
            storage.setAttributes([.font: parent.font, .foregroundColor: NSColor(style.foreground.color)], range: whole)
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
            view.typingAttributes = [.font: parent.font, .foregroundColor: NSColor(style.foreground.color)]
        }
    }
}
