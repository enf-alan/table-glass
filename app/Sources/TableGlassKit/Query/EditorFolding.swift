import Foundation

/// Which parts of the editor's text can be folded: what is in brackets over several lines, long comments,
/// and whole statements.
enum EditorFolding {
    struct Region: Equatable, Sendable {
        /// The characters that are hidden while the region is folded.
        var hidden: NSRange
        /// Where the line starts that keeps showing.
        var line: Int
    }

    /// At most one region per line: the one that hides the most.
    static func regions(in text: String, sql: Bool, backslashEscapes: Bool) -> [Region] {
        let whole = text as NSString
        var found: [Int: Region] = [:]
        func add(from: Int, to: Int) {
            guard to > from, whole.range(of: "\n", options: [], range: NSRange(location: from, length: to - from)).location != NSNotFound else { return }
            let line = EditorCarets.lineStart(whole, from)
            if let old = found[line], old.hidden.length >= to - from { return }
            found[line] = Region(hidden: NSRange(location: from, length: to - from), line: line)
        }
        var open: [(sign: unichar, at: Int)] = []
        let pairs: [unichar: unichar] = [41: 40, 93: 91, 125: 123]
        func scan(_ from: Int, _ to: Int) {
            var index = from
            while index < to {
                let sign = whole.character(at: index)
                if pairs.values.contains(sign) {
                    open.append((sign, index))
                } else if let opening = pairs[sign], let place = open.lastIndex(where: { $0.sign == opening }) {
                    add(from: open[place].at + 1, to: index)
                    open.removeSubrange(place...)
                }
                index += 1
            }
        }
        var cursor = 0
        for token in SQLScanner.tokens(in: text, backslashEscapes: backslashEscapes) {
            scan(cursor, token.range.location)
            cursor = token.range.location + token.range.length
            if token.kind == .comment, whole.substring(with: token.range).hasPrefix("/*") {
                add(from: token.range.location + 2, to: max(token.range.location + 2, cursor - 2))
            }
        }
        scan(cursor, whole.length)
        if sql {
            for statement in SQLScanner.statements(in: text, backslashEscapes: backslashEscapes) {
                add(from: EditorCarets.lineEnd(whole, statement.location), to: statement.location + statement.length)
            }
        }
        return found.values.sorted { $0.line < $1.line }
    }

    /// The folded parts after a change of the text: those behind it move, one that was touched opens.
    static func shifted(_ folded: [NSRange], edited: NSRange, delta: Int) -> [NSRange] {
        let oldEnd = edited.location + edited.length - delta
        return folded.compactMap { range in
            if range.location >= oldEnd { return NSRange(location: range.location + delta, length: range.length) }
            return range.location + range.length <= edited.location ? range : nil
        }
    }
}
