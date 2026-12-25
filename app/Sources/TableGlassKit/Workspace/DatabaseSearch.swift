import SwiftUI

/// "Search in Database": looks for a text in the rows of many tables, table after table.
@MainActor
@Observable
public final class DatabaseSearchModel {
    public enum Match: String, CaseIterable, Sendable {
        case contains = "Contains"
        case notContains = "Not contains"
        case equals = "="
        case hasPrefix = "Has prefix"
        case hasSuffix = "Has suffix"
    }

    public enum Scope: String, CaseIterable, Sendable {
        case all = "Search all items"
        case chosen = "Select items"
    }

    public enum Phase: Equatable, Sendable {
        case idle, running, paused, finished
    }

    public struct Hit: Identifiable, Equatable, Sendable {
        public var item: SidebarItem
        public var rows: Int
        /// The condition that found them, for the table's filter.
        public var condition: String
        public var id: String { item.id }
    }

    public var text = "" { didSet { if text != oldValue { edited() } } }
    public var match = Match.contains { didSet { if match != oldValue { edited() } } }
    public var scope = Scope.all { didSet { if scope != oldValue { edited() } } }
    /// The names of the items to search, for "Select items".
    public var chosen: [String] = [] { didSet { if chosen != oldValue { edited() } } }

    public private(set) var phase = Phase.idle
    public private(set) var hits: [Hit] = []
    /// Tables that could not be searched, with the reason.
    public private(set) var failures: [(name: String, reason: String)] = []
    public private(set) var searched = 0
    public private(set) var total = 0
    public private(set) var current = ""
    public private(set) var problem: String?

    public let items: [SidebarItem]
    @ObservationIgnored private let browser: TableBrowsing
    @ObservationIgnored private let driver: Driver
    @ObservationIgnored private var queue: [SidebarItem] = []
    @ObservationIgnored private var run = 0

    init(items: [SidebarItem], browser: TableBrowsing, driver: Driver) {
        self.items = items.filter(\.hasRows)
        self.browser = browser
        self.driver = driver
    }

    /// A change to what is searched for ends the search that was under way; its results stay until the next start.
    private func edited() {
        problem = nil
        if phase != .idle {
            run += 1
            phase = .idle
            queue = []
        }
    }

    public var buttonTitle: String {
        switch phase {
        case .idle, .finished: "Start Search"
        case .running: "Pause"
        case .paused: "Resume"
        }
    }

    public var unknownChosen: [String] {
        let known = Set(items.map(\.name))
        return chosen.filter { !known.contains($0) }
    }

    public var progressText: String {
        switch phase {
        case .idle: return ""
        case .running: return "Searching \(current) · \(searched) of \(total) tables"
        case .paused: return "Paused · \(searched) of \(total) tables searched"
        case .finished:
            let rows = hits.reduce(0) { $0 + $1.rows }
            if hits.isEmpty { return "No row matches in \(total) table\(total == 1 ? "" : "s")." }
            return "\(rows.formatted()) row\(rows == 1 ? "" : "s") in \(hits.count) of \(total) table\(total == 1 ? "" : "s")"
        }
    }

    /// The hits under their schema, schemas by name; one group without a heading when there is no schema.
    public var groups: [(schema: String?, hits: [Hit])] {
        let schemas = Set(hits.map { $0.item.schema })
        return schemas.sorted { ($0 ?? "") < ($1 ?? "") }.map { schema in (schema, hits.filter { $0.item.schema == schema }) }
    }

    // MARK: The condition

    func quoted(_ name: String) -> String {
        switch driver {
        case .mysql, .mariadb: "`" + name.replacingOccurrences(of: "`", with: "``") + "`"
        default: "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
    }

    /// The typed text as a LIKE pattern: its own %, _ and ! stand for themselves.
    static func pattern(_ text: String, _ match: Match) -> String {
        let plain = text.replacingOccurrences(of: "!", with: "!!").replacingOccurrences(of: "%", with: "!%").replacingOccurrences(of: "_", with: "!_")
        switch match {
        case .contains, .notContains: return "%" + plain + "%"
        case .hasPrefix: return plain + "%"
        case .hasSuffix: return "%" + plain
        case .equals: return text
        }
    }

    /// The WHERE condition that is true for a row with the text in any of the columns
    /// (for "Not contains": in none of them). Letters match whatever their case.
    public func condition(columns: [String]) -> String {
        let literal = "'" + Self.pattern(text, match).replacingOccurrences(of: "'", with: "''")
            .replacingOccurrences(of: "\\", with: driver == .mysql || driver == .mariadb ? "\\\\" : "\\") + "'"
        let type = driver == .mysql || driver == .mariadb ? "CHAR" : "TEXT"
        let like = driver == .postgres ? "ILIKE" : "LIKE"
        let tests = columns.map { column -> String in
            let value = "COALESCE(CAST(\(quoted(column)) AS \(type)), '')"
            if match == .equals { return driver == .postgres ? "LOWER(\(value)) = LOWER(\(literal))" : "\(value) = \(literal)" }
            return "\(value) \(like) \(literal) ESCAPE '!'"
        }
        let any = "(" + tests.joined(separator: " OR ") + ")"
        return match == .notContains ? "NOT " + any : any
    }

    // MARK: The run

    /// "Start Search", "Pause" and "Resume": one button.
    public func toggle() {
        switch phase {
        case .idle, .finished: start()
        case .running:
            run += 1
            phase = .paused
        case .paused:
            phase = .running
            work()
        }
    }

    private func start() {
        if text.isEmpty {
            problem = "Type the text to search for."
            return
        }
        var wanted = items
        if scope == .chosen {
            if chosen.isEmpty {
                problem = "Add the items to search, or choose \"\(Scope.all.rawValue)\"."
                return
            }
            if !unknownChosen.isEmpty {
                problem = "No item is named \(unknownChosen.map { "\"\($0)\"" }.joined(separator: ", "))."
                return
            }
            wanted = items.filter { chosen.contains($0.name) }
        }
        problem = nil
        hits = []
        failures = []
        searched = 0
        total = wanted.count
        queue = wanted
        if wanted.isEmpty {
            phase = .finished
            return
        }
        phase = .running
        work()
    }

    private func work() {
        run += 1
        let mine = run
        Task { await search(mine) }
    }

    private func search(_ mine: Int) async {
        while mine == run, phase == .running, let item = queue.first {
            current = item.name
            var hit: Hit?
            var failure: String?
            do {
                let columns = try await browser.columnInfo(table: item.name, schema: item.schema).map(\.name)
                if !columns.isEmpty {
                    let condition = condition(columns: columns)
                    let rows = try await browser.countRows(table: item.name, schema: item.schema, filters: [GridFilter(.rawSQL(condition))])
                    if rows > 0 { hit = Hit(item: item, rows: rows, condition: condition) }
                }
            } catch {
                failure = error.localizedDescription
            }
            // Paused or changed while the table was read: its answer still counts, the next table waits.
            // Another run may have counted it already (paused and resumed meanwhile): on to the next one.
            guard queue.first == item else { continue }
            queue.removeFirst()
            searched += 1
            if let hit { hits.append(hit) }
            if let failure { failures.append((item.name, failure)) }
        }
        if mine == run, phase == .running, queue.isEmpty {
            current = ""
            phase = .finished
        }
    }

    /// The search is left: nothing more is asked of the database.
    public func close() {
        run += 1
        phase = .idle
        queue = []
    }
}

