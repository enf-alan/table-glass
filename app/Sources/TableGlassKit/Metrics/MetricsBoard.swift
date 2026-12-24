import CoreGraphics
import Foundation

/// A canvas of charts, tables and form controls that read from queries.
public struct MetricsBoard: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var created = Date()
    /// Nothing on it can be moved or changed; its controls still work.
    public var isLocked = false
    public var showsGrid = true
    public var showsLinks = true
    public var objects: [BoardObject] = []
    public var links: [BoardLink] = []

    public init(name: String) { self.name = name }

    static let step = 20.0

    public subscript(_ id: UUID) -> BoardObject? {
        get { objects.first { $0.id == id } }
        set {
            guard let at = objects.firstIndex(where: { $0.id == id }) else { return }
            if let newValue { objects[at] = newValue } else {
                objects.remove(at: at)
                links.removeAll { $0.from == id || $0.to == id }
            }
        }
    }

    /// Whether one object can send to another: an event, a value or a connection.
    public func canLink(_ from: UUID, _ to: UUID) -> Bool {
        guard from != to, let sender = self[from], let taker = self[to], sender.kind.sends else { return false }
        if links.contains(BoardLink(from: from, to: to)) { return false }
        return sender.kind == .connection ? taker.usesConnection : taker.kind != .connection
    }

    /// A free place for a new object: at the wanted point, or the next one that covers nothing.
    func freePlace(_ size: CGSize, near point: CGPoint?, within width: Double = 1200) -> CGPoint {
        var at = CGPoint(x: Self.snap(Double(point?.x ?? 40)), y: Self.snap(Double(point?.y ?? 40)))
        guard point == nil else { return at }
        for _ in 0..<400 {
            let box = CGRect(origin: at, size: size).insetBy(dx: -10, dy: -10)
            guard let hit = objects.first(where: { $0.frame.intersects(box) }) else { return at }
            at.x = Self.snap(hit.frame.maxX + 20)
            if at.x > 40, at.x + size.width > width { at = CGPoint(x: 40, y: Self.snap(at.y + 40)) }
        }
        return at
    }

    static func snap(_ value: Double) -> Double { max(0, (value / step).rounded() * step) }

    public enum Direction: Sendable { case leftToRight, topToBottom }

    /// Lays the objects out along the arrows between them.
    public mutating func arrange(_ direction: Direction) {
        // How many arrows lead to an object, at most; a ring of arrows stops at the number of objects.
        var depth = Dictionary(uniqueKeysWithValues: objects.map { ($0.id, 0) })
        for _ in objects {
            for link in links where (depth[link.to] ?? 0) <= (depth[link.from] ?? 0) {
                depth[link.to] = min((depth[link.from] ?? 0) + 1, objects.count)
            }
        }
        let gap = 60.0, across = 1000.0
        var along = 40.0
        for level in Set(depth.values).sorted() {
            var side = 40.0, thickness = 0.0
            for at in objects.indices where depth[objects[at].id] == level {
                let size = objects[at].frame.size
                let length = direction == .leftToRight ? size.height : size.width
                let width = direction == .leftToRight ? size.width : size.height
                if side > 40, side + length > across {
                    along = Self.snap(along + thickness + 20)
                    side = 40
                    thickness = 0
                }
                objects[at].frame.origin = direction == .leftToRight ? CGPoint(x: along, y: side) : CGPoint(x: side, y: along)
                side = Self.snap(side + length + 20 + Self.step / 2 - 1)
                thickness = max(thickness, width)
            }
            along = Self.snap(along + thickness + gap)
        }
    }
}

/// An arrow: what the first object sends, the second one gets.
public struct BoardLink: Codable, Hashable, Sendable {
    public var from: UUID
    public var to: UUID
}

