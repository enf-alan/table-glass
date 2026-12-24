import Foundation
import Observation

/// A change to the editor's text: put `replacement` in place of `range`, then select `selection`.
public struct TextEdit: Equatable, Sendable {
    public var range: NSRange
    public var replacement: String
    public var selection: NSRange
}

public enum EditorAction: Sendable {
    case beautify, uglify, toggleLineComment, toggleBlockComment
}

/// The editor's text commands, worked out on plain text so they can be tested without a window.
public enum SQLEditing {
    public static func edit(_ action: EditorAction, text: String, selection: NSRange, backslashEscapes: Bool = false, indent: String = "  ", layout: SQLFormatter.Layout = .standard) throws -> TextEdit? {
        let whole = text as NSString
        let location = min(selection.location, whole.length)
        let selected = NSRange(location: location, length: min(selection.length, whole.length - location))
        switch action {
        case .beautify, .uglify:
            // The selection when there is one, else all of the text.
            let range = selected.length > 0 ? selected : NSRange(location: 0, length: whole.length)
            let source = whole.substring(with: range)
            guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let result = action == .beautify
                ? try SQLFormatter.beautify(source, backslashEscapes: backslashEscapes, indent: indent, layout: layout)
                : try SQLFormatter.uglify(source, backslashEscapes: backslashEscapes)
            guard result != source else { return nil }
            let length = (result as NSString).length
            return TextEdit(
                range: range, replacement: result,
                // A caret at the end stays at the end.
                selection: selected.length > 0 ? NSRange(location: range.location, length: length)
                    : NSRange(location: location == whole.length ? length : min(location, length), length: 0)
            )
        case .toggleLineComment:
            let lines = whole.lineRange(for: selected)
            var body = whole.substring(with: lines)
            let endsWithBreak = body.hasSuffix("\n")
            if endsWithBreak { body.removeLast() }
            let parts = body.components(separatedBy: "\n")
            let filled = parts.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard !filled.isEmpty else { return nil }
            let allCommented = filled.allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix("--") }
            let changed = parts.map { line -> String in
                guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return line }
                let indent = String(line.prefix { $0 == " " || $0 == "\t" })
                var rest = String(line.dropFirst(indent.count))
                if allCommented {
                    rest.removeFirst(2)
                    if rest.hasPrefix(" ") { rest.removeFirst() }
                    return indent + rest
                }
                return indent + "-- " + rest
            }
            let result = changed.joined(separator: "\n") + (endsWithBreak ? "\n" : "")
            let length = (changed.joined(separator: "\n") as NSString).length
            let newSelection: NSRange
            if selected.length > 0 {
                newSelection = NSRange(location: lines.location, length: length)
            } else {
                // The caret stays at the same place in the text of its line.
                let delta = length - (body as NSString).length
                newSelection = NSRange(location: max(lines.location, min(location + delta, lines.location + length)), length: 0)
            }
            return TextEdit(range: lines, replacement: result, selection: newSelection)
        case .toggleBlockComment:
            var range = selected
            if range.length == 0 {
                // No selection: the line of the caret, without its indent and line break.
                var line = whole.lineRange(for: selected)
                while line.length > 0, [10, 13].contains(whole.character(at: line.location + line.length - 1)) { line.length -= 1 }
                while line.length > 0, [32, 9].contains(whole.character(at: line.location)) {
                    line.location += 1
                    line.length -= 1
                }
                range = line
            }
            guard range.length > 0 else { return nil }
            let source = whole.substring(with: range)
            let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
            let result: String
            if trimmed.hasPrefix("/*"), trimmed.hasSuffix("*/"), trimmed.count >= 4 {
                var inner = String(trimmed.dropFirst(2).dropLast(2))
                if inner.hasPrefix(" ") { inner.removeFirst() }
                if inner.hasSuffix(" ") { inner.removeLast() }
                result = inner
            } else {
                result = "/* \(source) */"
            }
            return TextEdit(range: range, replacement: result, selection: NSRange(location: range.location, length: (result as NSString).length))
        }
    }

    /// "line 3, column 14, location 126", and how much is selected.
    public static func position(in text: String, selection: NSRange) -> String {
        let whole = text as NSString
        let caret = min(selection.location, whole.length)
        var line = 1
        var lineStart = 0
        var index = 0
        while index < caret {
            if whole.character(at: index) == 10 {
                line += 1
                lineStart = index + 1
            }
            index += 1
        }
        let base = "line \(line), column \(caret - lineStart + 1), location \(caret)"
        return selection.length > 0 ? "\(base) (\(selection.length) selected)" : base
    }
}

