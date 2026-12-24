import Foundation

/// One of several carets in the editor: where its selection began and where it stands.
struct Caret: Equatable, Sendable {
    var anchor: Int
    var head: Int

    init(_ at: Int) { (anchor, head) = (at, at) }
    init(_ range: NSRange) { (anchor, head) = (range.location, range.location + range.length) }

    var range: NSRange { NSRange(location: min(anchor, head), length: abs(head - anchor)) }
}

/// What several carets do together, worked out on plain text.
enum EditorCarets {
    enum Move: Equatable {
        case left, right, up, down, wordLeft, wordRight, lineStart, lineEnd
    }

    static func isWord(_ text: NSString, _ index: Int) -> Bool {
        guard index >= 0, index < text.length else { return false }
        // Half of a character outside the basic plane counts as a letter.
        guard let scalar = Unicode.Scalar(text.character(at: index)) else { return true }
        return CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
    }

    static func lineStart(_ text: NSString, _ index: Int) -> Int {
        var at = min(index, text.length)
        while at > 0, text.character(at: at - 1) != 10 { at -= 1 }
        return at
    }

    /// The place of the line break, or the end of the text.
    static func lineEnd(_ text: NSString, _ index: Int) -> Int {
        var at = min(index, text.length)
        while at < text.length, text.character(at: at) != 10 { at += 1 }
        return at
    }

    static func target(_ move: Move, from index: Int, in text: NSString) -> Int {
        let at = min(max(index, 0), text.length)
        switch move {
        case .left: return at > 0 ? text.rangeOfComposedCharacterSequence(at: at - 1).location : 0
        case .right:
            guard at < text.length else { return at }
            let next = text.rangeOfComposedCharacterSequence(at: at)
            return next.location + next.length
        case .up, .down:
            let start = lineStart(text, at)
            let column = at - start
            let other: Int
            if move == .up {
                guard start > 0 else { return 0 }
                other = lineStart(text, start - 1)
            } else {
                let end = lineEnd(text, at)
                guard end < text.length else { return text.length }
                other = end + 1
            }
            return min(other + column, lineEnd(text, other))
        case .wordLeft:
            var place = at
            while place > 0, !isWord(text, place - 1) { place -= 1 }
            while place > 0, isWord(text, place - 1) { place -= 1 }
            return place
        case .wordRight:
            var place = at
            while place < text.length, !isWord(text, place) { place += 1 }
            while place < text.length, isWord(text, place) { place += 1 }
            return place
        case .lineStart: return lineStart(text, at)
        case .lineEnd: return lineEnd(text, at)
        }
    }

    static func moved(_ carets: [Caret], _ move: Move, extending: Bool, in text: NSString) -> [Caret] {
        merged(carets.map { caret in
            var caret = caret
            if !extending, caret.range.length > 0, move == .left || move == .right {
                // An arrow leaves the selection at its end on that side.
                return Caret(move == .left ? caret.range.location : caret.range.location + caret.range.length)
            }
            caret.head = target(move, from: caret.head, in: text)
            if !extending { caret.anchor = caret.head }
            return caret
        })
    }

    /// In the order of the text; carets that met are one.
    static func merged(_ carets: [Caret]) -> [Caret] {
        var result: [Caret] = []
        for caret in carets.sorted(by: { ($0.range.location, $0.range.length) < ($1.range.location, $1.range.length) }) {
            if let last = result.last {
                let end = last.range.location + last.range.length
                if caret.range.location < end || caret.range == last.range || (caret.range.location == end && (caret.range.length == 0 || last.range.length == 0)) {
                    let joined = NSUnionRange(last.range, caret.range)
                    result[result.count - 1] = Caret(joined)
                    continue
                }
            }
            result.append(caret)
        }
        return result
    }

    /// One caret more, above the first or below the last, in the same column.
    static func addingLine(_ carets: [Caret], up: Bool, in text: NSString) -> [Caret] {
        guard let edge = up ? carets.first : carets.last else { return carets }
        let next = target(up ? .up : .down, from: edge.head, in: text)
        // No line there: the caret would only go to the end of the same line.
        guard lineStart(text, next) != lineStart(text, edge.head) else { return carets }
        return merged(carets + [Caret(next)])
    }

    /// The same columns of every line between two places, as an ⌥-drag marks them.
    static func block(from start: Int, to end: Int, in text: NSString) -> [Caret] {
        let (from, to) = (min(start, text.length), min(end, text.length))
        let columns = (from - lineStart(text, from), to - lineStart(text, to))
        var result: [Caret] = []
        var line = lineStart(text, min(from, to))
        let lastLine = lineStart(text, max(from, to))
        while true {
            let length = lineEnd(text, line) - line
            var caret = Caret(line + min(columns.0, length))
            caret.head = line + min(columns.1, length)
            // A line that ends before the block has nothing in it.
            if length >= min(columns.0, columns.1) { result.append(caret) }
            if line >= lastLine { break }
            line += length + 1
        }
        return result
    }

    /// ⌘D: the next place of the text that the last caret has selected, from there on and then from the top.
    static func nextOccurrence(after carets: [Caret], wholeWords: Bool, in text: String) -> NSRange? {
        guard let last = carets.last, last.range.length > 0 else { return nil }
        let whole = text as NSString
        let word = whole.substring(with: last.range)
        let places: [NSRange]
        if wholeWords {
            places = EditorTextView.occurrences(of: word, in: text)
        } else {
            var found: [NSRange] = []
            var from = 0
            while from < whole.length {
                let range = whole.range(of: word, options: [], range: NSRange(location: from, length: whole.length - from))
                if range.location == NSNotFound { break }
                found.append(range)
                from = range.location + range.length
            }
            places = found
        }
        let free = places.filter { place in !carets.contains { NSIntersectionRange($0.range, place).length > 0 } }
        return free.first { $0.location > last.range.location } ?? free.first
    }
}
