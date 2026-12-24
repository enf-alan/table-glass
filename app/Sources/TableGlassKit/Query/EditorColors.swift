import Foundation

/// The editor's font without its size, and the height of its lines.
struct EditorFont: Equatable {
    var family = ""
    var lineHeight = 1.0

    @MainActor static var chosen: EditorFont {
        EditorFont(family: FontSettings.shared.editorFont, lineHeight: FontSettings.shared.editorLineHeight)
    }
}

/// Which colour of the theme a part of the text has.
enum EditorColors {
    static func word(_ range: NSRange, in text: NSString, sql: Bool) -> ThemeColor {
        if sql, SQLScanner.keywords.contains(text.substring(with: range).lowercased()) { return .keyword }
        let end = range.location + range.length
        return end < text.length && text.character(at: end) == 40 ? .function : .identifier
    }

    static func quoted(_ first: unichar) -> ThemeColor {
        switch first {
        case 96: .backtickQuoted
        case 91: .bracketQuoted
        default: .doubleQuoted
        }
    }

    /// A name before a colon, as in `{ name: 1 }`.
    static func isKey(endingAt end: Int, in text: NSString) -> Bool {
        var index = end
        while index < text.length, text.character(at: index) == 32 { index += 1 }
        return index < text.length && text.character(at: index) == 58
    }

    /// How far the partner of a bracket is looked for.
    private static let reach = 100_000

    /// The bracket before or after the caret with its partner; empty when there is none.
    static func bracketPair(at caret: Int, in text: NSString) -> [Int] {
        let open: [unichar] = [40, 91, 123], close: [unichar] = [41, 93, 125]
        for place in [caret - 1, caret] where place >= 0 && place < text.length {
            let sign = text.character(at: place)
            if let kind = open.firstIndex(of: sign) {
                var depth = 0
                for index in place..<min(text.length, place + reach) {
                    let other = text.character(at: index)
                    if other == sign { depth += 1 } else if other == close[kind] { depth -= 1 }
                    if depth == 0 { return [place, index] }
                }
            } else if let kind = close.firstIndex(of: sign) {
                var depth = 0
                for index in stride(from: place, through: max(0, place - reach), by: -1) {
                    let other = text.character(at: index)
                    if other == sign { depth += 1 } else if other == open[kind] { depth -= 1 }
                    if depth == 0 { return [index, place] }
                }
            }
        }
        return []
    }
}
