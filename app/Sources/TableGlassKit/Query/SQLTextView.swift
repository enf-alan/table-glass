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
    var fonts = EditorFont()
    /// A part of the text that failed, for its background.
    var failure: NSRange?
    var wrapLines = true
    var catalog: () -> CompletionCatalog = { CompletionCatalog() }
    var completion = CompletionOptions()
    var spaceAfterSuggestion = false
    var typing = TypingHelp()
    /// The name the click driver finds the text view by.
    var identifier = "query.editor"
    /// A text to read: it can be selected and searched, not changed.
    var readOnly = false
    /// A tint on the bracket at the caret and its partner.
    var marksBrackets = true
    /// Line numbers and the triangles that fold lines.
    var showsGutter = false
    var showsInvisibles = false
    var vim = false
    /// The statement ⌘↩ would run, for its background; `nil` when it is not to be shown.
    var currentStatement: ((String, NSRange) -> NSRange?)?
    /// "NORMAL", "INSERT" and so on, with the command being typed.
    var onVimState: (String) -> Void = { _ in }
    var onSave: () -> Void = {}
    /// Told the height of the text. The view is then as high as its text, and the wheel scrolls what is around it.
    var onHeight: ((CGFloat) -> Void)?
    var onFocus: () -> Void = {}
    /// Counts up to give the text the keyboard.
    var focusRequest = 0

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> EditorContainer {
        let container = EditorContainer(gutter: showsGutter)
        let scroll = container.scroll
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
        // Folding and the gutter need the classic layout manager.
        view.layoutManager?.delegate = view
        view.gutter = container.gutter
        container.gutter?.view = view
        scroll.contentView.postsBoundsChangedNotifications = true
        context.coordinator.watchScrolling(of: scroll.contentView)
        view.coordinator = context.coordinator
        view.delegate = context.coordinator
        view.isRichText = false
        view.isEditable = !readOnly
        view.allowsUndo = true
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.drawsBackground = false
        view.font = font
        view.lineHeight = fonts.lineHeight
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
        view.textStorage?.delegate = context.coordinator
        context.coordinator.editRevision = editRevision
        context.coordinator.colour()
        applyWrap(scroll, view)
        context.coordinator.setVim(vim)
        if onHeight != nil {
            scroll.hasVerticalScroller = false
            scroll.verticalScrollElasticity = .none
        }
        if focusRequest > 0 { context.coordinator.takeKeyboard() }
        return container
    }

    func updateNSView(_ container: EditorContainer, context: Context) {
        let scroll = container.scroll
        let coordinator = context.coordinator
        let styleChanged = coordinator.parent.style != style
        let placed = coordinator.parent.revision != revision
        let fontChanged = coordinator.parent.fontSize != fontSize || coordinator.parent.fonts != fonts
        let failureChanged = coordinator.parent.failure != failure
        let wrapChanged = coordinator.parent.wrapLines != wrapLines
        let marksChanged = coordinator.parent.showsInvisibles != showsInvisibles || (coordinator.parent.currentStatement == nil) != (currentStatement == nil)
        let wantsKeyboard = focusRequest > coordinator.parent.focusRequest
        coordinator.parent = self
        guard let view = coordinator.view else { return }
        if view.isEditable == readOnly { view.isEditable = !readOnly }
        if wantsKeyboard { coordinator.takeKeyboard() }
        if view.string != text {
            let caret = view.selectedRange().location
            view.string = text
            if onHeight != nil {
                // The text of a document that was saved: the caret stays, and ⌘Z does not reach into the old text.
                view.undoManager?.removeAllActions()
                view.setSelectedRange(NSRange(location: min(caret, (text as NSString).length), length: 0))
            }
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
        if coordinator.vimIsOn != vim { coordinator.setVim(vim) }
        if failureChanged { view.needsDisplay = true }
        if fontChanged { view.lineHeight = fonts.lineHeight }
        if marksChanged {
            coordinator.findCurrentStatement()
            view.needsDisplay = true
        }
        view.insertionPointColor = style.ns(.editorText)
        view.selectedTextAttributes = [.backgroundColor: style.ns(.selection)]
    }

    var font: NSFont { FontSettings.font(fonts.family, size: fontSize, monospaced: true) }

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
    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        var parent: SQLTextView
        weak var view: EditorTextView?

        init(_ parent: SQLTextView) {
            self.parent = parent
        }

        var editRevision = 0

        /// The caret goes to the end of a text, but into the brackets of an empty document.
        func takeKeyboard() {
            DispatchQueue.main.async { [weak self] in
                guard let view = self?.view, let window = view.window else { return }
                window.makeFirstResponder(view)
                view.setSelectedRange(NSRange(location: view.string == "{}" ? 1 : (view.string as NSString).length, length: 0))
            }
        }

        private var height: CGFloat = 0

        func measure() {
            guard let onHeight = parent.onHeight, let view, let layout = view.layoutManager, let container = view.textContainer else { return }
            let new = ceil(layout.usedRect(for: container).height + view.textContainerInset.height * 2)
            guard new != height else { return }
            height = new
            DispatchQueue.main.async { onHeight(new) }
        }

        // MARK: Marks beside and behind the text

        private var scrolling: NSObjectProtocol?

        func watchScrolling(of clip: NSClipView) {
            scrolling = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.view?.gutter?.needsDisplay = true }
            }
        }

        isolated deinit {
            if let scrolling { NotificationCenter.default.removeObserver(scrolling) }
        }

        /// The folded parts move with the text before them.
        nonisolated func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
            guard mask.contains(.editedCharacters) else { return }
            MainActor.assumeIsolated {
                guard let view, !view.folded.isEmpty else { return }
                view.folded = EditorFolding.shifted(view.folded, edited: range, delta: delta)
            }
        }

        /// Texts longer than this get no folding and no highlighted statement: finding them at every key takes too long.
        private static let markLimit = 300_000

        func findCurrentStatement() {
            guard let view else { return }
            let found = (view.string as NSString).length <= Self.markLimit ? parent.currentStatement?(view.string, view.selectedRange()) : nil
            guard found != view.statement else { return }
            view.statement = found
            view.needsDisplay = true
        }

        private func updateGutter() {
            guard let view, let gutter = view.gutter else { return }
            gutter.numberColor = NSColor(parent.style.muted.color)
            gutter.fontSize = parent.fontSize
            let whole = view.string as NSString
            gutter.update(text: whole, regions: whole.length <= Self.markLimit
                ? EditorFolding.regions(in: view.string, sql: parent.sql, backslashEscapes: parent.backslashEscapes) : [])
        }

        // MARK: Vim

        var vim: VimKeys?
        var vimIsOn: Bool { vim != nil }

        func setVim(_ on: Bool) {
            guard on != vimIsOn else { return }
            vim = on && !parent.readOnly ? VimKeys() : nil
            reportVim()
        }

        func reportVim() {
            view?.needsDisplay = true
            let state = vim.map { $0.typed.isEmpty ? $0.mode.rawValue : "\($0.mode.rawValue)  \($0.typed)" } ?? ""
            let report = parent.onVimState
            // The key may arrive while a view is being updated.
            DispatchQueue.main.async { report(state) }
        }

        func follow(_ outcome: VimKeys.Outcome) {
            guard let view else { return }
            if let edit = outcome.edit { apply(edit) }
            if let selection = outcome.selection {
                view.setSelectedRange(selection)
                view.scrollRangeToVisible(selection)
            }
            switch outcome.action {
            case .undo, .redo:
                if outcome.action == .undo { view.undoManager?.undo() } else { view.undoManager?.redo() }
                // Undo selects what came back; Vim stands at its start.
                view.setSelectedRange(NSRange(location: VimKeys.onCharacter(view.string as NSString, view.selectedRange().location), length: 0))
            case .find, .findNext, .findPrevious:
                let item = NSMenuItem()
                let action: NSTextFinder.Action = outcome.action == .find ? .showFindInterface : outcome.action == .findNext ? .nextMatch : .previousMatch
                item.tag = action.rawValue
                view.performTextFinderAction(item)
            case .joinHalfPage(let direction):
                for _ in 0..<max(1, Int(view.visibleRect.height / 2 / max(1, parent.fontSize * 1.3))) {
                    if direction > 0 { view.moveDown(nil) } else { view.moveUp(nil) }
                }
            case .save: parent.onSave()
            case nil: break
            }
            reportVim()
        }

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
            findCurrentStatement()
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
            guard let view, view.selectedRange().length == 0, view.carets.count < 2 else { return nil }
            guard parent.sql else {
                return MongoCompleter.suggestions(text: view.string, caret: view.selectedRange().location, catalog: parent.catalog(), forced: forced)
            }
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
                text = item.hasSuffix("(") ? item : item + (parent.spaceAfterSuggestion ? " " : "")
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
            view.findBracketPair()
            findCurrentStatement()
            if vim != nil, view.isUsingMouse {
                vim?.placed(range, in: view.string)
                reportVim()
            }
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
            storage.setAttributes([.font: parent.font, .foregroundColor: style.ns(.editorText)], range: whole)
            let text = storage.string as NSString
            for token in SQLScanner.tokens(in: storage.string, backslashEscapes: parent.backslashEscapes) {
                let colour: NSColor?
                let end = token.range.location + token.range.length
                let isKey = !parent.sql && (token.kind == .word || token.kind == .string || token.kind == .quotedName) && EditorColors.isKey(endingAt: end, in: text)
                switch token.kind {
                case _ where isKey: colour = style.ns(.jsonKey)
                case .word:
                    colour = style.ns(EditorColors.word(token.range, in: text, sql: parent.sql))
                case .string where !parent.sql, .quotedName where !parent.sql: colour = style.ns(.singleQuoted)
                case .string: colour = style.ns(text.character(at: token.range.location) == 34 ? .doubleQuoted : .singleQuoted)
                case .number: colour = style.ns(.number)
                case .comment: colour = style.ns(.comment)
                case .quotedName: colour = style.ns(EditorColors.quoted(text.character(at: token.range.location)))
                case .semicolon, .other: colour = nil
                }
                if let colour, token.range.location + token.range.length <= whole.length {
                    storage.addAttribute(.foregroundColor, value: colour, range: token.range)
                }
            }
            storage.endEditing()
            view.typingAttributes = [.font: parent.font, .foregroundColor: style.ns(.editorText)]
            view.findBracketPair()
            findCurrentStatement()
            updateGutter()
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
        setCarets(ranges.map(Caret.init))
    }

    // MARK: Several carets

    /// The places typing goes to; empty while there is only the usual caret. They last until the selection
    /// is moved by anything else.
    private(set) var carets: [Caret] = []
    private var placingCarets = false
    /// ⌘D began on a word, not on a selection: only whole words are added.
    private var addsWholeWords = false

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        if !placingCarets, !carets.isEmpty {
            carets = []
            needsDisplay = true
        }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    }

    func setCarets(_ wanted: [Caret]) {
        let places = EditorCarets.merged(wanted)
        guard let last = places.last else { return }
        placingCarets = true
        carets = places.count > 1 ? places : []
        // The system can hold several selections, but not several empty ones: those are drawn here.
        let chosen = places.filter { $0.range.length > 0 }.map { NSValue(range: $0.range) }
        super.setSelectedRanges(chosen.isEmpty ? [NSValue(range: last.range)] : chosen, affinity: .downstream, stillSelecting: false)
        placingCarets = false
        needsDisplay = true
    }

    /// The carets, or the usual one.
    private var allCarets: [Caret] { carets.isEmpty ? [Caret(selectedRange())] : carets }

    /// Changes every caret's place at once. False when there is only one, so the usual editing goes on.
    private func changeCarets(_ change: (NSRange) -> (NSRange, String)) -> Bool {
        guard carets.count > 1, isEditable, let storage = textStorage else { return false }
        var edits: [(NSRange, String)] = []
        for edit in carets.map({ change($0.range) }) {
            // Two carets next to each other must not take the same character twice.
            if let last = edits.last, edit.0.location < last.0.location + last.0.length { continue }
            edits.append(edit)
        }
        guard shouldChangeText(inRanges: edits.map { NSValue(range: $0.0) }, replacementStrings: edits.map(\.1)) else { return true }
        placingCarets = true
        storage.beginEditing()
        var placed: [Caret] = []
        var shift = 0
        for (range, text) in edits {
            let at = NSRange(location: range.location + shift, length: range.length)
            storage.replaceCharacters(in: at, with: text)
            let length = (text as NSString).length
            placed.append(Caret(at.location + length))
            shift += length - range.length
        }
        storage.endEditing()
        didChangeText()
        placingCarets = false
        setCarets(placed)
        return true
    }

    /// ⌘D in the editor (in a grid it duplicates the rows): the word at the caret, then each next place of it.
    @objc func duplicateRows(_ sender: Any?) {
        if carets.isEmpty, selectedRange().length == 0 {
            selectCurrentWord(sender)
            addsWholeWords = true
            return
        }
        if carets.isEmpty, (string as NSString).substring(with: selectedRange()).contains(where: { !$0.isLetter && !$0.isNumber && $0 != "_" }) { addsWholeWords = false }
        guard let next = EditorCarets.nextOccurrence(after: allCarets, wholeWords: addsWholeWords, in: string) else { return }
        setCarets(allCarets + [Caret(next)])
        scrollRangeToVisible(next)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(duplicateRows(_:)) || item.action == #selector(selectAllWords(_:)) { return (string as NSString).length > 0 }
        return super.validateUserInterfaceItem(item)
    }

    /// Where the mouse is, as a place between two characters.
    private func place(of event: NSEvent) -> Int {
        characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        let keys = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if let fold = foldMark(at: convert(event.locationInWindow, from: nil)) {
            unfold(fold)
            return
        }
        if keys == .command, isEditable {
            window?.makeFirstResponder(self)
            let at = place(of: event)
            // A second click on a caret takes it away.
            let rest = allCarets.filter { !($0.range.length == 0 && $0.head == at) }
            setCarets(rest.count < allCarets.count && !rest.isEmpty ? rest : allCarets + [Caret(at)])
            return
        }
        if keys == .option, isEditable, let window {
            window.makeFirstResponder(self)
            let start = place(of: event)
            setSelectedRange(NSRange(location: start, length: 0))
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type != .leftMouseUp {
                autoscroll(with: next)
                setCarets(EditorCarets.block(from: start, to: place(of: next), in: string as NSString))
            }
            return
        }
        isUsingMouse = true
        super.mouseDown(with: event)
        isUsingMouse = false
    }

    /// The selection is being changed with the mouse.
    private(set) var isUsingMouse = false

    /// The arrow keys and the like, for all carets.
    override func doCommand(by selector: Selector) {
        guard carets.count > 1 else { return super.doCommand(by: selector) }
        let moves: [Selector: (EditorCarets.Move, Bool)] = [
            #selector(moveLeft(_:)): (.left, false), #selector(moveRight(_:)): (.right, false),
            #selector(moveUp(_:)): (.up, false), #selector(moveDown(_:)): (.down, false),
            #selector(moveWordLeft(_:)): (.wordLeft, false), #selector(moveWordRight(_:)): (.wordRight, false),
            #selector(moveToLeftEndOfLine(_:)): (.lineStart, false), #selector(moveToRightEndOfLine(_:)): (.lineEnd, false),
            #selector(moveToBeginningOfLine(_:)): (.lineStart, false), #selector(moveToEndOfLine(_:)): (.lineEnd, false),
            #selector(moveToBeginningOfParagraph(_:)): (.lineStart, false), #selector(moveToEndOfParagraph(_:)): (.lineEnd, false),
            #selector(moveLeftAndModifySelection(_:)): (.left, true), #selector(moveRightAndModifySelection(_:)): (.right, true),
            #selector(moveUpAndModifySelection(_:)): (.up, true), #selector(moveDownAndModifySelection(_:)): (.down, true),
            #selector(moveWordLeftAndModifySelection(_:)): (.wordLeft, true), #selector(moveWordRightAndModifySelection(_:)): (.wordRight, true),
            #selector(moveToLeftEndOfLineAndModifySelection(_:)): (.lineStart, true),
            #selector(moveToRightEndOfLineAndModifySelection(_:)): (.lineEnd, true),
        ]
        let text = string as NSString
        if let (move, extending) = moves[selector] {
            setCarets(EditorCarets.moved(carets, move, extending: extending, in: text))
            return
        }
        /// What a delete key takes: the selection, or what lies between the caret and the move's target.
        func delete(_ move: EditorCarets.Move) {
            _ = changeCarets { place in
                if place.length > 0 { return (place, "") }
                let other = EditorCarets.target(move, from: place.location, in: text)
                return (NSRange(location: min(other, place.location), length: abs(other - place.location)), "")
            }
        }
        switch selector {
        case #selector(deleteBackward(_:)): delete(.left)
        case #selector(deleteForward(_:)): delete(.right)
        case #selector(deleteWordBackward(_:)): delete(.wordLeft)
        case #selector(deleteWordForward(_:)): delete(.wordRight)
        case #selector(deleteToBeginningOfLine(_:)): delete(.lineStart)
        case #selector(insertNewline(_:)): _ = changeCarets { ($0, "\n") }
        case #selector(insertTab(_:)):
            let step = coordinator?.parent.typing.indent ?? "\t"
            _ = changeCarets { ($0, step) }
        default: super.doCommand(by: selector)
        }
    }

    /// Each caret gets its own line of the clipboard when there are as many, else all of it.
    override func paste(_ sender: Any?) {
        guard carets.count > 1, let text = NSPasteboard.general.string(forType: .string) else { return super.paste(sender) }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        let own = lines.count == carets.count
        var index = -1
        _ = changeCarets { place in
            index += 1
            return (place, own ? lines[index] : text)
        }
    }

    // MARK: Line height and brackets

    /// Times the font's own.
    var lineHeight = 1.0 {
        didSet {
            guard lineHeight != oldValue, let layoutManager else { return }
            layoutManager.invalidateLayout(forCharacterRange: NSRange(location: 0, length: (string as NSString).length), actualCharacterRange: nil)
            needsDisplay = true
        }
    }

    /// How far the text is below the top of a line this high.
    private func raise(of height: CGFloat) -> CGFloat { lineHeight > 1 ? (height - height / lineHeight) / 2 : 0 }

    /// The bracket beside the caret and its partner.
    private var brackets: [Int] = []

    func findBracketPair() {
        guard coordinator?.parent.marksBrackets != false else { return }
        let range = selectedRange()
        // Of several texts below each other only the one being edited marks its brackets.
        let marks = coordinator?.parent.onHeight == nil || window?.firstResponder === self
        let found = marks && range.length == 0 && carets.count < 2 ? EditorColors.bracketPair(at: range.location, in: string as NSString) : []
        guard found != brackets else { return }
        brackets = found
        needsDisplay = true
    }

    // MARK: Folding

    var gutter: EditorGutter?
    /// The hidden parts of the text.
    var folded: [NSRange] = []
    /// The statement ⌘↩ would run.
    var statement: NSRange?

    /// The line's region opens or closes. Lines count from 1.
    func toggleFold(atLine number: Int) {
        guard let gutter, gutter.lineStarts.indices.contains(number - 1) else { return }
        let start = gutter.lineStarts[number - 1]
        guard let region = gutter.regions.first(where: { $0.line == start }) else { return }
        if folded.contains(region.hidden) { return unfold(region.hidden) }
        // The caret must not stay where it cannot be seen.
        let caret = selectedRange()
        folded.removeAll { NSIntersectionRange($0, region.hidden).length > 0 && $0.length < region.hidden.length }
        folded.append(region.hidden)
        foldsChanged(region.hidden)
        if caret.location > region.hidden.location, caret.location <= region.hidden.location + region.hidden.length {
            setSelectedRange(NSRange(location: region.hidden.location, length: 0))
        }
    }

    func unfold(_ range: NSRange) {
        folded.removeAll { $0 == range }
        foldsChanged(range)
    }

    private func foldsChanged(_ range: NSRange) {
        guard let layoutManager else { return }
        layoutManager.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
        layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        needsDisplay = true
        gutter?.needsDisplay = true
    }

    /// The fold whose "⋯" is at the point.
    private func foldMark(at point: NSPoint) -> NSRange? {
        folded.first { markRect(of: $0)?.contains(point) == true }
    }

    private static let markWidth: CGFloat = 22

    private func markRect(of fold: NSRange) -> NSRect? {
        guard let layoutManager, fold.location < (string as NSString).length else { return nil }
        // A fold inside another one shows no mark.
        if folded.contains(where: { $0 != fold && NSLocationInRange(fold.location, $0) }) { return nil }
        let glyph = layoutManager.glyphIndexForCharacter(at: fold.location)
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let x = line.minX + layoutManager.location(forGlyphAt: glyph).x
        return NSRect(x: x + textContainerOrigin.x + 2, y: line.minY + textContainerOrigin.y + 2, width: Self.markWidth - 4, height: line.height - 4)
    }

    /// The selection must not end inside a folded part: showing it would be impossible, so the fold opens.
    override func scrollRangeToVisible(_ range: NSRange) {
        for fold in folded where range.location > fold.location && range.location < fold.location + fold.length { unfold(fold) }
        super.scrollRangeToVisible(range)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let layoutManager, let textContainer, let coordinator else { return super.draw(dirtyRect) }
        let origin = textContainerOrigin
        let text = string as NSString
        let style = coordinator.parent.style
        if let statement, statement.length > 0, statement.location + statement.length <= text.length {
            let glyphs = layoutManager.glyphRange(forCharacterRange: statement, actualCharacterRange: nil)
            var box = NSRect.null
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in box = box.union(rect) }
            if !box.isNull {
                style.ns(.currentQuery).setFill()
                NSBezierPath(roundedRect: NSRect(x: 3, y: box.minY + origin.y - 1, width: max(0, bounds.width - 6), height: box.height + 2), xRadius: 5, yRadius: 5).fill()
            }
        }
        if let failure = coordinator.parent.failure, failure.length > 0, failure.location + failure.length <= text.length {
            style.ns(.errorBackground).setFill()
            layoutManager.enumerateEnclosingRects(
                forGlyphRange: layoutManager.glyphRange(forCharacterRange: failure, actualCharacterRange: nil),
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainer
            ) { rect, _ in rect.offsetBy(dx: origin.x, dy: origin.y).fill(using: .sourceOver) }
        }
        for place in brackets where place < text.length {
            style.ns(.matchingBracket).setFill()
            let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: place, length: 1), actualCharacterRange: nil)
            NSBezierPath(roundedRect: layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer).offsetBy(dx: origin.x, dy: origin.y), xRadius: 2, yRadius: 2).fill()
        }
        super.draw(dirtyRect)
        let muted = NSColor(coordinator.parent.style.muted.color)
        let font = coordinator.parent.font
        if coordinator.parent.showsInvisibles {
            let glyphs = layoutManager.glyphRange(forBoundingRect: dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y), in: textContainer)
            let shown = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: style.ns(.invisibles)]
            for index in shown.location..<(shown.location + shown.length) {
                let mark: NSString
                switch text.character(at: index) {
                case 32: mark = "·"
                case 9: mark = "→"
                case 10: mark = "¬"
                default: continue
                }
                if folded.contains(where: { NSLocationInRange(index, $0) }) { continue }
                let glyph = layoutManager.glyphIndexForCharacter(at: index)
                let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                mark.draw(at: NSPoint(x: line.minX + layoutManager.location(forGlyphAt: glyph).x + origin.x, y: line.minY + origin.y + raise(of: line.height)), withAttributes: attributes)
            }
        }
        for fold in folded {
            guard let rect = markRect(of: fold) else { continue }
            muted.withAlphaComponent(0.25).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            NSColor(coordinator.parent.style.foreground.color).setFill()
            for dot in 0..<3 { NSBezierPath(ovalIn: NSRect(x: rect.midX - 6 + CGFloat(dot) * 5, y: rect.midY - 1, width: 2, height: 2)).fill() }
        }
        guard window?.firstResponder === self else { return }
        insertionPointColor.setFill()
        for caret in carets where caret.range.length == 0 {
            if let rect = caretRect(at: caret.head) { rect.fill() }
        }
        // Vim's normal mode stands on a character.
        if let mode = coordinator.vim?.mode, mode == .normal, let rect = caretRect(at: selectedRange().location) {
            let width = ("0" as NSString).size(withAttributes: [.font: font]).width
            insertionPointColor.withAlphaComponent(0.4).setFill()
            NSRect(x: rect.minX, y: rect.minY, width: width, height: rect.height).fill()
        }
    }

    private func caretRect(at index: Int) -> NSRect? {
        guard let layoutManager, let textContainer else { return nil }
        let length = (string as NSString).length
        let height = layoutManager.defaultLineHeight(for: coordinator?.parent.font ?? .monospacedSystemFont(ofSize: 13, weight: .regular))
        if index >= length, layoutManager.extraLineFragmentTextContainer != nil || length == 0 {
            let line = layoutManager.extraLineFragmentRect
            return NSRect(x: line.minX + textContainer.lineFragmentPadding + textContainerOrigin.x, y: line.minY + textContainerOrigin.y, width: 1.5, height: height)
        }
        let atEnd = index >= length
        let glyph = layoutManager.glyphIndexForCharacter(at: atEnd ? length - 1 : index)
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        var x = layoutManager.location(forGlyphAt: glyph).x
        if atEnd { x = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).maxX }
        return NSRect(x: line.minX + x + textContainerOrigin.x, y: line.minY + textContainerOrigin.y, width: 1.5, height: height)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        if changeCarets({ ($0, text) }) { return }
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
        let done = changeCarets { place in
            if place.length > 0 { return (place, "") }
            let from = EditorCarets.target(.left, from: place.location, in: self.string as NSString)
            return (NSRange(location: from, length: place.location - from), "")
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
    nonisolated static func occurrences(of word: String, in text: String) -> [NSRange] {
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
        // Vim takes the keys first, except those of the suggestion list while text is typed.
        if coordinator.vim != nil, !keys.contains(.command) {
            if event.keyCode == 53 || (keys == .control && event.charactersIgnoringModifiers == "[") {
                coordinator.hideSuggestions()
                if let outcome = coordinator.vim?.escape(text: string, selection: carets.isEmpty ? selectedRange() : NSRange(location: carets[0].head, length: 0)) {
                    coordinator.follow(outcome)
                }
                return
            }
            let special: [UInt16: String] = [123: "h", 124: "l", 125: "j", 126: "k", 51: "h", 36: "j", 76: "j", 115: "0", 119: "$"]
            let key = special[event.keyCode] ?? (keys == .control ? event.charactersIgnoringModifiers : event.characters) ?? ""
            if coordinator.vim?.mode != .insert, key.count == 1,
               let outcome = coordinator.vim?.press(key, control: keys == .control, text: string, selection: selectedRange()), !outcome.passes {
                coordinator.follow(outcome)
                return
            }
        }
        // ⌃⇧↑ and ⌃⇧↓: one caret more, on the next line.
        if keys == [.control, .shift], event.keyCode == 125 || event.keyCode == 126, isEditable {
            setCarets(EditorCarets.addingLine(allCarets, up: event.keyCode == 126, in: string as NSString))
            return
        }
        if carets.count > 1, event.keyCode == 53 {
            // Esc goes back to one caret.
            setSelectedRange(NSRange(location: carets[0].head, length: 0))
            return
        }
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
        if coordinator?.parent.onHeight != nil, !brackets.isEmpty {
            brackets = []
            needsDisplay = true
        }
        return super.resignFirstResponder()
    }

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { coordinator?.parent.onFocus() }
        return took
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { coordinator?.hideSuggestions() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func scrollWheel(with event: NSEvent) {
        coordinator?.hideSuggestions()
        // As high as its text it has nothing to scroll itself.
        if coordinator?.parent.onHeight != nil {
            enclosingScrollView?.nextResponder?.scrollWheel(with: event)
            return
        }
        super.scrollWheel(with: event)
    }
}

/// Folded text takes no room: its first character is the width of the "⋯" drawn there, the others are not laid out.
extension EditorTextView: @preconcurrency NSLayoutManagerDelegate {
    /// Lines moved (wrapping, text size, window width): the numbers and the statement's background move with them.
    func layoutManager(_ layoutManager: NSLayoutManager, didCompleteLayoutFor textContainer: NSTextContainer?, atEnd layoutFinishedFlag: Bool) {
        gutter?.needsDisplay = true
        if layoutFinishedFlag { coordinator?.measure() }
        if statement != nil { needsDisplay = true }
    }

    /// A larger line height leaves the same room above and below the text.
    func layoutManager(
        _ layoutManager: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<NSRect>, lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>, in container: NSTextContainer, forGlyphRange range: NSRange
    ) -> Bool {
        guard lineHeight > 1 else { return false }
        let extra = (rect.pointee.height * (lineHeight - 1)).rounded()
        rect.pointee.size.height += extra
        used.pointee.size.height += extra
        baselineOffset.pointee += extra / 2
        return true
    }

    func layoutManager(
        _ manager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>, properties: UnsafePointer<NSLayoutManager.GlyphProperty>,
        characterIndexes: UnsafePointer<Int>, font: NSFont, forGlyphRange range: NSRange
    ) -> Int {
        guard !folded.isEmpty, range.length > 0 else { return 0 }
        let first = characterIndexes[0], last = characterIndexes[range.length - 1]
        guard folded.contains(where: { $0.location <= last && $0.location + $0.length > first }) else { return 0 }
        var changed = Array(UnsafeBufferPointer(start: properties, count: range.length))
        for index in 0..<range.length {
            let place = characterIndexes[index]
            guard let fold = folded.first(where: { NSLocationInRange(place, $0) }) else { continue }
            let inner = folded.contains { $0 != fold && NSLocationInRange(place, $0) && $0.location < place }
            // A line break is a sign without width: as an empty glyph it would still begin a new line.
            let isBreak = (string as NSString).character(at: place) == 10
            changed[index] = (place == fold.location && !inner) || isBreak ? .controlCharacter : .null
        }
        manager.setGlyphs(glyphs, properties: changed, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
        return range.length
    }

    func layoutManager(_ manager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction, forControlCharacterAt index: Int) -> NSLayoutManager.ControlCharacterAction {
        guard let fold = folded.first(where: { NSLocationInRange(index, $0) }) else { return action }
        let inner = folded.contains { $0 != fold && NSLocationInRange(index, $0) && $0.location < index }
        return fold.location == index && !inner ? .whitespace : .zeroAdvancement
    }

    func layoutManager(
        _ manager: NSLayoutManager, boundingBoxForControlGlyphAt glyph: Int, for container: NSTextContainer, proposedLineFragment line: NSRect,
        glyphPosition: NSPoint, characterIndex: Int
    ) -> NSRect {
        NSRect(x: glyphPosition.x, y: glyphPosition.y, width: Self.markWidth, height: line.height)
    }
}
