import Foundation
import Observation

/// One table open in a tab: the page of rows on screen, its order and where it is in the table.
@MainActor
@Observable
public final class TableGridModel {
    public static let standardLimit = 300

    public let table: String
    public let schema: String?

    public private(set) var columns: [GridColumn] = []
    public private(set) var rows: [[GridValue]] = []
    public private(set) var sorts: [GridSort] = []
    public private(set) var limit = TableGridModel.standardLimit
    public private(set) var offset = 0
    /// Rows in the whole table; `nil` while it is not known.
    public private(set) var total: Int?
    public private(set) var isLoading = false
    /// True until the first page has arrived or failed.
    public private(set) var isFirstLoad = true
    public private(set) var error: String?
    /// Goes up each time new rows or columns arrive, so the table view knows to redraw.
    public private(set) var revision = 0

    public var selectedRows = IndexSet()

    // The filter bar.
    public var showsFilterBar = false
    public var filterLines: [FilterLine] = []
    /// The conditions the rows on screen were read with.
    public private(set) var appliedFilters: [GridFilter] = []
    /// The lines those conditions came from; their button reads "Applied".
    public private(set) var appliedLineIDs: Set<UUID> = []
    /// Those lines as they were when applied, to tell when one was changed since.
    @ObservationIgnored private var appliedLines: [UUID: FilterLine] = [:]
    /// Why the filter could not be applied.
    public private(set) var filterProblem: String?
    /// The line whose value field should take the keyboard.
    public var focusedLineID: UUID?
    public private(set) var hiddenColumns: Set<String> = []

    // The page settings popover.
    public var showsPageSettings = false
    public var limitText = ""
    public var offsetText = ""
    public private(set) var pageError: String?

    @ObservationIgnored private let browser: TableBrowsing
    @ObservationIgnored private var attempt = 0
    /// True when the rows should be counted again; the old count stays on screen until then.
    @ObservationIgnored private var countIsStale = false

    public init(table: String, schema: String?, browser: TableBrowsing) {
        self.table = table
        self.schema = schema
        self.browser = browser
    }

    public var visibleColumns: [(index: Int, column: GridColumn)] {
        columns.enumerated().filter { !hiddenColumns.contains($0.element.name) }.map { (index: $0.offset, column: $0.element) }
    }

    // MARK: Loading

    /// Reads the current page, and the row count when it is not known yet.
    public func load() async {
        attempt += 1
        let mine = attempt
        isLoading = true
        error = nil
        do {
            let page = try await browser.fetchPage(table: table, schema: schema, filters: appliedFilters, sorts: sorts, limit: limit, offset: offset)
            guard mine == attempt else { return }
            columns = page.columns
            rows = page.rows
            hiddenColumns.formIntersection(Set(page.columns.map(\.name)))
            selectedRows = IndexSet()
            revision += 1
            isLoading = false
            isFirstLoad = false
            if total == nil || countIsStale {
                let count = try? await browser.countRows(table: table, schema: schema, filters: appliedFilters)
                guard mine == attempt else { return }
                total = count
                countIsStale = false
            }
        } catch {
            guard mine == attempt else { return }
            isLoading = false
            isFirstLoad = false
            self.error = error.localizedDescription
        }
    }

    /// Reads the page again, and counts the rows again.
    public func reload() async {
        countIsStale = true
        await load()
    }

    // MARK: Pages

    public var canGoBack: Bool { offset > 0 && !isLoading }

    public var canGoForward: Bool {
        guard !isLoading else { return false }
        if let total { return offset + limit < total }
        return rows.count == limit
    }

    public func nextPage() async {
        guard canGoForward else { return }
        offset += limit
        await load()
    }

    public func previousPage() async {
        guard canGoBack else { return }
        offset = max(0, offset - limit)
        await load()
    }

    public func openPageSettings() {
        limitText = String(limit)
        offsetText = String(offset)
        pageError = nil
        showsPageSettings = true
    }

    /// "Go" in the page settings. Returns whether the numbers were accepted.
    @discardableResult
    public func applyPageSettings() async -> Bool {
        guard let newLimit = Int(limitText.trimmingCharacters(in: .whitespaces)), (1...100_000).contains(newLimit) else {
            pageError = "Limit must be a whole number from 1 to 100,000."
            return false
        }
        guard let newOffset = Int(offsetText.trimmingCharacters(in: .whitespaces)), newOffset >= 0 else {
            pageError = "Offset must be a whole number, 0 or more."
            return false
        }
        pageError = nil
        showsPageSettings = false
        limit = newLimit
        offset = newOffset
        await load()
        return true
    }