/// How every editor looks; remembered between runs of the app.
@MainActor
@Observable
public final class EditorSettings {
    public static let fontSizes: [Double] = [9, 10, 11, 12, 13, 14, 15, 16, 18, 24, 28, 34, 48]
    public static let shared = EditorSettings()

    @ObservationIgnored private let defaults: UserDefaults

    public var fontSize: Double {
        didSet { defaults.set(fontSize, forKey: "editor.fontSize") }
    }

    /// Long lines go on on the next line; off: the editor scrolls sideways.
    public var wrapLines: Bool {
        didSet { defaults.set(wrapLines, forKey: "editor.wrapLines") }
    }

    /// What the editor suggests while typing.
    public var suggestTables: Bool {
        didSet { defaults.set(suggestTables, forKey: "editor.suggestTables") }
    }

    public var suggestFunctions: Bool {
        didSet { defaults.set(suggestFunctions, forKey: "editor.suggestFunctions") }
    }

    public var suggestKeywords: Bool {
        didSet { defaults.set(suggestKeywords, forKey: "editor.suggestKeywords") }
    }

    /// Put a space behind an accepted suggestion.
    public var spaceAfterSuggestion: Bool {
        didSet { defaults.set(spaceAfterSuggestion, forKey: "editor.spaceAfterSuggestion") }
    }

    /// Write the schema before a suggested table (PostgreSQL).
    public var prefixesSchemas: Bool { didSet { defaults.set(prefixesSchemas, forKey: "editor.prefixesSchemas") } }

    /// The key that takes a suggestion.
    public enum CompleteKey: String, CaseIterable, Sendable {
        case either = "Enter or Tab"
        case enter = "Enter"
        case tab = "Tab"
    }

    /// Which editor tabs show their last text again when they are opened the next time.
    public enum KeptTabs: String, CaseIterable, Sendable {
        case none = "None"
        case first = "Only the first tab"
        case all = "All tabs"
    }

    public enum ResultMode: String, CaseIterable, Sendable {
        case tabs = "Each result in its own Tab"
        case together = "Append all results in one Tab"
    }

    public static let indentWidths = [2, 4, 6, 8]

    public var completeKey: CompleteKey { didSet { defaults.set(completeKey.rawValue, forKey: "editor.completeKey") } }
    /// A closing bracket or quote is written with the opening one.
    public var closesPairs: Bool { didSet { defaults.set(closesPairs, forKey: "editor.closesPairs") } }
    public var uppercasesKeywords: Bool { didSet { defaults.set(uppercasesKeywords, forKey: "editor.uppercasesKeywords") } }
    public var indentsWithTabs: Bool { didSet { defaults.set(indentsWithTabs, forKey: "editor.indentsWithTabs") } }
    public var indentWidth: Int { didSet { defaults.set(indentWidth, forKey: "editor.indentWidth") } }
    /// One step of indent, for the Tab key and Beautify.
    public var indent: String { indentsWithTabs ? "\t" : String(repeating: " ", count: indentWidth) }
    public var keptTabs: KeptTabs { didSet { defaults.set(keptTabs.rawValue, forKey: "editor.keptTabs") } }
    public var resultMode: ResultMode { didSet { defaults.set(resultMode.rawValue, forKey: "editor.resultMode") } }

    /// How Beautify lays SQL out; the tabular ones ignore the indent settings.
    public var layout: SQLFormatter.Layout { didSet { defaults.set(layout.rawValue, forKey: "editor.layout") } }

    public enum KeyBinding: String, CaseIterable, Sendable {
        case sublime = "Sublime (Default)"
        case vim = "Vim"
    }

