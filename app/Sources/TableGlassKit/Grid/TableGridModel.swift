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
    /// The rows of the page as documents, where the database has them.
    public private(set) var documents: [JSONValue] = []
    /// Columns that a change of a document added; they go again with the changes.
    @ObservationIgnored private var addedColumns = 0
    /// The Json and Tree views; `nil` for a database without documents.
    @ObservationIgnored public private(set) lazy var documentView: DocumentViewModel? = documentSource == nil || isQueryResult ? nil : DocumentViewModel(grid: self)
    var documentSource: DocumentBrowsing? { browser as? DocumentBrowsing }

    /// A field that no document of the page had until now.
    func addColumn(_ name: String) -> Int {
        columns.append(GridColumn(name: name, typeName: ""))
        for index in rows.indices { rows[index].append(.null) }
        for index in insertedRows.indices { insertedRows[index].append(nil) }
        addedColumns += 1
        revision += 1
        return columns.count - 1
    }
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

    /// The structure of the same table, when the database lets it be read; shown in place of the rows while `showsStructure` is on.
    public var structure: StructureModel?
    public var showsStructure = false
    /// How a view is defined, for its "DDL" segment; `nil` for a table.
    public var viewDefinition: DefinitionModel?
    public var showsDefinition = false

    // Changes that wait for Commit.
    /// New values of cells of the rows on screen: row, then column.
    public private(set) var changedCells: [Int: [Int: GridValue]] = [:]
    /// Rows on screen that Commit will delete.
    public private(set) var deletedRows = IndexSet()
    /// New rows, shown under the rows of the page. `nil` is "the column's default".
    public private(set) var insertedRows: [[GridValue?]] = []
    /// Goes up with every change to the three above, so the table view redraws without scrolling.
    public private(set) var editRevision = 0
    /// Why a change could not be made, previewed or committed.
    public var editProblem: String?
    /// The statements Commit would run, while the preview is shown.
    public var preview: [String]?
    public private(set) var isCommitting = false
    /// Asked to open the row a foreign key cell points at.
    @ObservationIgnored public var onFollow: ((GridReference, GridValue) -> Void)?
    /// "Import > From ..." of a cell's menu; `nil` where nothing can be imported.
    @ObservationIgnored public var onImport: (@MainActor (ImportKind) -> Void)?

    /// Something the table view is asked to do with its columns.
    public enum ColumnRequest: Equatable, Sendable {
        case fitToContent, resetPositions, jump(String)
        /// Select a row of the page and scroll to it.
        case row(Int)
        case cell(row: Int, column: String)
    }

    public private(set) var columnRequest: ColumnRequest?
    /// Goes up with every request, so the same request can be made twice.
    public private(set) var columnRequestRevision = 0
    public var showsColumnChooser = false
    /// What is typed in the search field of the column lists.
    public var columnSearch = ""
    public var showsColumnJump = false

    /// Told when the tab starts or stops having changes that wait for Commit.
    @ObservationIgnored public var onPendingChanged: ((Bool) -> Void)?
    @ObservationIgnored private var columnInfo: [GridColumnInfo] = []

    // The filter bar.
    public var showsFilterBar = false
    /// The gear's settings (see FilterSettings.swift).
    @ObservationIgnored public var filterSettings = FilterSettings.shared
    /// Counts up when a setting changed, so the bar is drawn again.
    public private(set) var filterSettingsRevision = 0
    /// Names this table among all tables of all connections, to remember whether its bar was open. `nil`: not remembered.
    @ObservationIgnored public var filterPlace: String?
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

    @ObservationIgnored private var browser: TableBrowsing
    /// The item of the list these rows belong to, for a SQL export of it.
    @ObservationIgnored var item: SidebarItem?
    /// What the parts of an export's file name stand for.
    @ObservationIgnored var exportPlace: () -> FileNamePattern.Place = { .init() }
    /// Menu entries of its own that a list puts above the row menu's Delete.
    @ObservationIgnored var rowActions: [(title: String, run: @MainActor () -> Void)] = []
    /// Closes Quick Look under a cell; false when it is not open.
    @ObservationIgnored var closePopover: () -> Bool = { false }
    /// Goes on over a new connection; the rows and the changes that wait stay.
    func use(_ browser: TableBrowsing) { self.browser = browser }
    @ObservationIgnored private var attempt = 0
    /// True when the rows should be counted again; the old count stays on screen until then.
    @ObservationIgnored private var countIsStale = false

    /// Why the rows cannot be changed (a view), or `nil` when they can.
    public private(set) var readOnlyReason: String?
    /// Columns that are not the table's own (the expressions of a query result): shown, never changed.
    public private(set) var fixedColumns: Set<Int> = []

    /// The rows turned out to be those of a table: from now on they can be changed.
    func allowEditing(info: [GridColumnInfo], columns editable: Set<Int>, of count: Int) {
        columnInfo = info
        fixedColumns = Set(0..<count).subtracting(editable)
        readOnlyReason = nil
        editRevision += 1
    }

    /// The rows of a query result, not of a table: no filter bar, no new rows, no table tools.
    public let isQueryResult: Bool
    /// For a query result: how many rows came, and whether the row limit cut it.
    public var resultRowCount = 0
    public var resultWasCut = false

    public init(table: String, schema: String?, browser: TableBrowsing, readOnlyReason: String? = nil, isQueryResult: Bool = false, limit: Int? = nil) {
        if let limit { self.limit = limit }
        self.table = table
        self.schema = schema
        self.browser = browser
        self.readOnlyReason = readOnlyReason
        self.isQueryResult = isQueryResult
        find.grid = self
    }

    public var isEditable: Bool { readOnlyReason == nil && !columns.isEmpty }

    /// The search bar over the loaded rows.
    public let find = GridSearch()

    func info(of column: Int) -> GridColumnInfo? { columnInfo.first { $0.name == columns[column].name } }

    // The columns' order and widths.
    @ObservationIgnored public var layouts = ColumnLayouts.shared
    @ObservationIgnored private var ownLayout: ColumnLayout?

    /// Kept between runs for a table; for a query result as long as it is open.
    public var columnLayout: ColumnLayout {
        get {
            if let ownLayout { return ownLayout }
            let kept = filterPlace.map { layouts.layout(for: $0) } ?? ColumnLayout()
            ownLayout = kept
            return kept
        }
        set {
            guard newValue != ownLayout else { return }
            ownLayout = newValue
            if let filterPlace { layouts.save(newValue, for: filterPlace) }
        }
    }

    /// The match the search bar is on changed, or the matches did: the cells are drawn again.
    func searchChanged() { editRevision += 1 }

    /// Selects a row, makes the column the current one and scrolls there.
    func showCell(row: Int, column: Int) {
        guard row < displayRowCount, column < columns.count else { return }
        selectedRows = [row]
        focusedColumn = column
        request(.cell(row: row, column: columns[column].name))
    }

    /// Says why the rows cannot be changed, when they cannot.
    private func refusedAsReadOnly() -> Bool {
        guard let readOnlyReason else { return false }
        editProblem = readOnlyReason
        return true
    }

    /// Whether a column is one the query works out; then it says so.
    func refusedAsFixed(_ column: Int) -> Bool {
        guard fixedColumns.contains(column), column < columns.count else { return false }
        editProblem = "\"\(columns[column].name)\" is not a column of the table: the query works it out."
        return true
    }

    public var visibleColumns: [(index: Int, column: GridColumn)] {
        columns.enumerated().filter { !hiddenColumns.contains($0.element.name) }.map { (index: $0.offset, column: $0.element) }
    }

    // MARK: Loading

    /// How long the page has been loading, while the user is asked what to do about it.
    public private(set) var waitedSeconds: Int?
    /// The setting "Query time-out"; 0 never asks.
    @ObservationIgnored public var timeLimit: () -> Int = { 0 }
    /// Stops the statement that is running for this table.
    @ObservationIgnored public var stop: (() async -> Void)?

    /// A read is under way, which also counts the rows when that is needed.
    private var isReadingCount = false

    public func keepWaiting() { waitedSeconds = nil }

    /// Stops the slow statement and reads the page once more.
    public func tryAgain() async {
        waitedSeconds = nil
        // The new read takes the place of the old one, whose failure is then nobody's.
        attempt += 1
        await stop?()
        await load()
    }

    public func stopLoading() async {
        waitedSeconds = nil
        await stop?()
    }

    /// Asks each time the limit has passed again.
    private func watchTime() -> Task<Void, Never>? {
        let limit = timeLimit()
        guard limit > 0, stop != nil else { return nil }
        let mine = attempt
        return Task { [weak self] in
            var waited = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(limit))
                guard !Task.isCancelled, let self, mine == self.attempt else { return }
                waited += limit
                self.waitedSeconds = waited
            }
        }
    }

    /// Reads the current page, and the row count when it is not known yet.
    public func load() async {
        attempt += 1
        let mine = attempt
        let watch = watchTime()
        isReadingCount = true
        await read()
        watch?.cancel()
        if mine == attempt {
            waitedSeconds = nil
            isReadingCount = false
        }
    }

    private func read() async {
        let mine = attempt
        isLoading = true
        error = nil
        if columnInfo.isEmpty {
            // Without it rows are found by all their values, which is slower but still right.
            let read = (try? await browser.columnInfo(table: table, schema: schema)) ?? []
            guard mine == attempt else { return }
            if columnInfo.isEmpty { columnInfo = read }
        }
        do {
            let page = try await browser.fetchPage(table: table, schema: schema, filters: appliedFilters, sorts: effectiveSorts, limit: limit, offset: offset)
            guard mine == attempt else { return }
            clearEdits()
            columns = page.columns
            rows = page.rows
            if isQueryResult, readOnlyReason == nil { resultRowCount = page.rows.count }
            let same = page.documents.map { $0.fields?.first?.value } == documents.map { $0.fields?.first?.value }
            documents = page.documents
            documentView?.rowsWereRead(same: same)
            hiddenColumns.formIntersection(Set(page.columns.map(\.name)))
            selectedRows = IndexSet()
            revision += 1
            find.find()
            isLoading = false
            if isFirstLoad { openFilterBarAsSet() }
            isFirstLoad = false
            onRead?(true)
            if total == nil || countIsStale {
                let guess = await estimate()
                guard mine == attempt else { return }
                if let guess {
                    total = max(guess, offset + rows.count)
                    totalIsEstimate = true
                } else {
                    let count = try? await browser.countRows(table: table, schema: schema, filters: appliedFilters)
                    guard mine == attempt else { return }
                    total = count
                    totalIsEstimate = false
                    onRead?(false)
                }
                countIsStale = false
            }
            if totalIsEstimate, !rows.isEmpty, rows.count < limit {
                // The last page: now it is known.
                total = offset + rows.count
                totalIsEstimate = false
            }
        } catch {
            guard mine == attempt else { return }
            isLoading = false
            isFirstLoad = false
            self.error = error.localizedDescription
            onFailure?()
        }
    }

    /// The statements the rows on screen and their count came from, for the console log.
    var readStatements: (page: String, count: String)? {
        guard let previewer = browser as? PageQueryPreviewing,
              let sent = try? previewer.previewPage(table: table, schema: schema, filters: appliedFilters, sorts: effectiveSorts, limit: limit, offset: offset),
              sent.count == 2 else { return nil }
        return (sent[0], sent[1])
    }

    // MARK: The row count

    /// The count is the server's guess and not a real count.
    public private(set) var totalIsEstimate = false
    /// Tables with more rows than this show the server's guess first; `nil` always counts.
    @ObservationIgnored public var estimatesOver: () -> Int? = { nil }
    /// Told after a page was read (`true`) and after the rows were counted (`false`).
    @ObservationIgnored public var onRead: ((Bool) -> Void)?
    /// Told when the server refused something or did not answer.
    @ObservationIgnored public var onFailure: (() -> Void)?

    public var showsCount = false
    public var countsWithFilter = true
    public private(set) var isCounting = false
    public private(set) var countResult: String?

    /// The server's guess, when the table is big enough and no filter is on.
    private func estimate() async -> Int? {
        guard appliedFilters.isEmpty, let limit = estimatesOver(), let guesser = browser as? RowEstimating,
              let guess = try? await guesser.estimateRows(table: table, schema: schema), guess > limit
        else { return nil }
        return guess
    }

    public func openCount() {
        countResult = nil
        countsWithFilter = !appliedFilters.isEmpty
        showsCount = true
    }

    /// "Count": the exact number, with the filter that is on or of the whole table.
    public func countExactly() async {
        guard !isCounting else { return }
        isCounting = true
        defer { isCounting = false }
        let filters = countsWithFilter ? appliedFilters : []
        do {
            let count = try await browser.countRows(table: table, schema: schema, filters: filters)
            countResult = "\(Self.grouped(count)) \(count == 1 ? "row" : "rows")"
            if filters == appliedFilters {
                total = count
                totalIsEstimate = false
            }
        } catch {
            countResult = error.localizedDescription
            onFailure?()
        }
    }

    /// The order the page is read in: the user's, else by primary key, so that rows
    /// keep their place from one read to the next (after a commit, between pages).
    var effectiveSorts: [GridSort] {
        guard sorts.isEmpty else { return sorts }
        // "Default Table Sort" of the filter settings; a query result has no such order.
        if isQueryResult { return [] }
        let order = filterSettings.tableSort
        if order == .none { return [] }
        return columnInfo.filter(\.isPrimaryKey).map { GridSort(column: $0.name, descending: order == .descending) }
    }

    /// Reads the page again, and counts the rows again.
    /// Reads the rows again after the table's columns were changed.
    public func reloadAfterStructureChange() async {
        columnInfo = []
        countIsStale = true
        await load()
    }

    public func reload() async {
        guard !blockedByChanges() else { return }
        countIsStale = true
        await load()
    }

    // MARK: Pages

    public var canGoBack: Bool { offset > 0 && !isLoading }

    public var canGoForward: Bool {
        guard !isLoading else { return false }
        if let total, !totalIsEstimate { return offset + limit < total }
        return rows.count == limit
    }

    public func nextPage() async {
        guard canGoForward, !blockedByChanges() else { return }
        offset += limit
        await load()
    }

    public func previousPage() async {
        guard canGoBack, !blockedByChanges() else { return }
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
        guard !blockedByChanges() else { return false }
        limit = newLimit
        offset = newOffset
        await load()
        return true
    }

    /// Such as "1-300 of 1,000 rows" or "0 rows", worded as in the reference app.
    public var countText: String {
        if isFirstLoad { return "Loading…" }
        if error != nil, columns.isEmpty { return "" }
        let all = total.map { (totalIsEstimate ? "~" : "") + Self.grouped($0) }
        guard !rows.isEmpty else {
            if let total, total > 0 {
                return "No rows on this page · \(Self.grouped(total)) \(appliedFilters.isEmpty ? "in the table" : "match the filter")"
            }
            return appliedFilters.isEmpty ? "0 rows" : "No rows match the filter"
        }
        let range = "\(Self.grouped(offset + 1))-\(Self.grouped(offset + rows.count))"
        return all.map { "\(range) of \($0) rows" } ?? (isReadingCount ? "\(range) rows · counting…" : "\(range) rows · not counted")
    }

    private static func grouped(_ number: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: number)) ?? String(number)
    }

    // MARK: Changes

    public enum RowState: Equatable, Sendable {
        case normal, deleted, inserted
    }

    /// Rows of the page plus the new rows under them.
    public var displayRowCount: Int { rows.count + insertedRows.count }

    public var hasChanges: Bool { !changedCells.isEmpty || !deletedRows.isEmpty || !insertedRows.isEmpty || documentView?.hasDrafts == true }

    /// A document is being typed; its row changes a moment later.
    func draftsChanged() { onPendingChanged?(hasChanges) }

    /// How many rows Commit will touch.
    public var changeCount: Int {
        let drafts = documentView?.draftRows.filter { $0 < rows.count } ?? []
        return Set(changedCells.keys).union(deletedRows).union(drafts).count + insertedRows.count
    }

    public func rowState(_ row: Int) -> RowState {
        if row >= rows.count { return .inserted }
        return deletedRows.contains(row) ? .deleted : .normal
    }

    /// The value a cell shows: the changed one if there is one. `nil` is "the column's default".
    public func displayValue(row: Int, column: Int) -> GridValue? {
        if row >= rows.count {
            let new = insertedRows[row - rows.count]
            return column < new.count ? new[column] : nil
        }
        return changedCells[row]?[column] ?? rows[row][column]
    }

    public func isChanged(row: Int, column: Int) -> Bool {
        row < rows.count && changedCells[row]?[column] != nil
    }

    /// Binary data is not edited as text in a cell.
    public func canEdit(row: Int, column: Int) -> Bool {
        guard readOnlyReason == nil, row < displayRowCount, column < columns.count, !fixedColumns.contains(column), rowState(row) != .deleted else { return false }
        if case .binary = displayValue(row: row, column: column) { return false }
        return true
    }

    /// Puts a value in a cell. Back at its old value, the cell no longer counts as changed.
    public func setValue(_ value: GridValue?, row: Int, column: Int) {
        guard !refusedAsReadOnly(), row < displayRowCount, column < columns.count, rowState(row) != .deleted else { return }
        if refusedAsFixed(column) { return }
        if row >= rows.count {
            let new = row - rows.count
            // A step to undo can be from before a column was added.
            while insertedRows[new].count <= column { insertedRows[new].append(nil) }
            insertedRows[new][column] = value
        } else {
            // An existing row has no "default" to go back to.
            guard let value else { return }
            if value == rows[row][column] {
                changedCells[row]?[column] = nil
                if changedCells[row]?.isEmpty == true { changedCells[row] = nil }
            } else {
                changedCells[row, default: [:]][column] = value
            }
        }
        edited()
    }

    // MARK: Undo

    /// The three kinds of pending changes, as they were at one moment.
    private struct Pending: Equatable {
        var changed: [Int: [Int: GridValue]] = [:]
        var deleted = IndexSet()
        var inserted: [[GridValue?]] = []
    }

    @ObservationIgnored private var steps: [Pending] = []
    @ObservationIgnored private var undone: [Pending] = []
    /// The changes as the last step left them.
    @ObservationIgnored private var latest = Pending()
    @ObservationIgnored private var batchDepth = 0
    /// What the last step was typing in; the next letter there belongs to the same step.
    @ObservationIgnored private var typingIn: String?
    static let mostSteps = 200

    private var pending: Pending { Pending(changed: changedCells, deleted: deletedRows, inserted: insertedRows) }
    public var canUndo: Bool { !steps.isEmpty }
    public var canRedo: Bool { !undone.isEmpty }

    /// Several changes that are undone in one step. With `joining`, a step that goes on from the last one of the same name.
    func batch(joining name: String? = nil, _ changes: () -> Void) {
        if batchDepth == 0 { editProblem = nil }
        batchDepth += 1
        changes()
        batchDepth -= 1
        guard batchDepth == 0 else { return }
        let joins = name != nil && typingIn == name
        if joins, pending != latest { latest = pending }
        let problem = editProblem
        if joins || pending != latest { edited() }
        if let problem { editProblem = problem }
        typingIn = name
    }

    private func rememberStep() {
        let now = pending
        guard now != latest else { return }
        steps.append(latest)
        if steps.count > Self.mostSteps { steps.removeFirst() }
        undone = []
        latest = now
        typingIn = nil
    }

    public func undo() {
        guard let step = steps.popLast() else { return }
        undone.append(latest)
        put(step)
    }

    public func redo() {
        guard let step = undone.popLast() else { return }
        steps.append(latest)
        put(step)
    }

    private func put(_ step: Pending) {
        changedCells = step.changed
        deletedRows = step.deleted
        insertedRows = step.inserted
        latest = step
        typingIn = nil
        selectedRows = selectedRows.filteredIndexSet { $0 < displayRowCount }
        edited()
    }

    /// The most a cell takes from a file: more than this is not something to put in a row by hand.
    public static let fileLimit = 64 * 1024 * 1024

    /// Whether the column keeps bytes (bytea, blob, binary) and not text.
    public func holdsBytes(column: Int) -> Bool {
        guard column < columns.count else { return false }
        let type = columns[column].typeName.lowercased()
        return type.contains("bytea") || type.contains("blob") || type.contains("binary")
    }

    /// Whether "Add a file..." can fill the cell. Unlike typing, it also fills a cell of bytes.
    public func canSetFile(row: Int, column: Int) -> Bool {
        readOnlyReason == nil && row < displayRowCount && column < columns.count && !fixedColumns.contains(column) && rowState(row) != .deleted
    }

    /// "Set Value > Add a file...": the file's content becomes the cell's value, as bytes in a
    /// column of bytes and as text elsewhere. The change waits for Commit like any other.
    public func setFile(_ url: URL, row: Int, column: Int) {
        guard !refusedAsReadOnly(), canSetFile(row: row, column: column) else { return }
        let name = url.lastPathComponent
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            editProblem = "\"\(name)\" could not be read."
            return
        }
        if data.count > Self.fileLimit {
            editProblem = "\"\(name)\" is \(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)). A cell takes at most \(ByteCountFormatter.string(fromByteCount: Int64(Self.fileLimit), countStyle: .file)) from a file."
            return
        }
        if holdsBytes(column: column) {
            setValue(.binary(Data(data)), row: row, column: column)
        } else if let text = String(data: data, encoding: .utf8) {
            setValue(value(for: text, row: row, column: column), row: row, column: column)
        } else {
            editProblem = "\"\(name)\" is not text (UTF-8), and \(columns[column].name) is a \(columns[column].typeName) column. Only a column of bytes takes such a file."
        }
    }

    /// Puts typed text in a cell, as the kind of value the column holds.
    public func setText(_ text: String, row: Int, column: Int) {
        guard !refusedAsReadOnly(), !refusedAsFixed(column), canEdit(row: row, column: column) else { return }
        setValue(value(for: text, row: row, column: column), row: row, column: column)
    }

    /// The text a cell starts with when it is edited: nothing for NULL, empty text and the default.
    public func editText(row: Int, column: Int) -> String {
        // PostGIS reads the readable form as well as its own.
        if case .text = displayValue(row: row, column: column), let shape = geometryText(row: row, column: column) { return shape }
        guard let value = displayValue(row: row, column: column), !value.isPlaceholder else { return "" }
        return value.copyText
    }

    /// A geometry cell as WKT, when Preferences > Table asks for it and the bytes can be read.
    func geometryText(row: Int, column: Int) -> String? {
        guard GridSettings.shared.showsWKT, column < columns.count, Geometry.isGeometry(type: columns[column].typeName) else { return nil }
        return Geometry(displayValue(row: row, column: column))?.wkt
    }

    private func value(for text: String, row: Int, column: Int) -> GridValue {
        let old = row < rows.count ? rows[row][column] : (displayValue(row: row, column: column) ?? .null)
        switch old {
        case .number: return .number(text)
        case .json: return .json(text)
        case .moment: return .moment(text)
        case .bool:
            switch text.lowercased() {
            case "true", "t", "1", "yes": return .bool(true)
            case "false", "f", "0", "no": return .bool(false)
            default: return .text(text)
            }
        case .text, .binary: return .text(text)
        case .null, .absent:
            // Nothing to go by in the cell: the other rows of the column say what it holds.
            for other in rows {
                switch other[column] {
                case .number: return .number(text)
                case .json: return .json(text)
                case .moment: return .moment(text)
                case .null, .absent: continue
                default: return .text(text)
                }
            }
            return Self.numericTypes.contains { columns[column].typeName.lowercased().contains($0) } ? .number(text) : .text(text)
        }
    }

    private static let numericTypes = ["int", "serial", "numeric", "decimal", "real", "double", "float", "number"]

    /// A new row under the others, every column at its default.
    @discardableResult
    public func addRow() -> Int? {
        guard !refusedAsReadOnly(), !columns.isEmpty else { return nil }
        insertedRows.append(Array(repeating: nil, count: columns.count))
        selectedRows = [displayRowCount - 1]
        edited()
        return displayRowCount - 1
    }

    /// Copies of the selected rows as new rows; key columns take their default, so the copies get keys of their own.
    public func duplicateSelectedRows() {
        guard !refusedAsReadOnly() else { return }
        let keys = Set(columnInfo.filter(\.isPrimaryKey).map(\.name))
        let copies = selectedRows.filter { $0 < displayRowCount && rowState($0) != .deleted }.map { row in
            columns.indices.map { index -> GridValue? in
                // A field the document does not have is not in its copy either.
                if keys.contains(columns[index].name) || fixedColumns.contains(index) || (row < documents.count && document(row: row)?[columns[index].name] == nil) { return nil }
                return displayValue(row: row, column: index)
            }
        }
        guard !copies.isEmpty else { return }
        insertedRows.append(contentsOf: copies)
        selectedRows = IndexSet(integersIn: (displayRowCount - copies.count)..<displayRowCount)
        edited()
    }

    /// Marks the selected rows for deletion; new rows are simply taken away.
    public func deleteSelectedRows() {
        guard !selectedRows.isEmpty, !refusedAsReadOnly() else { return }
        for row in selectedRows.reversed() where row < displayRowCount {
            if row >= rows.count {
                insertedRows.remove(at: row - rows.count)
            } else {
                deletedRows.insert(row)
                changedCells[row] = nil
            }
        }
        selectedRows = selectedRows.filteredIndexSet { $0 < displayRowCount }
        edited()
    }

    public func discardChanges() {
        guard hasChanges || editProblem != nil else { return }
        clearEdits()
        selectedRows = selectedRows.filteredIndexSet { $0 < displayRowCount }
        editRevision += 1
    }

    /// The changes as the database takes them: updates, then deletes, then new rows.
    public func editSet() -> GridEditSet {
        let keyNames = columnInfo.filter(\.isPrimaryKey).map(\.name)
        let keyIndexes = keyNames.compactMap { name in columns.firstIndex { $0.name == name } }
        let hasKey = !keyNames.isEmpty && keyIndexes.count == keyNames.count
        func key(_ row: Int) -> [GridCell] {
            (hasKey ? keyIndexes : Array(columns.indices)).map { GridCell(columns[$0].name, rows[row][$0]) }
        }
        var edits: [GridEdit] = []
        for row in changedCells.keys.sorted() {
            let changes = changedCells[row, default: [:]].sorted { $0.key < $1.key }.map { GridCell(columns[$0.key].name, $0.value) }
            edits.append(.update(key: key(row), changes: changes))
        }
        for row in deletedRows {
            edits.append(.delete(key: key(row)))
        }
        for new in insertedRows {
            edits.append(.insert(values: new.enumerated().compactMap { index, value in value.map { GridCell(columns[index].name, $0) } }))
        }
        return GridEditSet(keyIsPrimary: hasKey, edits: edits)
    }

    /// Shows the statements Commit would run.
    public func previewChanges() {
        guard hasChanges, finishDrafts(), hasChanges else { return }
        do {
            preview = try browser.previewEdits(table: table, schema: schema, edits: editSet())
            editProblem = nil
        } catch {
            editProblem = error.localizedDescription
        }
    }

    /// Writes the changes, all or none, then reads the page again.
    /// Asked before changes are sent; `false` keeps them waiting (the connection's safe mode).
    @ObservationIgnored public var confirm: (([String]) async -> Bool)?

    public func commitChanges() async {
        guard hasChanges, !isCommitting, finishDrafts(), hasChanges else { return }
        isCommitting = true
        defer { isCommitting = false }
        if let confirm {
            let statements: [String]
            do {
                statements = try browser.previewEdits(table: table, schema: schema, edits: editSet())
            } catch {
                editProblem = error.localizedDescription
                return
            }
            guard await confirm(statements) else { return }
        }
        let sent = onCommitted == nil ? [] : (try? browser.previewEdits(table: table, schema: schema, edits: editSet())) ?? []
        let originals = onCommitted == nil ? [] : originalValues()
        do {
            // The commit is listed with its statements.
            try await StatementLog.$isTyped.withValue(true) { try await browser.applyEdits(table: table, schema: schema, edits: editSet()) }
        } catch {
            editProblem = error.localizedDescription
            onFailure?()
            return
        }
        onCommitted?(sent, originals)
        clearEdits()
        countIsStale = true
        await load()
    }

    /// Told the statements that were run and the values from before them, for the history.
    @ObservationIgnored public var onCommitted: (([String], [String]) -> Void)?

    /// For each changed or deleted row a comment with the values it had.
    func originalValues() -> [String] {
        func line(_ word: String, _ row: Int, _ shown: [Int]) -> String {
            let keys = columns.indices.filter { index in columnInfo.contains { $0.isPrimaryKey && $0.name == columns[index].name } && !shown.contains(index) }
            return "-- Original values of the \(word) row: " + (keys + shown).map { index in
                // On one line: what stands on the next one would not be a comment any more.
                let value = rows[row][index].copyText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: "\\n")
                return "\(columns[index].name) = \(value.count > 2000 ? value.prefix(2000) + "…" : value)"
            }.joined(separator: ", ")
        }
        return changedCells.keys.sorted().map { line("changed", $0, changedCells[$0, default: [:]].keys.sorted()) }
            + deletedRows.map { line("deleted", $0, Array(columns.indices)) }
    }

    /// Takes over the documents still being typed; `false` when one of them is not valid.
    private func finishDrafts() -> Bool {
        guard let documentView, let problem = documentView.finishDrafts() else { return true }
        editProblem = problem
        return false
    }

    private func blockedByChanges() -> Bool {
        guard hasChanges else { return false }
        editProblem = "Commit or discard the changes first."
        return true
    }

    private func edited() {
        guard batchDepth == 0 else { return }
        rememberStep()
        editProblem = nil
        editRevision += 1
        onPendingChanged?(hasChanges)
    }

    private func clearEdits() {
        let had = hasChanges
        documentView?.forgetDrafts()
        if addedColumns > 0 {
            columns.removeLast(addedColumns)
            for index in rows.indices { rows[index].removeLast(addedColumns) }
            addedColumns = 0
            revision += 1
        }
        changedCells = [:]
        deletedRows = IndexSet()
        insertedRows = []
        steps = []
        undone = []
        latest = Pending()
        typingIn = nil
        editProblem = nil
        preview = nil
        if had { onPendingChanged?(false) }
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

        /// What `column` holds for "Any column"; no column can have this name.
        public static let anyColumn = "\u{0}any"
        public var isAnyColumn: Bool { column == Self.anyColumn }

        /// The condition of this line, or why it cannot be used. `columns`: the table's columns, for "Any column".
        public func filter(columns: [String] = []) throws -> GridFilter {
            if isAnyColumn {
                guard !columns.isEmpty else { throw FilterProblem("The table has no column to look in.") }
                switch op {
                case .isNull, .isNotNull:
                    return GridFilter(.anyColumn(columns: columns, op, values: []))
                case .between, .notBetween:
                    guard !value.isEmpty, !secondValue.isEmpty else { throw FilterProblem("\(op.rawValue) on any column needs two values.") }
                    return GridFilter(.anyColumn(columns: columns, op, values: [value, secondValue]))
                case .inList, .notInList:
                    let items = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    guard !items.isEmpty else { throw FilterProblem("\(op.rawValue) on any column needs a list of values, separated by commas.") }
                    return GridFilter(.anyColumn(columns: columns, op, values: items))
                default:
                    return GridFilter(.anyColumn(columns: columns, op, values: [value]))
                }
            }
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
            filterLines = [newFilterLine()]
        }
        filterProblem = nil
        if let filterPlace { filterSettings.rememberBar(shown: showsFilterBar, place: filterPlace) }
    }

    /// ILIKE and the like are offered where LIKE minds the case: on PostgreSQL.
    public var offersAnyCase: Bool { (browser as? PageQueryPreviewing)?.likeMindsCase ?? false }

    /// "Any column" is offered where the database takes SQL conditions.
    public var offersAnyColumn: Bool { browser is PageQueryPreviewing }

    /// A first line as the settings want it: "Default Filter Column" and "Default Filter Operator".
    func newFilterLine() -> FilterLine {
        let column: String?
        switch filterSettings.defaultColumn {
        case .rawSQL:
            column = nil
        case .anyColumn where offersAnyColumn:
            column = FilterLine.anyColumn
        default:
            let shown = Set(columns.map(\.name))
            column = columnInfo.first { $0.isPrimaryKey && shown.contains($0.name) }?.name ?? columns.first?.name
        }
        var line = FilterLine(column: column)
        if column != nil, filterSettings.defaultOperator == .contains { line.op = .contains }
        return line
    }

    /// The columns of a line's popup, in the order of "Default Filter Column Sort".
    public var filterColumnNames: [String] {
        let names = columns.map(\.name)
        return filterSettings.columnSort == .byName ? names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending } : names
    }

    /// "Default Filter State", when the table's first page has come.
    private func openFilterBarAsSet() {
        guard !isQueryResult, !showsFilterBar, !columns.isEmpty else { return }
        let show: Bool
        switch filterSettings.barState {
        case .alwaysShow: show = true
        case .alwaysHide: show = false
        case .remember: show = filterPlace.map { filterSettings.barWasShown(place: $0) } ?? false
        }
        guard show else { return }
        if filterLines.isEmpty { filterLines = [newFilterLine()] }
        showsFilterBar = true
    }

    /// A choice in the gear's menu. A new table sort is read at once, when no change is waiting.
    public func setFilterSetting(_ change: (FilterSettings) -> Void) async {
        let before = filterSettings.tableSort
        change(filterSettings)
        filterSettingsRevision += 1
        if filterSettings.tableSort != before, sorts.isEmpty, !hasChanges, !isQueryResult {
            offset = 0
            await load()
        }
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

    /// "Quick Filter" of a cell's menu: a new line for that column, applied alone, with the bar open to show it.
    public func quickFilter(column: String, _ op: GridFilterOperator, value: String) async {
        var line = FilterLine(column: column)
        line.op = op
        line.value = value
        if let same = filterLines.first(where: { $0.column == column && $0.op == op && $0.value == value }) {
            // Asked for again: the line that is already there, not a second copy of it.
            line = same
            line.isOn = true
        } else if filterLines.count == 1, filterLines[0].value.isEmpty, appliedLineIDs.isEmpty, filterLines[0].op.fieldCount > 0 {
            filterLines[0] = line
        } else {
            filterLines.append(line)
        }
        showsFilterBar = true
        await apply(lines: [line])
    }

    /// "Apply" on one line: that line alone filters the table.
    public func applyFilter(_ id: UUID) async {
        guard let line = filterLines.first(where: { $0.id == id }) else { return }
        await apply(lines: [line])
    }

    /// The line whose field has the keyboard, or had it last.
    @ObservationIgnored public var keyboardLineID: UUID?

    /// The keys of the filter bar, while one of its fields has the keyboard.
    public enum FilterKey: Sendable { case clone, remove, previous, next, toggle, applyAll, applyAny, columns, operators }

    @discardableResult
    public func filterKey(_ key: FilterKey) async -> Bool {
        guard showsFilterBar, let index = filterLines.firstIndex(where: { $0.id == keyboardLineID }) else { return false }
        switch key {
        case .clone: addFilterLine(after: filterLines[index].id)
        case .remove:
            let next = filterLines.count > 1 ? filterLines[index == 0 ? 1 : index - 1].id : nil
            await removeFilterLine(filterLines[index].id)
            focusedLineID = next
        case .previous: focusedLineID = filterLines[max(index - 1, 0)].id
        case .next: focusedLineID = filterLines[min(index + 1, filterLines.count - 1)].id
        case .toggle: filterLines[index].isOn.toggle()
        // The window opens these: they are menus of the line's buttons.
        case .columns, .operators: return false
        case .applyAll: await applyAllFilters()
        case .applyAny: await applyAllFilters(matchingAny: true)
        }
        return true
    }

    /// "Apply All": every checked line, joined with AND, or with OR.
    public func applyAllFilters(matchingAny: Bool = false) async {
        let lines = filterLines.filter(\.isOn)
        guard !lines.isEmpty else {
            filterProblem = "No filter line is checked."
            return
        }
        await apply(lines: lines, matchingAny: matchingAny)
    }

    /// Whether the database can say which queries the filter runs.
    public var showsFilterSQL: Bool { browser is PageQueryPreviewing }
    /// The filter bar's "SQL" panel is open.
    public var showsFilterQueries = false
    /// What the panel shows: the queries, or why there are none.
    public private(set) var filterQueries = ""

    /// "SQL" of the filter bar: the queries "Apply All" would run with the lines as they
    /// stand (the checked ones; with none checked, the table without a filter). Nothing is run.
    public func showFilterQueries() {
        guard let previewer = browser as? PageQueryPreviewing else { return }
        do {
            func queries(_ lines: [FilterLine]) throws -> String {
                let filters = try lines.map { try $0.filter(columns: columns.map(\.name)) }
                return try previewer.previewPage(table: table, schema: schema, filters: filters, sorts: effectiveSorts, limit: limit, offset: 0)
                    .joined(separator: "\n\n")
            }
            filterQueries = try queries(filterLines.filter(\.isOn))
            // With several lines, first what "Apply" on the line with the keyboard runs.
            if filterLines.count > 1, let line = filterLines.first(where: { $0.id == keyboardLineID }) {
                filterQueries = "-- This line\n\(try queries([line]))\n\n-- All checked lines\n\(filterQueries)"
            }
            filterProblem = nil
            showsFilterQueries = true
        } catch {
            filterProblem = error.localizedDescription
        }
    }

    /// "Clear": the table without a filter. The lines stay, to be changed and applied again.
    public func clearFilters() async {
        filterProblem = nil
        guard !appliedFilters.isEmpty else { return }
        await apply(lines: [])
    }

    private func apply(lines: [FilterLine], matchingAny: Bool = false) async {
        guard !blockedByChanges() else { return }
        let filters: [GridFilter]
        do {
            filters = try lines.enumerated().map { index, line in
                GridFilter(try line.filter(columns: columns.map(\.name)).condition, orPrevious: matchingAny && index > 0)
            }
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
        guard !blockedByChanges() else { return }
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
        guard !blockedByChanges() else { return }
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
        guard sort(of: column) != nil, !blockedByChanges() else { return }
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

    // MARK: The current cell

    /// The column of the cell clicked last. With the selected rows it says which cells "the selected cells" are.
    public var focusedColumn: Int? { didSet { blockEnd = nil } }
    /// The column at the other side of the block of selected cells; nil while the block is one column wide.
    public internal(set) var blockEnd: Int?

    /// The current column, while it is shown.
    public var currentColumn: Int? {
        focusedColumn.flatMap { focus in visibleColumns.contains { $0.index == focus } ? focus : nil }
    }

    // MARK: Paste

    /// The clipboard's text as lines of tab-separated values, the form rows are copied in.
    static func clipboardLines(_ text: String) -> [[String]] {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        while lines.last == "" { lines.removeLast() }
        return lines.map { $0.components(separatedBy: "\t") }
    }

    /// "Paste": every line of the clipboard becomes a new row, its values going to the shown columns from the left.
    /// NULL is NULL and DEFAULT leaves the column at its default, as copied rows have them.
    public func pasteRows(_ text: String) {
        guard !refusedAsReadOnly(), !columns.isEmpty else { return }
        let lines = Self.clipboardLines(text).filter { $0 != [""] }
        guard !lines.isEmpty else {
            editProblem = "The clipboard holds no text to paste."
            return
        }
        let shown = visibleColumns.map(\.index)
        if let widest = lines.map(\.count).max(), widest > shown.count {
            editProblem = "Nothing was pasted: a line of the clipboard has \(widest) values, and the table shows \(shown.count) column\(shown.count == 1 ? "" : "s")."
            return
        }
        let first = displayRowCount
        for line in lines {
            insertedRows.append(Array(repeating: nil, count: columns.count))
            let row = displayRowCount - 1
            for (place, field) in line.enumerated() where field != "DEFAULT" && !fixedColumns.contains(shown[place]) {
                insertedRows[row - rows.count][shown[place]] = field == "NULL" ? .null : value(for: field, row: row, column: shown[place])
            }
        }
        selectedRows = IndexSet(integersIn: first..<displayRowCount)
        editProblem = nil
        edited()
    }

    /// "Paste to Selected Cells": the clipboard goes over the selected cells, from the first selected row down and
    /// from the current column to the right. One value alone fills every selected cell. What does not fit is left
    /// out, and the message says what that was.
    public func pasteToSelectedCells(_ text: String) {
        guard !refusedAsReadOnly() else { return }
        let lines = Self.clipboardLines(text)
        guard !lines.isEmpty else {
            editProblem = "The clipboard holds no text to paste."
            return
        }
        let shown = shownColumnOrder
        let block = selectedColumns
        let targets = selectedRows.filter { $0 < displayRowCount }.sorted()
        guard let left = block.first, let start = shown.firstIndex(of: left), !targets.isEmpty else {
            editProblem = "Click a cell first: the paste starts there. Select more rows to paste into more cells."
            return
        }
        var pasted = 0, locked = 0
        func put(_ field: String, row: Int, column: Int) {
            guard canEdit(row: row, column: column), !(field == "DEFAULT" && row < rows.count) else {
                locked += 1
                return
            }
            setValue(field == "DEFAULT" ? nil : field == "NULL" ? .null : value(for: field, row: row, column: column), row: row, column: column)
            pasted += 1
        }
        var skipped: [String] = []
        batchDepth += 1
        if lines.count == 1, lines[0].count == 1 {
            for row in targets { for column in block { put(lines[0][0], row: row, column: column) } }
        } else {
            var widthOver = 0
            for (place, line) in lines.enumerated() where place < targets.count {
                for (offset, field) in line.enumerated() {
                    if start + offset < shown.count {
                        put(field, row: targets[place], column: shown[start + offset])
                    } else {
                        widthOver = max(widthOver, start + offset - shown.count + 1)
                    }
                }
            }
            if lines.count > targets.count {
                let over = lines.count - targets.count
                skipped.append("\(over) line\(over == 1 ? "" : "s") of the clipboard had no selected row")
            } else if lines.count < targets.count {
                let over = targets.count - lines.count
                skipped.append("\(over) selected row\(over == 1 ? "" : "s") got nothing, the clipboard has only \(lines.count) line\(lines.count == 1 ? "" : "s")")
            }
            if widthOver > 0 {
                skipped.append("\(widthOver) value\(widthOver == 1 ? "" : "s") in a line had no column to the right")
            }
        }
        batchDepth -= 1
        if locked > 0 {
            skipped.append("\(locked) cell\(locked == 1 ? "" : "s") cannot be changed")
        }
        if pasted > 0 { edited() }
        // After the edits, which clear the message of an earlier one.
        editProblem = skipped.isEmpty ? nil : "Pasted \(pasted) cell\(pasted == 1 ? "" : "s"). Skipped: \(skipped.joined(separator: "; "))."
    }

    // MARK: Copy

    /// The selected rows as lines of tab-separated text, visible columns only.
    public func copyText() -> String? {
        try? copyText(as: .plainText)
    }

    /// The selected rows, visible columns only, in one of the "Copy Rows As" forms.
    public func copyText(as format: GridCopyFormat) throws -> String? {
        try copyText(as: format, columns: visibleColumns.map(\.index))
    }

    /// The selected cells (the block's columns in every selected row) in one of the same forms.
    public func selectedCellsText(as format: GridCopyFormat = .plainText) throws -> String? {
        let block = selectedColumns
        guard !block.isEmpty else { return nil }
        return try copyText(as: format, columns: block)
    }

    private func copyText(as format: GridCopyFormat, columns indexes: [Int]) throws -> String? {
        let picked = selectedRows.filter { $0 < displayRowCount }
        guard !picked.isEmpty else { return nil }
        let rows = picked.map { row in indexes.map { displayValue(row: row, column: $0) } }
        guard format == .insert else {
            return GridCopy.text(format, columns: indexes.map { columns[$0].name }, rows: rows)
        }
        // The core writes the statements, so names and values are quoted the way this database wants.
        let edits = rows.map { row in
            GridEdit.insert(values: zip(indexes, row).compactMap { index, value in value.map { GridCell(columns[index].name, $0) } })
        }
        let statements = try browser.previewEdits(table: table, schema: schema, edits: GridEditSet(keyIsPrimary: true, edits: edits))
        return statements.map { $0.hasSuffix(";") ? $0 : $0 + ";" }.joined(separator: "\n")
    }

    // MARK: Export

    /// The export window, while it is open.
    public var export: RowExportModel?

    public func startExport(_ scope: ExportScope) {
        guard !columns.isEmpty else { return }
        export = RowExportModel(scope: scope, grid: self)
    }

    /// The applied filter's conditions as the lines of the bar read.
    var appliedConditionTexts: [String] {
        filterLines.filter { appliedLineIDs.contains($0.id) }.map { line in
            guard let named = line.column else { return line.value }
            let column = line.isAnyColumn ? "Any column" : named
            switch line.op.fieldCount {
            case 0: return "\(column) \(line.op.rawValue)"
            case 2: return "\(column) \(line.op.rawValue) \(line.value) AND \(line.secondValue)"
            default: return "\(column) \(line.op.rawValue) \(line.value)"
            }
        }
    }

    /// Rows for an export, with only the named columns: the page as it is on screen, or rows fetched from the server.
    func exportRows(_ scope: ExportScope, columns names: [String], offset: Int, limit: Int) async throws -> [[GridValue?]] {
        if scope == .page || isQueryResult {
            guard offset == 0 else { return [] }
            let indexes = names.compactMap { name in columns.firstIndex { $0.name == name } }
            return (0..<displayRowCount).filter { rowState($0) != .deleted }.map { row in indexes.map { displayValue(row: row, column: $0) } }
        }
        let page = try await browser.fetchPage(
            table: table, schema: schema, filters: scope == .filter ? appliedFilters : [], sorts: effectiveSorts, limit: limit, offset: offset
        )
        let indexes = names.compactMap { name in page.columns.firstIndex { $0.name == name } }
        return page.rows.map { row in indexes.map { Optional(row[$0]) } }
    }

    /// A page of the whole table, unfiltered and in its own order, with its columns (the export of several tables).
    func exportTablePage(offset: Int, limit: Int) async throws -> GridPage {
        try await browser.fetchPage(table: table, schema: schema, filters: [], sorts: [], limit: limit, offset: offset)
    }

    /// The statements around this table's rows, where the database can write them.
    var exportScript: ExportScript? {
        guard let item, ExportScript.isOffered(browser) else { return nil }
        return ExportScript(item: item, browser: browser)
    }

    /// INSERT statements for these rows, written by the core in the connection's dialect.
    func insertStatements(columns names: [String], rows: [[GridValue?]]) throws -> [String] {
        let edits = rows.map { row in
            GridEdit.insert(values: zip(names, row).compactMap { name, value in value.map { GridCell(name, $0) } })
        }
        return try browser.previewEdits(table: table, schema: ExportScript.schema(schema, browser), edits: GridEditSet(keyIsPrimary: true, edits: edits))
    }

    /// Every value of one column on this page, one a line ("Copy All Column Values").
    public func columnValuesText(_ column: String) -> String? {
        guard let index = columns.firstIndex(where: { $0.name == column }) else { return nil }
        return (0..<displayRowCount).map { GridCopy.oneLine(displayValue(row: $0, column: index)?.copyText ?? "DEFAULT") }.joined(separator: "\n")
    }

    // MARK: Columns of the table view

    public func fitColumnsToContent() { request(.fitToContent) }
    public func resetColumnPositions() { request(.resetPositions) }

    /// Scrolls to a column; a hidden one is shown first.
    public func jump(to column: String) {
        guard columns.contains(where: { $0.name == column }) else { return }
        if hiddenColumns.contains(column) {
            hiddenColumns.remove(column)
            revision += 1
        }
        showsColumnJump = false
        request(.jump(column))
    }

    // MARK: Jump bar (⌘L)

    /// Where the jump bar can take the grid.
    public enum JumpTarget: Equatable, Sendable {
        case column(String)
        /// A row of the page on screen, counted from 1.
        case pageRow(Int)
        /// A row of the whole table in its present order and filter, counted from 1.
        case tableRow(Int)
        /// A cell of the page whose value was looked for; the row is counted from 0.
        case value(row: Int, column: String, text: String)

        public var title: String {
            switch self {
            case .column(let name): "Column \(name)"
            case .pageRow(let row): "Row \(row) of this page"
            case .tableRow(let row): "Row \(row) of the table"
            case .value(let row, let column, let text): "\(text.prefix(80).replacing("\n", with: " ")) · \(column), row \(row + 1)"
            }
        }
    }

    public var showsJumpBar = false
    /// The typed text and how it is looked for in the values: the letters in their order, or the text as it is.
    public var jumpSearch = TextSearch() { didSet { if jumpSearch != oldValue { jumpChoice = 0; findJumpTargets() } } }
    public var jumpText: String {
        get { jumpSearch.text }
        set { jumpSearch.text = newValue }
    }
    public private(set) var jumpChoice = 0
    public static let jumpLimit = 12

    /// What the typed text can mean, listed under the field.
    public private(set) var jumpTargets: [JumpTarget] = []

    /// A number is a row, any text is part of a column's name or of a value of the page. At most 1,000 values are listed.
    private func findJumpTargets() {
        jumpTargets = placeTargets
        guard let matcher = jumpSearch.matcher() else { return }
        var count = 0
        for row in 0..<displayRowCount {
            for (index, column) in visibleColumns {
                guard let value = displayValue(row: row, column: index), value != .null else { continue }
                let text = value.copyText
                guard matcher.matches(text) else { continue }
                jumpTargets.append(.value(row: row, column: column.name, text: text))
                count += 1
                if count == GridSearch.limit { return }
            }
        }
    }

    private var placeTargets: [JumpTarget] {
        let typed = jumpText.trimmingCharacters(in: .whitespaces)
        var targets: [JumpTarget] = []
        if let row = Int(typed), row >= 1 {
            if row <= displayRowCount { targets.append(.pageRow(row)) }
            let known = total ?? Int.max
            if !isQueryResult, row <= known, !(offset == 0 && row <= displayRowCount) { targets.append(.tableRow(row)) }
        }
        let names = columns.map(\.name)
        let found: [String]
        if typed.isEmpty {
            found = names
        } else {
            let lower = typed.lowercased()
            found = names.filter { $0.lowercased().hasPrefix(lower) } + names.filter { !$0.lowercased().hasPrefix(lower) && $0.lowercased().contains(lower) }
        }
        targets += found.prefix(Self.jumpLimit - targets.count).map { .column($0) }
        return targets
    }

    /// "Navigate > Jump...".
    public func openJumpBar() {
        guard !columns.isEmpty else { return }
        jumpText = ""
        jumpChoice = 0
        findJumpTargets()
        showsJumpBar = true
    }

    public func closeJumpBar() {
        showsJumpBar = false
    }

    /// ⌃N and ⌃P, ↓ and ↑: the next or the previous suggestion, round and round.
    public func moveJumpChoice(by step: Int) {
        let count = jumpTargets.count
        guard count > 0 else { return }
        jumpChoice = ((jumpChoice + step) % count + count) % count
    }

    /// Return: goes where the chosen suggestion says. With no suggestion the bar stays open.
    public func acceptJump() async {
        let targets = jumpTargets
        guard targets.indices.contains(jumpChoice) else { return }
        await jump(to: targets[jumpChoice])
    }

    public func jump(to target: JumpTarget) async {
        switch target {
        case .column(let name):
            jump(to: name)
        case .pageRow(let row):
            guard row >= 1, row <= displayRowCount else { return }
            selectedRows = IndexSet(integer: row - 1)
            request(.row(row - 1))
        case .tableRow(let row):
            guard row >= 1 else { return }
            let wanted = (row - 1) / max(limit, 1) * max(limit, 1)
            if wanted != offset {
                guard !blockedByChanges() else { return }
                offset = wanted
                await load()
            }
            let index = row - 1 - offset
            guard index >= 0, index < displayRowCount else {
                editProblem = "The table has no row \(row)."
                showsJumpBar = false
                return
            }
            selectedRows = IndexSet(integer: index)
            request(.row(index))
        case .value(let row, let name, _):
            if let index = columns.firstIndex(where: { $0.name == name }) { showCell(row: row, column: index) }
        }
        showsJumpBar = false
    }

    private func request(_ wanted: ColumnRequest) {
        columnRequest = wanted
        columnRequestRevision += 1
    }

    /// Shows or hides one column; the last visible one stays.
    public func setColumn(_ name: String, visible: Bool) {
        if visible {
            guard hiddenColumns.contains(name) else { return }
            hiddenColumns.remove(name)
            revision += 1
        } else {
            hideColumn(name)
        }
    }

    // MARK: Foreign keys

    /// Where the cell points, when its column is a foreign key and it holds a value.
    public func reference(row: Int, column: Int) -> GridReference? {
        guard column < columns.count, row < displayRowCount,
              let value = displayValue(row: row, column: column), value != .null,
              let info = columnInfo.first(where: { $0.name == columns[column].name })
        else { return nil }
        return info.reference
    }

    /// Opens the row the cell points at.
    public func follow(row: Int, column: Int) {
        guard let target = reference(row: row, column: column), let value = displayValue(row: row, column: column) else { return }
        onFollow?(target, value)
    }

    /// Starts the grid with one condition already applied (a table opened from a foreign key).
    public func presetFilter(column: String, value: GridValue) {
        var line = FilterLine(column: column)
        line.value = value.copyText
        guard let filter = try? line.filter() else { return }
        filterLines = [line]
        appliedFilters = [filter]
        appliedLineIDs = [line.id]
        appliedLines = [line.id: line]
        showsFilterBar = true
        offset = 0
    }

    /// Starts the grid with one condition written as SQL, shown as a "Raw SQL" line of the filter bar.
    public func presetRawFilter(_ condition: String) {
        var line = FilterLine(column: nil)
        line.value = condition
        guard let filter = try? line.filter() else { return }
        filterLines = [line]
        appliedFilters = [filter]
        appliedLineIDs = [line.id]
        appliedLines = [line.id: line]
        showsFilterBar = true
        offset = 0
    }
}

/// What "Quick Filter" offers for a cell, in TablePlus's order and groups.
public enum QuickFilter {
    public struct Choice: Equatable, Sendable {
        public let title: String
        public let op: GridFilterOperator
        public let value: String
    }

    /// `value` is the cell's; `nil` or NULL leaves only the two NULL tests.
    public static func choices(column: String, value: GridValue?) -> [[Choice]] {
        let nulls = [GridFilterOperator.isNull, .isNotNull].map { Choice(title: "\(column) \($0.rawValue)", op: $0, value: "") }
        guard let value, value != .null, case let text = value.display, !isPlaceholder(value) else { return [nulls] }
        func quoted(_ ops: [GridFilterOperator]) -> [Choice] {
            ops.map { Choice(title: "\(column) \($0.rawValue) '\(text)'", op: $0, value: text) }
        }
        let lists = [GridFilterOperator.inList, .notInList].map { Choice(title: "\(column) \($0.rawValue) (\(text))", op: $0, value: text) }
        return [
            quoted([.equal, .notEqual, .less, .greater, .lessOrEqual, .greaterOrEqual]),
            quoted([.contains, .notContains]),
            quoted([.hasPrefix, .hasSuffix]),
            lists,
            nulls,
        ]
    }

    /// Empty text and binary show a word in the grid that is not their value.
    private static func isPlaceholder(_ value: GridValue) -> Bool {
        switch value {
        case .text(let text): text.isEmpty
        case .binary: true
        default: false
        }
    }
}
