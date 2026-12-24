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
            let page = try await browser.fetchPage(table: table, schema: schema, sorts: sorts, limit: limit, offset: offset)
            guard mine == attempt else { return }
            columns = page.columns
            rows = page.rows
            hiddenColumns.formIntersection(Set(page.columns.map(\.name)))
            selectedRows = IndexSet()
            revision += 1
            isLoading = false
            isFirstLoad = false
            if total == nil || countIsStale {
                let count = try? await browser.countRows(table: table, schema: schema)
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
            if let total, total > 0 { return "No rows on this page · \(Self.grouped(total)) in the table" }
            return "No rows"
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