extension WorkspaceModel {
    /// Whether the open connection can be searched: a SQL database that is connected.
    public var searchesDatabase: Bool {
        link == .connected && backend?.browser != nil && backend?.runner?.language == .sql && !sections.isEmpty
    }

    /// "Tools > Search in Database...": the search panel takes the place of the item list.
    public func openDatabaseSearch() {
        guard searchesDatabase, let browser = backend?.browser else { return }
        if rowSearch == nil {
            rowSearch = DatabaseSearchModel(items: sections.flatMap(\.items), browser: browser, driver: connection.driver)
        }
        showsSidebar = true
    }

    /// "Done" of the search panel.
    public func closeDatabaseSearch() {
        rowSearch?.close()
        rowSearch = nil
    }
}

/// The search panel, in the left sidebar in place of the lists.
struct DatabaseSearchPanel: View {
    @Bindable var search: DatabaseSearchModel
    let workspace: WorkspaceModel
    let style: AppStyle
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Search in Database")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(style.foreground.color)
                Spacer()
                Button("Done") { workspace.closeDatabaseSearch() }
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
                    .help("Back to the item list (Esc)")
                    .uiID("search.done")
            }
            TextField("", text: $search.text, prompt: Text("Text to search for").foregroundStyle(style.secondary))
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { search.toggle() }
                .uiID("search.text")
            Picker("", selection: $search.match) {
                ForEach(DatabaseSearchModel.Match.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .uiID("search.match", text: search.match.rawValue)
            Picker("", selection: $search.scope) {
                ForEach(DatabaseSearchModel.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .uiID("search.scope", text: search.scope.rawValue)
            if search.scope == .chosen {
                ItemTokenField(tokens: $search.chosen, names: search.items.map(\.name), identifier: "search.items")
                    .frame(height: 60)
                    .uiID("search.items", text: search.chosen.joined(separator: ","))
            }
            HStack {
                Button(search.buttonTitle) { search.toggle() }
                    .uiID("search.start", text: search.buttonTitle)
                if search.phase == .running { ProgressView().controlSize(.small) }
                Spacer()
            }
            if let problem = search.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(style[.failure])
                    .fixedSize(horizontal: false, vertical: true)
                    .uiID("search.problem", text: problem)
            }
            if search.total > 0, search.phase != .idle {
                ProgressView(value: Double(search.searched), total: Double(max(search.total, 1)))
                    .controlSize(.small)
            }
            if !search.progressText.isEmpty {
                Text(search.progressText)
                    .font(.caption)
                    .foregroundStyle(style.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .uiID("search.progress", text: search.progressText)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(search.groups, id: \.schema) { group in
                        if let schema = group.schema, search.groups.count > 1 || schema != "public" {
                            Text(schema)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(style.secondary)
                                .padding(.top, 4)
                        }
                        ForEach(group.hits) { hit in
                            Button {
                                workspace.openItemFiltered(hit.item, condition: hit.condition)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: hit.item.kind == .view ? "eye" : "tablecells")
                                        .frame(width: 16)
                                    Text(hit.item.name)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 4)
                                    Text("\(hit.rows.formatted()) row\(hit.rows == 1 ? "" : "s")")
                                        .font(.caption)
                                        .foregroundStyle(style.secondary)
                                }
                                .foregroundStyle(style.foreground.color)
                                .padding(.vertical, 3)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Open \(hit.item.name) with these rows filtered")
                            .uiID("search.hit.\(hit.item.name)", text: "\(hit.rows)")
                        }
                    }
                    if !search.failures.isEmpty {
                        Text("Not searched")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(style.secondary)
                            .padding(.top, 6)
                        ForEach(search.failures, id: \.name) { failure in
                            Text("\(failure.name): \(failure.reason)")
                                .font(.caption)
                                .foregroundStyle(style[.warning])
                                .fixedSize(horizontal: false, vertical: true)
                                .uiID("search.failure.\(failure.name)", text: failure.reason)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .onAppear { focused = true }
        .uiID("search.panel")
    }
}