public struct BoardObject: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case table, score, bar, line, pie, exporter, importer, input, dropdown, button, connection

        public var title: String {
            switch self {
            case .table: "Data table"
            case .score: "Scoreboard"
            case .bar: "Bar chart"
            case .line: "Line chart"
            case .pie: "Pie chart"
            case .exporter: "Exporter"
            case .importer: "Importer"
            case .input: "Input field"
            case .dropdown: "Dropdown"
            case .button: "Button"
            case .connection: "Connection"
            }
        }

        var symbol: String {
            switch self {
            case .table: "tablecells"
            case .score: "number"
            case .bar: "chart.bar"
            case .line: "chart.xyaxis.line"
            case .pie: "chart.pie"
            case .exporter: "square.and.arrow.up"
            case .importer: "square.and.arrow.down"
            case .input: "character.cursor.ibeam"
            case .dropdown: "chevron.up.chevron.down"
            case .button: "button.programmable"
            case .connection: "point.3.connected.trianglepath.dotted"
            }
        }

        public var chart: ChartSpec.Kind? {
            switch self {
            case .bar: .bar
            case .line: .line
            case .pie: .pie
            default: nil
            }
        }

        init(_ chart: ChartSpec.Kind) {
            switch chart {
            case .bar: self = .bar
            case .line: self = .line
            case .pie: self = .pie
            }
        }

        /// Shows the rows of its query.
        public var showsRows: Bool { self == .table || self == .score || chart != nil }
        /// Has a connection point that arrows start from.
        public var sends: Bool { [.input, .dropdown, .button, .connection].contains(self) }
        public var holdsValue: Bool { self == .input || self == .dropdown }

        var size: CGSize {
            switch self {
            case .table: CGSize(width: 480, height: 280)
            case .bar, .line, .pie: CGSize(width: 440, height: 280)
            case .score: CGSize(width: 220, height: 140)
            // Room for what it did or why it did not.
            case .exporter, .importer: CGSize(width: 260, height: 120)
            default: CGSize(width: 220, height: 80)
            }
        }

        static let smallest = CGSize(width: 140, height: 60)
    }

    /// When an object that shows rows reads them again.
    public enum Refresh: Codable, Hashable, Sendable {
        case never, onEvent, every(Int)

        static let seconds = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800]
        static let all: [Refresh] = [.never, .onEvent] + seconds.map { .every($0) }

        public var title: String {
            switch self {
            case .never: "Do not auto refresh"
            case .onEvent: "Refresh on Event"
            case .every(let count):
                count < 60 ? "Every \(count == 1 ? "second" : "\(count) seconds")" : "Every \(count == 60 ? "minute" : "\(count / 60) minutes")"
            }
        }
    }

    /// When an input field or a dropdown sends its value.
    public enum Submit: String, Codable, Sendable {
        case enter = "Submit on Enter"
        case endEditing = "Submit on End Editing"
        case valueChange = "Submit on Value Change"
        case onEvent = "Submit on Event"

        static func choices(_ kind: Kind) -> [Submit] { kind == .dropdown ? [.valueChange, .onEvent] : [.enter, .endEditing, .onEvent] }
    }

    public var id = UUID()
    public var kind: Kind
    public var frame: CGRect
    public var label: String
    public var query = ""
    public var refresh = Refresh.never
    public var chart = ChartSpec()
    /// The columns a scoreboard shows; empty: the first and the second one.
    public var score = ""
    public var detail = ""
    /// The variable of an input field or a dropdown, and the value it starts with.
    public var variable = ""
    public var value = ""
    public var submit = Submit.enter
    /// The fixed values of a dropdown, one on each line; with a query they are read from it.
    public var choices = ""
    public var readsChoices = false
    public var format = ExportFormatName.csv
    /// The table an SQL export inserts into, or an import adds to.
    public var table = ""
    public var importKind = ImportName.csv
    /// The saved connection another object uses, with its name for a Mac that does not have it.
    public var connectionID: UUID?
    public var connectionName = ""
    public var database = ""

    public enum ExportFormatName: String, Codable, CaseIterable, Sendable { case csv = "CSV", json = "JSON", sql = "SQL", excel = "Excel" }
    public enum ImportName: String, Codable, CaseIterable, Sendable { case csv = "CSV", json = "JSON", sql = "SQL" }

    public init(_ kind: Kind, at place: CGPoint = CGPoint(x: 40, y: 40)) {
        self.kind = kind
        frame = CGRect(origin: place, size: kind.size)
        label = kind.title
        if let chart = kind.chart { self.chart.kind = chart }
        switch kind {
        case .input: variable = "input"
        case .dropdown:
            variable = "dropdown"
            submit = .valueChange
        default: break
        }
    }

    /// Whether its query is sent to a database.
    public var hasQuery: Bool { kind.showsRows || kind == .exporter || (kind == .dropdown && readsChoices) }
    var usesConnection: Bool { kind.showsRows || kind == .exporter || kind == .importer || kind == .dropdown }

    /// What tells it apart from the others in a question or a list.
    public var title: String { label.trimmingCharacters(in: .whitespaces).isEmpty ? kind.title : label }

    /// Short facts for the question before it is deleted.
    var facts: String {
        var facts = [kind.title]
        if hasQuery, !query.isEmpty { facts.append(String(SQLScanner.oneLine(query).prefix(120))) }
        if kind.holdsValue, !variable.isEmpty { facts.append("$" + variable) }
        if kind == .connection, !connectionName.isEmpty { facts.append(connectionName) }
        if kind == .importer, !table.isEmpty { facts.append("into \(table)") }
        return facts.joined(separator: "\n")
    }

    /// The fixed values, or those of the first column of its rows.
    func options(_ rows: [[GridValue]]) -> [String] {
        var seen = Set<String>()
        let all = readsChoices
            ? rows.compactMap(\.first).filter { $0 != .null }.map(\.display)
            : choices.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return all.filter { seen.insert($0).inserted }
    }
}