    public var keyBinding: KeyBinding { didSet { defaults.set(keyBinding.rawValue, forKey: "editor.keyBinding") } }
    /// The statement ⌘↩ would run has a background.
    public var highlightsStatement: Bool { didSet { defaults.set(highlightsStatement, forKey: "editor.highlightsStatement") } }
    /// Spaces, tabs and line ends are drawn.
    public var showsInvisibles: Bool { didSet { defaults.set(showsInvisibles, forKey: "editor.showsInvisibles") } }

    /// Ask for the values of named parameters before a statement runs.
    public var asksParameters: Bool { didSet { defaults.set(asksParameters, forKey: "editor.asksParameters") } }
    public var parametersInQuotes: Bool { didSet { defaults.set(parametersInQuotes, forKey: "editor.parametersInQuotes") } }
    public var parameterFormat: QueryParameterFormat { didSet { defaults.set(parameterFormat.rawValue, forKey: "editor.parameterFormat") } }
    /// The last value of each parameter.
    public var parameterValues: [String: String] { didSet { defaults.set(parameterValues, forKey: "editor.parameterValues") } }

    public var completionOptions: CompletionOptions {
        CompletionOptions(tables: suggestTables, functions: suggestFunctions, keywords: suggestKeywords)
    }

    public var suggestsNothing: Bool { completionOptions.nothing }

    /// "Disable all suggestions": off for all three, or all three on again.
    public func setSuggestions(off: Bool) {
        suggestTables = !off
        suggestFunctions = !off
        suggestKeywords = !off
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func choice<T: RawRepresentable>(_ key: String, _ otherwise: T) -> T where T.RawValue == String {
            defaults.string(forKey: key).flatMap { T(rawValue: $0) } ?? otherwise
        }
        layout = choice("editor.layout", .standard)
        keyBinding = choice("editor.keyBinding", .sublime)
        highlightsStatement = defaults.object(forKey: "editor.highlightsStatement") as? Bool ?? true
        showsInvisibles = defaults.bool(forKey: "editor.showsInvisibles")
        prefixesSchemas = defaults.bool(forKey: "editor.prefixesSchemas")
        completeKey = choice("editor.completeKey", .either)
        closesPairs = defaults.object(forKey: "editor.closesPairs") as? Bool ?? true
        uppercasesKeywords = defaults.bool(forKey: "editor.uppercasesKeywords")
        indentsWithTabs = defaults.bool(forKey: "editor.indentsWithTabs")
        let width = defaults.integer(forKey: "editor.indentWidth")
        indentWidth = Self.indentWidths.contains(width) ? width : 2
        keptTabs = choice("editor.keptTabs", .first)
        resultMode = choice("editor.resultMode", .tabs)
        asksParameters = defaults.object(forKey: "editor.asksParameters") as? Bool ?? true
        parametersInQuotes = defaults.bool(forKey: "editor.parametersInQuotes")
        parameterFormat = choice("editor.parameterFormat", .colon)
        parameterValues = defaults.dictionary(forKey: "editor.parameterValues") as? [String: String] ?? [:]
        suggestTables = defaults.object(forKey: "editor.suggestTables") as? Bool ?? true
        suggestFunctions = defaults.object(forKey: "editor.suggestFunctions") as? Bool ?? true
        suggestKeywords = defaults.object(forKey: "editor.suggestKeywords") as? Bool ?? true
        spaceAfterSuggestion = defaults.object(forKey: "editor.spaceAfterSuggestion") as? Bool ?? false
        let saved = defaults.double(forKey: "editor.fontSize")
        fontSize = Self.fontSizes.contains(saved) ? saved : 13
        wrapLines = defaults.object(forKey: "editor.wrapLines") as? Bool ?? true
    }

    public var canIncrease: Bool { fontSize < Self.fontSizes.last! }
    public var canDecrease: Bool { fontSize > Self.fontSizes.first! }

    /// The next size of the list.
    public func increaseFontSize() {
        if let next = Self.fontSizes.first(where: { $0 > fontSize }) { fontSize = next }
    }

    public func decreaseFontSize() {
        if let next = Self.fontSizes.last(where: { $0 < fontSize }) { fontSize = next }
    }
}
