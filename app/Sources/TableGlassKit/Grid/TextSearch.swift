import Foundation

/// How a text is looked for in values: in the grid's search bar, the jump bar and the row detail sidebar.
public struct TextSearch: Equatable, Sendable {
    public enum Mode: String, CaseIterable, Sendable {
        /// The letters in their order, others may stand between them.
        case loose = "Loose"
        case contains = "Contains"
        case notContains = "Does not contain"
        case prefix = "Has prefix"
        case suffix = "Has suffix"
    }

    public var text = ""
    public var mode = Mode.contains
    public var matchesCase = false
    public var wholeWord = false
    public var isRegex = false

    public init(text: String = "", mode: Mode = .contains) {
        self.text = text
        self.mode = mode
    }

    /// Why the text cannot be looked for: a regular expression that is not one.
    public var problem: String? {
        guard isRegex, !text.isEmpty else { return nil }
        do {
            _ = try NSRegularExpression(pattern: text)
            return nil
        } catch {
            return "\"\(text)\" is not a regular expression."
        }
    }

    /// The search as one expression; `nil` when there is nothing to look for.
    /// Building it once and matching many values with it is what makes a page fast to search.
    public func matcher() -> Matcher? {
        guard !text.isEmpty else { return nil }
        var pattern: String
        if isRegex {
            pattern = "(?:\(text))"
        } else if mode == .loose {
            pattern = text.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "[\\s\\S]*?")
        } else {
            pattern = NSRegularExpression.escapedPattern(for: text)
        }
        // \b beside a sign would ask for a letter there, so the sides are looked at one by one.
        if wholeWord { pattern = "(?<![\\p{L}\\p{N}_])\(pattern)(?![\\p{L}\\p{N}_])" }
        if mode == .prefix { pattern = "\\A" + pattern }
        if mode == .suffix { pattern += "\\z" }
        guard let expression = try? NSRegularExpression(pattern: pattern, options: matchesCase ? [] : [.caseInsensitive]) else { return nil }
        return Matcher(expression: expression, negated: mode == .notContains, isRegex: isRegex)
    }

    public struct Matcher: @unchecked Sendable {
        let expression: NSRegularExpression
        let negated: Bool
        let isRegex: Bool

        public func matches(_ value: String) -> Bool {
            (expression.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil) != negated
        }

        /// The value with every match replaced. `$1` stands for a group only in a regular expression.
        public func replacing(in value: String, with new: String) -> String {
            guard !negated else { return value }
            return expression.stringByReplacingMatches(
                in: value, range: NSRange(value.startIndex..., in: value),
                withTemplate: isRegex ? new : NSRegularExpression.escapedTemplate(for: new)
            )
        }
    }
}
