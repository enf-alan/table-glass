import Foundation

/// What the editor does for the user while they type, worked out on plain text.
struct TypingHelp: Equatable {
    var closesPairs = false
    var uppercasesKeywords = false
    var completeKey = EditorSettings.CompleteKey.either
    var indent = "  "

    enum Pair: Equatable {
        /// Typed as it is.
        case plain
        /// The closing sign is already there: the caret goes past it.
        case step
        /// Written around the selection (or around the caret).
        case wrap(String, String)
    }

    private static let pairs: [String: String] = ["(": ")", "[": "]", "{": "}", "'": "'", "\"": "\"", "`": "`"]

    private static func isWord(_ unit: unichar?) -> Bool {
        guard let unit, let scalar = Unicode.Scalar(unit) else { return unit != nil }
        return CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
    }

    static func pair(for typed: String, selection: NSRange, in text: String) -> Pair {
        let whole = text as NSString
        let end = selection.location + selection.length
        let next = end < whole.length ? whole.character(at: end) : nil
        let nextText = next.map { String(utf16CodeUnits: [$0], count: 1) }
        if selection.length == 0, nextText == typed, pairs.values.contains(typed) { return .step }
        guard let closing = pairs[typed] else { return .plain }
        if selection.length > 0 { return .wrap(typed, closing) }
        // Not before a word, and a quote not after one: it's, or the end of a text.
        if isWord(next) { return .plain }
        let previous = selection.location > 0 ? whole.character(at: selection.location - 1) : nil
        if typed == closing, isWord(previous) || previous.map({ String(utf16CodeUnits: [$0], count: 1) }) == typed { return .plain }
        return .wrap(typed, closing)
    }

    static func isEmptyPair(around caret: Int, in text: String) -> Bool {
        let whole = text as NSString
        guard caret > 0, caret < whole.length else { return false }
        return pairs[whole.substring(with: NSRange(location: caret - 1, length: 1))] == whole.substring(with: NSRange(location: caret, length: 1))
    }

    /// The keyword that ends right before `end` and is not in upper case yet. Not a name after a dot, nor a word in quotes or a comment.
    static func keyword(endingAt end: Int, in text: String, backslashEscapes: Bool) -> NSRange? {
        let whole = text as NSString
        guard let token = SQLScanner.tokens(in: text, backslashEscapes: backslashEscapes).first(where: { $0.range.location + $0.range.length == end }),
            token.kind == .word
        else { return nil }
        let word = whole.substring(with: token.range)
        guard SQLScanner.keywords.contains(word.lowercased()), word != word.uppercased() else { return nil }
        if token.range.location > 0, whole.character(at: token.range.location - 1) == 46 { return nil }
        return token.range
    }

    /// Moves the selected lines one step in or out. `nil` when there is nothing to move: then Tab writes a step.
    static func indentLines(_ text: String, selection: NSRange, step: String, back: Bool) -> TextEdit? {
        let whole = text as NSString
        guard selection.location + selection.length <= whole.length else { return nil }
        guard back || whole.substring(with: selection).contains("\n") else { return nil }
        let range = whole.lineRange(for: selection)
        var body = whole.substring(with: range)
        let endsWithBreak = body.hasSuffix("\n")
        if endsWithBreak { body.removeLast() }
        let width = step == "\t" ? 8 : step.count
        let lines = body.components(separatedBy: "\n").map { line -> String in
            guard back else { return line.isEmpty ? line : step + line }
            if line.hasPrefix("\t") { return String(line.dropFirst()) }
            return String(line.dropFirst(line.prefix(width).prefix { $0 == " " }.count))
        }
        let result = lines.joined(separator: "\n")
        guard result != body else { return nil }
        let length = (result as NSString).length
        let kept = selection.length == 0
            ? NSRange(location: max(range.location, selection.location + length - (body as NSString).length), length: 0)
            : NSRange(location: range.location, length: length)
        return TextEdit(range: range, replacement: result + (endsWithBreak ? "\n" : ""), selection: kept)
    }
}
