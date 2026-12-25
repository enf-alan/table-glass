import Foundation

/// How a chart is drawn from rows: kept with a result, in a comment of its query, and on the Metrics Board.
public struct ChartSpec: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case line = "Line", bar = "Bar", pie = "Pie"
    }

    public var kind = Kind.bar
    /// The column along the bottom, or the names of the slices.
    public var x = ""
    /// The columns drawn, each in its colour. A pie takes the first.
    public var ys: [String] = []
    /// About how many labels stand along the bottom; 0 leaves it to the chart.
    public var labelCount = 0
    /// Of those labels, in degrees: 0, 45 or 90.
    public var rotation = 0
    public var showsGrid = true
    /// Where the vertical axis starts; `nil`: at zero, or where the values need it.
    public var minimum: Double?
    /// Colours instead of the theme's, as "#RRGGBB"; empty ones are the theme's.
    public var colors: [String] = []
    public var showsPieLabels = true
    public var showsPercent = true

    public init() {}

    /// More series than colours that can be told apart are not drawn.
    public static let mostSeries = 5

    /// A chart that suits the rows: the first date or name along the bottom, the first number upwards.
    public static func suggested(for table: ChartTable) -> ChartSpec {
        var spec = ChartSpec()
        let kinds = table.columns.indices.map { table.kind(of: $0) }
        let isKey: (Int) -> Bool = { index in
            let name = table.columns[index].lowercased()
            return name == "id" || name.hasSuffix("_id") || name == "_id"
        }
        let numbers = kinds.indices.filter { kinds[$0] == .number }
        let bottom = kinds.firstIndex(of: .date) ?? kinds.firstIndex(of: .text) ?? kinds.indices.first
        spec.x = bottom.map { table.columns[$0] } ?? ""
        let upwards = numbers.first { $0 != bottom && !isKey($0) } ?? numbers.first { $0 != bottom } ?? numbers.first
        spec.ys = upwards.map { [table.columns[$0]] } ?? []
        spec.kind = bottom.map { kinds[$0] == .date } == true ? .line : .bar
        return spec
    }

    // MARK: The comment of a query

    /// `-- chart: bar, x: status, y: total, orders`: the chart a query asks for, in one of its comments.
    public static func find(in sql: String) -> ChartSpec? {
        for line in sql.split(whereSeparator: \.isNewline) {
            guard let match = line.firstMatch(of: /^\s*(?:--|#|\/\/|\/\*)\s*chart\s*:\s*(.*?)\s*(?:\*\/.*)?$/.ignoresCase()) else { continue }
            var spec = ChartSpec()
            var key = "kind"
            for part in match.1.split(separator: ",") {
                var text = part.trimmingCharacters(in: .whitespaces)
                if let named = text.firstMatch(of: /^(kind|x|y|labels|rotation|grid|min|percent)\s*[:=]\s*(.*)$/.ignoresCase()) {
                    key = named.1.lowercased()
                    text = String(named.2).trimmingCharacters(in: .whitespaces)
                }
                guard !text.isEmpty else { continue }
                switch key {
                case "x": spec.x = text
                case "y": if spec.ys.count < mostSeries { spec.ys.append(text) }
                case "labels": spec.labelCount = Int(text).map { max($0, 0) } ?? 0
                case "rotation": spec.rotation = [0, 45, 90].contains(Int(text) ?? -1) ? Int(text)! : 0
                case "grid": spec.showsGrid = !["off", "no", "false"].contains(text.lowercased())
                case "min": spec.minimum = Double(text)
                case "percent": spec.showsPercent = !["off", "no", "false"].contains(text.lowercased())
                default: if let kind = Kind.allCases.first(where: { $0.rawValue.lowercased() == text.lowercased() }) { spec.kind = kind }
                }
            }
            return spec
        }
        return nil
    }

    /// The comment that gives this chart.
    public var comment: String {
        var text = "-- chart: \(kind.rawValue.lowercased()), x: \(x), y: \(ys.joined(separator: ", "))"
        if labelCount > 0 { text += ", labels: \(labelCount)" }
        if rotation > 0 { text += ", rotation: \(rotation)" }
        if !showsGrid { text += ", grid: off" }
        if let minimum { text += ", min: \(ChartTable.text(minimum))" }
        if !showsPercent { text += ", percent: off" }
        return text
    }
}

/// Rows as a chart reads them.
public struct ChartTable: Sendable {
    public enum Kind: Sendable { case number, date, text }

    public let columns: [String]
    public let types: [String]
    public let rows: [[GridValue]]

    public init(columns: [GridColumn], rows: [[GridValue]]) {
        self.columns = columns.map(\.name)
        types = columns.map(\.typeName)
        self.rows = rows
    }

    public func index(of name: String) -> Int? { columns.firstIndex(of: name) ?? columns.firstIndex { $0.lowercased() == name.lowercased() } }

    /// What the values of a column are, from the first ones that are there.
    public func kind(of index: Int) -> Kind {
        var seen = 0
        var numbers = 0, dates = 0
        for row in rows where row[index] != .null && row[index] != .absent {
            seen += 1
            if Self.number(row[index]) != nil { numbers += 1 } else if Self.date(row[index], type: types[index]) != nil { dates += 1 }
            if seen == 50 { break }
        }
        return seen == 0 ? .text : numbers == seen ? .number : dates == seen ? .date : .text
    }

    public static func number(_ value: GridValue) -> Double? {
        guard case .number(let text) = value, let number = Double(text), number.isFinite else { return nil }
        return number
    }

    public static func date(_ value: GridValue, type: String) -> Date? {
        guard case .moment(let text) = value, text.contains(/^\d{4}-\d{2}-\d{2}/) else { return nil }
        return DateText(text, parts: DateText.parts(ofType: type) ?? .both).date
    }

    /// A number without needless digits.
    public static func text(_ value: Double) -> String {
        value.formatted(.number.precision(.significantDigits(1...12)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
    }
}

/// What a chart draws, worked out from the rows.
public struct ChartData: Equatable, Sendable {
    public struct Point: Equatable, Sendable, Identifiable {
        public var id: Int
        public var series: String
        /// The place along the bottom, in words.
        public var label: String
        /// The same as a number or a date, where the column holds those.
        public var number: Double?
        public var date: Date?
        public var value: Double
    }

    public enum Axis: Equatable, Sendable { case words, numbers, dates }

    public var points: [Point] = []
    public var series: [String] = []
    public var axis = Axis.words
    /// Why there is nothing to draw.
    public var problem: String?
    /// What was left out or added up.
    public var note: String?

    static let mostCategories = 200
    static let mostPoints = 5000

    public static func make(_ spec: ChartSpec, _ table: ChartTable) -> ChartData {
        var made = ChartData()
        func stopped(_ text: String) -> ChartData {
            made.points = []
            made.problem = text
            return made
        }
        guard !table.rows.isEmpty else { return stopped("The result has no rows to draw.") }
        guard !spec.x.isEmpty else { return stopped("Choose a column for the X axis.") }
        guard let x = table.index(of: spec.x) else { return stopped("The result has no column \"\(spec.x)\".") }
        guard !spec.ys.isEmpty else { return stopped("Choose a column with numbers for the Y axis.") }
        var ys: [Int] = []
        for name in spec.ys.prefix(spec.kind == .pie ? 1 : ChartSpec.mostSeries) {
            guard let y = table.index(of: name) else { return stopped("The result has no column \"\(name)\".") }
            guard table.kind(of: y) == .number else { return stopped("\"\(table.columns[y])\" holds no numbers, so it cannot be drawn.") }
            if !ys.contains(y) { ys.append(y) }
        }
        made.series = ys.map { table.columns[$0] }
        let kind = table.kind(of: x)
        // One place alone makes no scale: it stands under its own name.
        if spec.kind == .line, Set(table.rows.lazy.map { $0[x] }.prefix(1000)).count > 1 { made.axis = kind == .date ? .dates : kind == .number ? .numbers : .words }

        var notes: [String] = []
        if spec.kind == .line {
            let shown = table.rows.prefix(mostPoints / ys.count)
            if shown.count < table.rows.count { notes.append("Only the first \(shown.count.formatted()) of \(table.rows.count.formatted()) rows are drawn.") }
            for row in shown {
                let date = made.axis == .dates ? ChartTable.date(row[x], type: table.types[x]) : nil
                let number = made.axis == .numbers ? ChartTable.number(row[x]) : nil
                if made.axis == .dates && date == nil || made.axis == .numbers && number == nil { continue }
                for y in ys {
                    guard let value = ChartTable.number(row[y]) else { continue }
                    made.points.append(Point(id: made.points.count, series: table.columns[y], label: row[x].display, number: number, date: date, value: value))
                }
            }
            // A line goes from left to right, whatever the order of the rows.
            if made.axis == .dates { made.points.sort { $0.date! < $1.date! } }
            if made.axis == .numbers { made.points.sort { $0.number! < $1.number! } }
            if made.axis == .words, Set(shown.map { $0[x].display }).count < shown.count {
                // Two values at one place would draw a line straight up and down.
                made.points = added(made.points)
                notes.append("Rows with the same \(table.columns[x]) are added up.")
            }
        } else {
            var order: [String] = []
            var sums: [String: [Double?]] = [:]
            var repeats = false
            for row in table.rows {
                let label = row[x].display
                if sums[label] == nil {
                    order.append(label)
                    sums[label] = Array(repeating: nil, count: ys.count)
                } else {
                    repeats = true
                }
                for (at, y) in ys.enumerated() {
                    if let value = ChartTable.number(row[y]) { sums[label]![at] = (sums[label]![at] ?? 0) + value }
                }
            }
            if repeats { notes.append("Rows with the same \(table.columns[x]) are added up.") }
            if spec.kind == .pie {
                var slices = order.compactMap { label in sums[label]?[0].map { (label, $0) } }.filter { $0.1 != 0 }
                guard !slices.contains(where: { $0.1 < 0 }) else { return stopped("A pie cannot show negative numbers. Choose a bar chart.") }
                slices.sort { $0.1 > $1.1 }
                if slices.count > ChartSpec.mostSeries {
                    let rest = slices.dropFirst(ChartSpec.mostSeries - 1)
                    slices = Array(slices.prefix(ChartSpec.mostSeries - 1)) + [("Other (\(rest.count))", rest.map(\.1).reduce(0, +))]
                }
                made.series = slices.map(\.0)
                made.points = slices.enumerated().map { Point(id: $0, series: $1.0, label: $1.0, value: $1.1) }
            } else {
                if order.count > mostCategories {
                    notes.append("Only the first \(mostCategories) of \(order.count.formatted()) values of \(table.columns[x]) are drawn.")
                    order = Array(order.prefix(mostCategories))
                }
                for label in order {
                    for (at, y) in ys.enumerated() {
                        if let value = sums[label]?[at] { made.points.append(Point(id: made.points.count, series: table.columns[y], label: label, value: value)) }
                    }
                }
            }
        }
        if made.points.isEmpty { return stopped("There are no numbers to draw in these rows.") }
        if spec.kind != .pie, spec.ys.count > ChartSpec.mostSeries { notes.append("At most \(ChartSpec.mostSeries) columns are drawn.") }
        made.note = notes.isEmpty ? nil : notes.joined(separator: " ")
        return made
    }

    private static func added(_ points: [Point]) -> [Point] {
        var made: [Point] = []
        var places: [String: Int] = [:]
        for point in points {
            let key = point.series + "\u{1}" + point.label
            if let at = places[key] { made[at].value += point.value } else {
                places[key] = made.count
                made.append(point)
            }
        }
        return made
    }

    /// The labels along the bottom that are written, when they are words: evenly spread.
    func shownLabels(_ wanted: Int, room: Int) -> [String] {
        var all: [String] = []
        var seen = Set<String>()
        for point in points where seen.insert(point.label).inserted { all.append(point.label) }
        let most = wanted > 0 ? wanted : room
        guard all.count > most, most > 0 else { return all }
        let step = Int((Double(all.count) / Double(most)).rounded(.up))
        return stride(from: 0, to: all.count, by: step).map { all[$0] }
    }
}
