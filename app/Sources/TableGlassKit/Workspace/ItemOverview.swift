import SwiftUI

/// "Item overview": one grid with every table and view of the open database and what the server knows about each.
public enum ItemOverview {
    /// The statement that lists the items; `nil` for an engine that has no such list.
    public static func sql(for driver: Driver) -> String? {
        switch driver {
        case .postgres:
            """
            SELECT c.relname AS name,
                   CASE c.relkind WHEN 'v' THEN 'view' WHEN 'm' THEN 'materialized view' WHEN 'f' THEN 'foreign table' ELSE 'table' END AS kind,
                   n.nspname AS schema,
                   pg_get_userbyid(c.relowner) AS owner,
                   CASE WHEN c.relkind IN ('r', 'p', 'm') THEN GREATEST(c.reltuples, 0)::bigint END AS estimated_rows,
                   CASE WHEN c.relkind IN ('r', 'p', 'm') THEN pg_size_pretty(pg_total_relation_size(c.oid)) END AS total_size,
                   CASE WHEN c.relkind IN ('r', 'p', 'm') THEN pg_size_pretty(pg_table_size(c.oid)) END AS data_size,
                   CASE WHEN c.relkind IN ('r', 'p', 'm') THEN pg_size_pretty(pg_indexes_size(c.oid)) END AS index_size,
                   (SELECT count(*) FROM pg_attribute a WHERE a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped) AS columns,
                   obj_description(c.oid, 'pg_class') AS comment
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE c.relkind IN ('r', 'p', 'v', 'm', 'f') AND n.nspname = current_schema()
            ORDER BY lower(c.relname), c.relname
            """
        case .mysql, .mariadb:
            """
            SELECT TABLE_NAME AS name,
                   CASE TABLE_TYPE WHEN 'VIEW' THEN 'view' ELSE 'table' END AS kind,
                   ENGINE AS engine,
                   TABLE_ROWS AS estimated_rows,
                   DATA_LENGTH AS data_bytes,
                   INDEX_LENGTH AS index_bytes,
                   AUTO_INCREMENT AS next_auto_increment,
                   TABLE_COLLATION AS collation,
                   CREATE_TIME AS created,
                   UPDATE_TIME AS updated,
                   TABLE_COMMENT AS comment
            FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = DATABASE()
            ORDER BY LOWER(TABLE_NAME), TABLE_NAME
            """
        case .sqlite:
            """
            SELECT m.name AS name,
                   m.type AS kind,
                   (SELECT count(*) FROM pragma_table_info(m.name)) AS columns,
                   (SELECT count(*) FROM pragma_index_list(m.name)) AS indexes,
                   m.sql AS definition
            FROM sqlite_master m
            WHERE m.type IN ('table', 'view') AND m.name NOT LIKE 'sqlite_%'
            ORDER BY lower(m.name), m.name
            """
        case .redis, .valkey, .mongodb:
            nil
        }
    }
}

extension WorkspaceModel {
    /// Whether the open connection has an item overview.
    public var hasItemOverview: Bool {
        link == .connected && backend?.runner != nil && ItemOverview.sql(for: connection.driver) != nil
    }

    /// "Item overview" of the item menu: shows the tab, opening it when there is none, and reads the list.
    public func openItemOverview() {
        guard hasItemOverview else { return }
        if let open = tabs.first(where: { $0.kind == .overview }) {
            select(open.id)
        } else {
            newTab(.overview)
        }
        Task { await loadItemOverview() }
    }

    /// Reads the list again.
    public func loadItemOverview() async {
        guard let runner = backend?.runner, let sql = ItemOverview.sql(for: connection.driver), !isLoadingOverview else { return }
        isLoadingOverview = true
        defer { isLoadingOverview = false }
        let outcome = await runner.run(sql: sql, maxRows: nil)
        if let failure = outcome.failure {
            overviewProblem = failure
            return
        }
        guard let result = outcome.results.last, !result.columns.isEmpty else {
            overviewProblem = "The server sent no list of items."
            return
        }
        let grid = TableGridModel(
            table: "Item overview", schema: nil, browser: ResultRows(columns: result.columns, rows: result.rows),
            readOnlyReason: "The overview is a list to read. Change an item in its own tab.", isQueryResult: true, limit: max(result.rows.count, 1)
        )
        grid.exportPlace = { [weak self] in self?.exportPlace(nil) ?? .init() }
        grid.resultRowCount = result.rows.count
        await grid.reload()
        overviewGrid = grid
        overviewProblem = nil
    }

    /// The item of the list that an overview row names.
    public func item(named name: String) -> SidebarItem? {
        sections.lazy.flatMap(\.items).first { $0.name == name && $0.hasRows }
    }

    /// Opens the item of the selected overview row, as a double-click on it in the list would.
    public func openSelectedOverviewItem() {
        guard let grid = overviewGrid, let row = grid.selectedRows.first, row < grid.displayRowCount,
              let column = grid.columns.firstIndex(where: { $0.name == "name" }),
              case .text(let name)? = grid.displayValue(row: row, column: column), let item = item(named: name)
        else { return }
        openItem(item)
    }
}

/// The overview tab: the grid, with a line on top that says what it is.
struct ItemOverviewView: View {
    let model: WorkspaceModel
    let style: AppStyle

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(model.overviewGrid.map { "\($0.displayRowCount) item\($0.displayRowCount == 1 ? "" : "s") in \(model.activeConnection.database.isEmpty ? "this database" : model.activeConnection.database)" } ?? "Reading the items…")
                    .font(.callout)
                    .foregroundStyle(style.secondary)
                    .uiID("overview.count", text: model.overviewGrid.map { "\($0.displayRowCount)" } ?? "")
                Spacer()
                Button("Open Item") { model.openSelectedOverviewItem() }
                    .controlSize(.small)
                    .disabled(model.overviewGrid?.selectedRows.isEmpty ?? true)
                    .help("Open the selected item in its own tab")
                    .uiID("overview.open")
                Button {
                    Task { await model.loadItemOverview() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(model.isLoadingOverview)
                .help("Refresh")
                .accessibilityLabel("Refresh")
                .uiID("overview.refresh")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()
            if let problem = model.overviewProblem {
                Placeholder(symbol: "exclamationmark.triangle", title: "The items could not be read", text: problem, style: style)
                    .uiID("overview.problem", text: problem)
            } else if let grid = model.overviewGrid {
                TableContentView(model: grid, style: style)
                    .id(ObjectIdentifier(grid))
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
