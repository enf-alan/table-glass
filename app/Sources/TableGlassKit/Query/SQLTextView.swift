import AppKit
import SwiftUI

/// The editor of a query tab: plain text in a fixed-width font, with SQL coloured.
struct SQLTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange
    let style: AppStyle
    let backslashEscapes: Bool
    /// False for Redis commands and MongoDB statements: no SQL keywords are coloured or suggested.
    var sql = true
    /// Counts up when the text was set from outside; the selection is then taken from the binding.
    var revision = 0
    /// A change to make through the text view (so it can be undone); made once per `editRevision`.
    var edit: TextEdit?
    var editRevision = 0
    var fontSize: Double = 13
    var wrapLines = true
    var catalog: () -> CompletionCatalog = { CompletionCatalog() }
    var completion = CompletionOptions()
    var spaceAfterSuggestion = false
    var typing = TypingHelp()
    /// The name the click driver finds the text view by.
    var identifier = "query.editor"
    /// A text to read: it can be selected and searched, not changed.
    var readOnly = false

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = EditorTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        scroll.documentView = view
        view.coordinator = context.coordinator
        view.delegate = context.coordinator
        view.isRichText = false
        view.isEditable = !readOnly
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
        // The system would write its guess at the next word into the text.
        view.isAutomaticTextCompletionEnabled = false
        view.inlinePredictionType = .no
        view.setAccessibilityIdentifier(identifier)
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
            suggestWhileTyping()
            uppercaseKeyword()
        }

        // MARK: Suggestions

        let popup = SuggestionPopup()
        /// The character of the key press being handled; `nil` when the text changes for another reason.
        var typedKey: String?
        /// The list was opened by hand (Esc), so it also shows with nothing typed.
        private var forcedList = false

        func suggestions(forced: Bool) -> SQLCompleter.Suggestions? {
            guard parent.sql, let view, view.selectedRange().length == 0 else { return nil }
            return SQLCompleter.suggestions(
                text: view.string, caret: view.selectedRange().location, catalog: parent.catalog(), options: parent.completion,
                backslashEscapes: parent.backslashEscapes, forced: forced
            )
        }

        /// Shows the list for the caret, or hides it when there is nothing to suggest. Returns whether it shows.
        @discardableResult
        func showSuggestions(forced: Bool) -> Bool {
            guard let view, let window = view.window, let found = suggestions(forced: forced) else {
                hideSuggestions()
                return false
            }
            forcedList = forced
            // Where the word being typed is on the screen.
            let anchor = view.firstRect(forCharacterRange: found.range, actualRange: nil)
            popup.onPick = { [weak self] item in self?.accept(item) }
            popup.show(found.items, under: anchor, in: window, font: parent.font)
            return true
        }

        func hideSuggestions() {
            popup.hide()
            forcedList = false
        }

        /// Puts a suggestion in place of the word typed so far; ⌘Z takes it back.
        func accept(_ item: String) {
            guard let view, let storage = view.textStorage, let found = suggestions(forced: true) else {
                hideSuggestions()
                return
            }
            let text: String
            if let file = found.snippets[item] {
                guard let query = try? QueryLibrary.text(of: file) else { return hideSuggestions() }
                text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                text = item + (parent.spaceAfterSuggestion ? " " : "")
            }
            hideSuggestions()
            guard view.shouldChangeText(in: found.range, replacementString: text) else { return }
            storage.replaceCharacters(in: found.range, with: text)
            view.didChangeText()
            view.setSelectedRange(NSRange(location: found.range.location + (text as NSString).length, length: 0))
        }

        /// The key being handled writes part of a name: a letter, a digit, an underscore or a dot.
        private var typedWordKey: Bool {
            guard let typed = typedKey?.unicodeScalars.first else { return false }
            return CharacterSet.alphanumerics.contains(typed) || typed == "_" || typed == "."
        }

        /// Puts the keyword just finished (a space, a line break or a sign was typed after it) in upper case.
        private func uppercaseKeyword() {
            guard parent.typing.uppercasesKeywords, parent.sql, let view, let storage = view.textStorage,
                let typed = typedKey, typed.count == 1, !typedWordKey, typed != "\u{7F}", typed != "\u{1B}"
            else { return }
            let end = view.selectedRange().location - 1
            guard end > 0, let word = TypingHelp.keyword(endingAt: end, in: storage.string, backslashEscapes: parent.backslashEscapes) else { return }
            let upper = (storage.string as NSString).substring(with: word).uppercased()
            let caret = view.selectedRange()
            guard view.shouldChangeText(in: word, replacementString: upper) else { return }
            storage.replaceCharacters(in: word, with: upper)
            let key = typedKey
            typedKey = nil
            view.didChangeText()
            typedKey = key
            view.setSelectedRange(caret)
        }

        /// After a typed letter, digit, underscore or dot the list opens; while it is open it follows the caret.
        private func suggestWhileTyping() {
            if typedWordKey {
                showSuggestions(forced: false)
            } else if popup.isVisible {
                // Deleting keeps the list for what is left of the word; anything else closes it.
                if typedKey == "\u{7F}" { showSuggestions(forced: forcedList) } else { hideSuggestions() }
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view else { return }
            let range = view.selectedRange()
            if range != parent.selection { parent.selection = range }
            // The caret was moved by hand (a click, an arrow key): the list is for another place now.
            // A typed letter or a deletion moves it too, but then the list follows (see `suggestWhileTyping`).
            if popup.isVisible, !typedWordKey, typedKey != "\u{7F}" { hideSuggestions() }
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
                    colour = parent.sql && SQLScanner.keywords.contains(text.substring(with: token.range).lowercased()) ? NSColor(style.keyword.color) : nil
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

/// The editor's text view. While the list of suggestions is open, the arrow keys, Return, Tab and Esc go to the list.
final class EditorTextView: NSTextView {
    weak var coordinator: SQLTextView.Coordinator?

    /// The word the caret is in or next to; the selection itself when there is one.
    private var currentWord: NSRange {
        let selected = selectedRange()
        if selected.length > 0 { return selected }
        let text = string as NSString
        func isWord(_ index: Int) -> Bool {
            guard index >= 0, index < text.length, let scalar = Unicode.Scalar(text.character(at: index)) else { return index >= 0 && index < text.length }
            return CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
        }
        var start = selected.location, end = selected.location
        while isWord(start - 1) { start -= 1 }
        while isWord(end) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    /// "Edit > Select Word".
    @objc func selectCurrentWord(_ sender: Any?) {
        let word = currentWord
        guard word.length > 0 else { return }
        setSelectedRange(word)
        scrollRangeToVisible(word)
    }

    /// "Edit > Select all Words" (⌃⌘G): every place the current word stands as a whole word.
    /// What is typed next goes into all of them.
    @objc func selectAllWords(_ sender: Any?) {
        let word = currentWord
        guard word.length > 0 else { return }
        let ranges = Self.occurrences(of: (string as NSString).substring(with: word), in: string)
        guard !ranges.isEmpty else { return }
        setSelectedRanges(ranges.map { NSValue(range: $0) }, affinity: .downstream, stillSelecting: false)
        linked = ranges
    }

    /// The places "Select all Words" chose. Typing and Backspace go to all of them, until the
    /// selection is moved by anything else.
    private var linked: [NSRange]?
    private var applyingLinked = false

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        if !applyingLinked { linked = nil }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    }

    /// Changes every linked place at once. False when there are none, so the usual editing goes on.
    private func changeLinked(_ change: (NSRange) -> (NSRange, String)) -> Bool {
        guard let places = linked, places.count > 1, let storage = textStorage else { return false }
        let edits = places.map(change)
        guard shouldChangeText(inRanges: edits.map { NSValue(range: $0.0) }, replacementStrings: edits.map(\.1)) else { return true }
        applyingLinked = true
        defer { applyingLinked = false }
        storage.beginEditing()
        var carets: [NSRange] = []
        var shift = 0
        for (range, text) in edits {
            let at = NSRange(location: range.location + shift, length: range.length)
            storage.replaceCharacters(in: at, with: text)
            let length = (text as NSString).length
            carets.append(NSRange(location: at.location + length, length: 0))
            shift += length - range.length
        }
        storage.endEditing()
        didChangeText()
        linked = carets
        if let last = carets.last {
            super.setSelectedRanges([NSValue(range: last)], affinity: .downstream, stillSelecting: false)
        }
        return true
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        if changeLinked({ ($0, text) }) { return }
        // Only what is typed: a paste keeps its text as it is.
        if coordinator?.typedKey == text, coordinator?.parent.typing.closesPairs == true, replacementRange.location == NSNotFound {
            switch TypingHelp.pair(for: text, selection: selectedRange(), in: self.string) {
            case .plain: break
            case .step:
                setSelectedRange(NSRange(location: selectedRange().location + 1, length: 0))
                return
            case .wrap(let opening, let closing):
                let chosen = selectedRange()
                let inner = (self.string as NSString).substring(with: chosen)
                super.insertText(opening + inner + closing, replacementRange: chosen)
                setSelectedRange(NSRange(location: chosen.location + 1, length: chosen.length))
                return
            }
        }
        super.insertText(string, replacementRange: replacementRange)
    }

    override func deleteBackward(_ sender: Any?) {
        let done = changeLinked { place in
            if place.length > 0 { return (place, "") }
            return place.location > 0 ? (NSRange(location: place.location - 1, length: 1), "") : (place, "")
        }
        if done { return }
        // An empty pair goes together.
        let caret = selectedRange()
        if coordinator?.parent.typing.closesPairs == true, caret.length == 0, TypingHelp.isEmptyPair(around: caret.location, in: string) {
            super.insertText("", replacementRange: NSRange(location: caret.location - 1, length: 2))
            return
        }
        super.deleteBackward(sender)
    }

    /// Tab writes one step of indent; with several lines selected it indents them, ⇧Tab takes a step back.
    override func insertTab(_ sender: Any?) {
        guard let coordinator, isEditable else { return super.insertTab(sender) }
        let step = coordinator.parent.typing.indent
        if let edit = TypingHelp.indentLines(string, selection: selectedRange(), step: step, back: false) {
            coordinator.apply(edit)
        } else {
            super.insertText(step, replacementRange: selectedRange())
        }
    }

    override func insertBacktab(_ sender: Any?) {
        guard let coordinator, isEditable else { return super.insertBacktab(sender) }
        if let edit = TypingHelp.indentLines(string, selection: selectedRange(), step: coordinator.parent.typing.indent, back: true) {
            coordinator.apply(edit)
        }
    }

    /// Where `word` stands in `text` with no letter, digit or underscore right before or after it.
    static func occurrences(of word: String, in text: String) -> [NSRange] {
        let whole = text as NSString
        guard !word.isEmpty else { return [] }
        func isWord(_ index: Int) -> Bool {
            guard index >= 0, index < whole.length, let scalar = Unicode.Scalar(whole.character(at: index)) else { return false }
            return CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
        }
        var found: [NSRange] = []
        var from = 0
        while from < whole.length {
            let range = whole.range(of: word, options: [], range: NSRange(location: from, length: whole.length - from))
            if range.location == NSNotFound { break }
            if !isWord(range.location - 1), !isWord(range.location + range.length) { found.append(range) }
            from = range.location + max(range.length, 1)
        }
        return found
    }

    override func keyDown(with event: NSEvent) {
        guard let coordinator else { return super.keyDown(with: event) }
        let keys = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if coordinator.popup.isVisible {
            switch (event.keyCode, keys) {
            case (125, []), (45, .control):  // ↓, ⌃N
                coordinator.popup.move(by: 1)
                return
            case (126, []), (35, .control):  // ↑, ⌃P
                coordinator.popup.move(by: -1)
                return
            case (36, []), (76, []), (48, []):  // Return, Enter, Tab
                let key = coordinator.parent.typing.completeKey
                if key == .either || (key == .tab) == (event.keyCode == 48), let item = coordinator.popup.selected {
                    coordinator.accept(item)
                    return
                }
            case (53, []):  // Esc
                coordinator.hideSuggestions()
                return
            default:
                break
            }
        } else if event.keyCode == 53, keys.isEmpty {
            // Esc opens the list by hand; with nothing to suggest it does nothing.
            coordinator.showSuggestions(forced: true)
            return
        }
        coordinator.typedKey = keys.intersection([.command, .control]).isEmpty ? event.characters : ""
        super.keyDown(with: event)
        coordinator.typedKey = nil
    }

    /// The system's own completion (F5, Edit > Complete) shows the same list.
    override func complete(_ sender: Any?) {
        coordinator?.showSuggestions(forced: true)
    }

    override func resignFirstResponder() -> Bool {
        coordinator?.hideSuggestions()
        return super.resignFirstResponder()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { coordinator?.hideSuggestions() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func scrollWheel(with event: NSEvent) {
        coordinator?.hideSuggestions()
        super.scrollWheel(with: event)
    }
}
