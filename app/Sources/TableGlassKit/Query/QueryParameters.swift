import Foundation
import Observation

/// How a named parameter is written in a statement.
public enum QueryParameterFormat: String, CaseIterable, Sendable {
    case colon, percent, question, dollarBraces, dollar, doubleBraces

    /// The format with a name in it, as the settings list it.
    public var label: String {
        switch self {
        case .colon: ":name"
        case .percent: "%name%"
        case .question: "?"
        case .dollarBraces: "${name}"
        case .dollar: "$name"
        case .doubleBraces: "{{name}}"
        }
    }

    public var example: String {
        "SELECT * FROM users WHERE id = \(self == .question ? "?" : label.replacingOccurrences(of: "name", with: "id"))"
    }

    fileprivate var pattern: String {
        switch self {
        // Not a cast (a::int), not the end of a slice (a[1:n]).
        case .colon: #"(?<![:\w\]]):([A-Za-z_]\w*)"#
        case .percent: #"(?<!\w)%([A-Za-z_]\w*)%"#
        case .question: #"(?<![?@\w])\?(?![?|&])"#
        case .dollarBraces: #"\$\{\s*([A-Za-z_]\w*)\s*\}"#
        case .dollar: #"(?<![\w$])\$([A-Za-z_]\w*)(?![\w$])"#
        case .doubleBraces: #"\{\{\s*([A-Za-z_]\w*)\s*\}\}"#
        }
    }
}

/// Finds the parameters of a statement and puts values in their place.
public enum QueryParameters {
    public struct Place: Equatable, Sendable {
        public let range: NSRange
        public let name: String
    }

    /// Comments never hold parameters; quoted text only when asked for.
    public static func places(in sql: String, format: QueryParameterFormat, insideQuotes: Bool = false, backslashEscapes: Bool = false) -> [Place] {
        guard let pattern = try? NSRegularExpression(pattern: format.pattern) else { return [] }
        let text = sql as NSString
        let matches = pattern.matches(in: sql, range: NSRange(location: 0, length: text.length))
        guard !matches.isEmpty else { return [] }
        let closed = SQLScanner.tokens(in: sql, backslashEscapes: backslashEscapes).filter {
            $0.kind == .comment || (!insideQuotes && ($0.kind == .string || $0.kind == .quotedName))
        }.map(\.range)
        let open = matches.filter { match in !closed.contains { NSIntersectionRange($0, match.range).length > 0 } }
        return open.enumerated().map { position, match in
            Place(range: match.range, name: format == .question ? "\(position + 1)" : text.substring(with: match.range(at: 1)))
        }
    }

    /// The statement with each value written where its parameter stood. A parameter without a value stays.
    public static func fill(_ sql: String, places: [Place], values: [String: String]) -> String {
        let text = NSMutableString(string: sql)
        for place in places.reversed() {
            if let value = values[place.name] { text.replaceCharacters(in: place.range, with: value) }
        }
        return text as String
    }
}

/// The Variables window: a line for each parameter of what is about to run.
@MainActor
@Observable
public final class QueryVariables: Identifiable {
    public struct Line: Identifiable, Equatable {
        public let name: String
        public var value: String
        public var id: String { name }
    }

    public nonisolated let id = UUID()
    public var lines: [Line]
    @ObservationIgnored private var answer: (([String: String]?) -> Void)?

    init(names: [String], remembered: [String: String], answer: @escaping ([String: String]?) -> Void) {
        lines = names.map { Line(name: $0, value: remembered[$0] ?? "") }
        self.answer = answer
    }

    /// Every line needs a value: with nothing in its place the statement would be broken.
    public var isComplete: Bool { lines.allSatisfy { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty } }

    public func apply() {
        guard isComplete else { return }
        finish(Dictionary(lines.map { ($0.name, $0.value) }, uniquingKeysWith: { a, _ in a }))
    }

    public func cancel() { finish(nil) }

    /// "Cleanup": empties the lines; the values remembered for them are forgotten.
    public func cleanUp(_ settings: EditorSettings) {
        settings.parameterValues = [:]
        for index in lines.indices { lines[index].value = "" }
    }

    private func finish(_ values: [String: String]?) {
        let answer = answer
        self.answer = nil
        answer?(values)
    }
}