    /// Such as "Rows 1–300 of 1,000", "No rows" or "Row 301–450".
    public var countText: String {
        if isFirstLoad { return "Loading…" }
        if error != nil, columns.isEmpty { return "" }
        let all = total.map { Self.grouped($0) }
        guard !rows.isEmpty else {
            if let total, total > 0 {
                return "No rows on this page · \(Self.grouped(total)) \(appliedFilters.isEmpty ? "in the table" : "match the filter")"
            }
            return appliedFilters.isEmpty ? "No rows" : "No rows match the filter"
        }
        let range = "\(Self.grouped(offset + 1))–\(Self.grouped(offset + rows.count))"
        return all.map { "Rows \(range) of \($0)" } ?? "Rows \(range) · counting…"
    }

    private static func grouped(_ number: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: number)) ?? String(number)
    }

    // MARK: Filters

    /// One line of the filter bar.
    public struct FilterLine: Identifiable, Equatable, Sendable {
        public let id: UUID
        /// Lines that are not checked are left out by "Apply All".
        public var isOn = true
        /// The column's name; `nil` for a condition written by hand ("Raw SQL").
        public var column: String?
        public var op: GridFilterOperator = .equal
        public var value = ""
        /// The upper end of BETWEEN.
        public var secondValue = ""

        public init(id: UUID = UUID(), column: String?) {
            self.id = id
            self.column = column
        }

        /// The condition of this line, or why it cannot be used.
        public func filter() throws -> GridFilter {
            guard let column else {
                let sql = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !sql.isEmpty else { throw FilterProblem("Type the condition for the Raw SQL line.") }
                return GridFilter(.rawSQL(sql))
            }
            switch op {
            case .isNull, .isNotNull:
                return GridFilter(.compare(column: column, op, values: []))
            case .between, .notBetween:
                guard !value.isEmpty, !secondValue.isEmpty else {
                    throw FilterProblem("\(op.rawValue) on \(column) needs two values.")
                }
                return GridFilter(.compare(column: column, op, values: [value, secondValue]))
            case .inList, .notInList:
                let items = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                guard !items.isEmpty else { throw FilterProblem("\(op.rawValue) on \(column) needs a list of values, separated by commas.") }
                return GridFilter(.compare(column: column, op, values: items))
            default:
                return GridFilter(.compare(column: column, op, values: [value]))
            }
        }
    }

    public struct FilterProblem: LocalizedError, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    /// True while the rows on screen are filtered by this line as it reads now.
    public func isApplied(_ line: FilterLine) -> Bool {
        guard appliedLineIDs.contains(line.id), var applied = appliedLines[line.id] else { return false }
        applied.isOn = line.isOn
        return applied == line
    }

    /// Shows or hides the filter bar. A hidden bar keeps its lines and the filter stays in effect.
    public func toggleFilterBar() {
        showsFilterBar.toggle()
        if showsFilterBar, filterLines.isEmpty {
            filterLines = [FilterLine(column: columns.first?.name)]
        }
        filterProblem = nil
    }

    /// Opens the filter bar with a line for this column, ready for its value.
    public func startFilter(on column: String) {
        if let index = filterLines.firstIndex(where: { $0.column == column && $0.value.isEmpty && !appliedLineIDs.contains($0.id) }) {
            focusedLineID = filterLines[index].id
        } else if filterLines.count == 1, filterLines[0].value.isEmpty, appliedLineIDs.isEmpty, filterLines[0].op.fieldCount > 0 {
            filterLines[0].column = column
            focusedLineID = filterLines[0].id
        } else {
            let line = FilterLine(column: column)
            filterLines.append(line)
            focusedLineID = line.id
        }
        showsFilterBar = true
        filterProblem = nil
    }

    /// The + button: a copy of the line, under it.
    public func addFilterLine(after id: UUID) {
        guard let index = filterLines.firstIndex(where: { $0.id == id }) else { return }
        var copy = FilterLine(column: filterLines[index].column)
        copy.op = filterLines[index].op
        copy.value = filterLines[index].value
        copy.secondValue = filterLines[index].secondValue
        filterLines.insert(copy, at: index + 1)
        focusedLineID = copy.id
    }

    /// The − button. Taking the last line away closes the bar and removes the filter.
    public func removeFilterLine(_ id: UUID) async {
        guard let index = filterLines.firstIndex(where: { $0.id == id }) else { return }
        let wasApplied = appliedLineIDs.contains(id)
        filterLines.remove(at: index)
        if filterLines.isEmpty {
            showsFilterBar = false
            filterProblem = nil
        }
        if wasApplied {
            await apply(lines: filterLines.filter { appliedLineIDs.contains($0.id) })
        }
    }

    /// "Apply" on one line: that line alone filters the table.
    public func applyFilter(_ id: UUID) async {
        guard let line = filterLines.first(where: { $0.id == id }) else { return }
        await apply(lines: [line])
    }

    /// "Apply All": every checked line, joined with AND.
    public func applyAllFilters() async {
        let lines = filterLines.filter(\.isOn)
        guard !lines.isEmpty else {
            filterProblem = "No filter line is checked."
            return
        }
        await apply(lines: lines)
    }

    /// "Clear": the table without a filter. The lines stay, to be changed and applied again.
    public func clearFilters() async {
        filterProblem = nil
        guard !appliedFilters.isEmpty else { return }
        await apply(lines: [])
    }

    private func apply(lines: [FilterLine]) async {
        let filters: [GridFilter]
        do {
            filters = try lines.map { try $0.filter() }
        } catch {
            filterProblem = error.localizedDescription
            return
        }
        filterProblem = nil
        let before = (appliedFilters, appliedLineIDs, offset, appliedLines)
        appliedFilters = filters
        appliedLineIDs = Set(lines.map(\.id))
        appliedLines = Dictionary(lines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        offset = 0
        countIsStale = true
        await load()
        if let error, !filters.isEmpty {
            // The server refused the condition: say so in the bar and keep the rows and the filter as they were.
            filterProblem = error
            self.error = nil
            (appliedFilters, appliedLineIDs, offset, appliedLines) = before
        }
    }

    // MARK: Order

    public func sort(of column: String) -> GridSort? {
        sorts.first { $0.column == column }
    }

    /// A click on a column header: descending first, then ascending, then no order.
    public func cycleSort(_ column: String) async {
        switch sorts.count == 1 ? sort(of: column) : nil {
        case .none: sorts = [GridSort(column: column, descending: true)]
        case .some(let current) where current.descending: sorts = [GridSort(column: column, descending: false)]
        case .some: sorts = []
        }
        offset = 0
        await load()
    }

    /// Orders by this column alone, or adds it to the columns already ordered by.
    public func setSort(_ column: String, descending: Bool, adding: Bool = false) async {
        let new = GridSort(column: column, descending: descending)
        if adding {
            sorts.removeAll { $0.column == column }
            sorts.append(new)
        } else {
            sorts = [new]
        }
        offset = 0
        await load()
    }

    public func removeSort(_ column: String) async {
        guard sort(of: column) != nil else { return }
        sorts.removeAll { $0.column == column }
        offset = 0
        await load()
    }

    // MARK: Columns

    public func hideColumn(_ name: String) {
        // The last visible column stays: an empty grid cannot be brought back from its header.
        guard visibleColumns.count > 1, columns.contains(where: { $0.name == name }) else { return }
        hiddenColumns.insert(name)
        revision += 1
    }

    public func showAllColumns() {
        guard !hiddenColumns.isEmpty else { return }
        hiddenColumns = []
        revision += 1
    }

    // MARK: Copy

    /// The selected rows as lines of tab-separated text, visible columns only.
    public func copyText() -> String? {
        guard !selectedRows.isEmpty else { return nil }
        let indexes = visibleColumns.map(\.index)
        return selectedRows.filter { $0 < rows.count }.map { row in
            indexes.map { Self.oneLine(rows[row][$0].copyText) }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    private static func oneLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    /// The first selected row as pairs of column and value, for the row detail panel.
    public var detailRow: [(column: GridColumn, value: GridValue)]? {
        guard let first = selectedRows.first, first < rows.count else { return nil }
        return zip(columns, rows[first]).map { (column: $0, value: $1) }
    }
}