/// How a query on a board is made ready to send.
public enum BoardQuery {
    /// Puts the values in the place of their `$` variables, as they were typed. In quoted text the quote
    /// itself is doubled, so a name like O'Brien stays one value.
    public static func fill(_ query: String, _ values: [String: String], language: QueryLanguage, backslashEscapes: Bool) -> String {
        let places = QueryParameters.places(in: query, format: .dollar, insideQuotes: true, backslashEscapes: backslashEscapes).filter { values[$0.name] != nil }
        guard !places.isEmpty else { return query }
        let quoted = language == .sql ? SQLScanner.tokens(in: query, backslashEscapes: backslashEscapes).filter { $0.kind == .string }.map(\.range) : []
        let text = NSMutableString(string: query)
        for place in places.reversed() {
            var value = values[place.name] ?? ""
            if let around = quoted.first(where: { NSIntersectionRange($0, place.range).length > 0 }) {
                if backslashEscapes { value = value.replacingOccurrences(of: "\\", with: "\\\\") }
                let quote = (query as NSString).substring(with: NSRange(location: around.location, length: 1))
                if quote == "'" || quote == "\"" { value = value.replacingOccurrences(of: quote, with: quote + quote) }
            }
            text.replaceCharacters(in: place.range, with: value)
        }
        return text as String
    }

    /// Variables that nothing on the board gives a value to.
    public static func missing(_ query: String, _ values: [String: String], language: QueryLanguage) -> [String] {
        guard language == .sql else { return [] }
        var seen = Set<String>()
        return QueryParameters.places(in: query, format: .dollar, insideQuotes: true).map(\.name).filter { values[$0] == nil && seen.insert($0).inserted }
    }

    private static let writes: Set<String> = [
        "insert", "update", "delete", "merge", "replace", "into", "create", "alter", "drop", "truncate", "grant", "revoke", "call", "do", "set", "copy", "load",
        "vacuum", "attach", "detach", "reindex", "refresh", "lock", "rename", "import", "execute",
    ]
    private static let reads: Set<String> = ["select", "with", "show", "explain", "values", "table", "describe", "desc"]

    /// Whether a statement surely only reads. A board runs others only when someone asks for it, never by itself.
    public static func onlyReads(_ statement: String, language: QueryLanguage, backslashEscapes: Bool = false) -> Bool {
        guard language == .sql else { return SafeGate.isReadOnly(statement, language: language) }
        let text = statement as NSString
        // Words outside quotes and comments. "replace(" is a function that reads.
        let tokens = SQLScanner.tokens(in: statement, backslashEscapes: backslashEscapes)
        // MySQL and MariaDB run what is in "/*! ... */" and "/*M! ... */".
        if tokens.contains(where: { $0.kind == .comment && ["/*!", "/*M!"].contains(where: text.substring(with: $0.range).hasPrefix) }) { return false }
        let words = tokens
            .filter { $0.kind != .comment && $0.kind != .string && $0.kind != .quotedName }
            .map { token in
                let next = NSMaxRange(token.range)
                let isCall = next < text.length && text.substring(with: NSRange(location: next, length: 1)) == "("
                return (word: text.substring(with: token.range).lowercased(), isCall: isCall)
            }
        guard let first = words.first?.word, reads.contains(first) else { return false }
        return !words.dropFirst().contains { writes.contains($0.word) && !($0.isCall && $0.word == "replace") }
    }

    static func statements(_ text: String, _ runner: QueryRunning) -> [String] {
        if runner.splitsByLine { return RedisText.commandLines(in: text) }
        let ranges = runner.statementRanges(in: text) ?? SQLScanner.statements(in: text, backslashEscapes: runner.usesBackslashEscapes)
        return ranges.map { (text as NSString).substring(with: $0) }
    }
}

/// The boards of this Mac: a file for each.
@MainActor
@Observable
public final class MetricsStore {
    public private(set) var boards: [MetricsBoard] = []
    /// The last thing that went wrong with a file.
    public var problem: String?
    @ObservationIgnored public let folder: URL
    static let fileExtension = "tableglassboard"

    public init(folder: URL) {
        self.folder = folder
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var unread = 0
        for file in files where file.pathExtension == "json" {
            if let board = try? Self.read(file) { boards.append(board) } else { unread += 1 }
        }
        boards.sort { ($0.created, $0.name) < ($1.created, $1.name) }
        if unread > 0 { problem = "\(unread) board\(unread == 1 ? "" : "s") could not be read. The files are still in \(folder.path)." }
    }

    private static func read(_ file: URL) throws -> MetricsBoard { try JSONDecoder().decode(MetricsBoard.self, from: Data(contentsOf: file)) }

    private static func write(_ board: MetricsBoard, to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(board).write(to: file, options: .atomic)
    }

    private func file(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }

    public subscript(_ id: UUID?) -> MetricsBoard? { boards.first { $0.id == id } }

    /// Keeps a new or changed board.
    public func save(_ board: MetricsBoard) {
        if let at = boards.firstIndex(where: { $0.id == board.id }) { boards[at] = board } else { boards.append(board) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Self.write(board, to: file(board.id))
        } catch {
            problem = "“\(board.name)” could not be saved: \(error.localizedDescription)"
        }
    }

    func freeName(_ wanted: String) -> String {
        var name = wanted, number = 2
        while boards.contains(where: { $0.name == name }) {
            name = "\(wanted) \(number)"
            number += 1
        }
        return name
    }

    @discardableResult
    public func make(_ name: String = "Board") -> MetricsBoard {
        let board = MetricsBoard(name: freeName(name))
        save(board)
        return board
    }

    public func rename(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, var board = self[id], board.name != name else { return }
        board.name = name
        save(board)
    }

    @discardableResult
    public func duplicate(_ id: UUID) -> MetricsBoard? {
        guard var board = self[id] else { return nil }
        board.id = UUID()
        board.created = Date()
        board.name = freeName(board.name + " copy")
        save(board)
        return board
    }

    public func delete(_ id: UUID) {
        do {
            if FileManager.default.fileExists(atPath: file(id).path) { try FileManager.default.removeItem(at: file(id)) }
            boards.removeAll { $0.id == id }
        } catch {
            problem = "The board could not be deleted: \(error.localizedDescription)"
        }
    }

    public func export(_ id: UUID, to file: URL) {
        guard let board = self[id] else { return }
        do { try Self.write(board, to: file) } catch { problem = "The board could not be exported: \(error.localizedDescription)" }
    }

    @discardableResult
    public func importBoard(_ file: URL) -> MetricsBoard? {
        guard var board = try? Self.read(file) else {
            problem = "\(file.lastPathComponent) is not a TableGlass metrics board."
            return nil
        }
        board.id = UUID()
        board.created = Date()
        board.name = freeName(board.name)
        // Arrows to objects that are not there would do nothing.
        let known = Set(board.objects.map(\.id))
        board.links.removeAll { !known.contains($0.from) || !known.contains($0.to) }
        save(board)
        return board
    }
}
