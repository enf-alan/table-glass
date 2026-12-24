import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// One table of the diagram.
public struct DiagramTable: Equatable, Sendable, Identifiable {
    public struct Column: Equatable, Sendable {
        public var name: String
        public var type: String
        public var isKey: Bool
        public var isForeign = false
    }

    public var name: String
    public var columns: [Column]
    public var id: String { name }

    public init(name: String, columns: [Column]) {
        self.name = name
        self.columns = columns
    }
}

/// A foreign key column and the column it points to.
public struct DiagramLink: Equatable, Sendable, Hashable {
    public var fromTable: String
    public var fromColumn: String
    public var toTable: String
    /// `nil` when the engine did not say: the other table's primary key.
    public var toColumn: String?

    public init(fromTable: String, fromColumn: String, toTable: String, toColumn: String?) {
        self.fromTable = fromTable
        self.fromColumn = fromColumn
        self.toTable = toTable
        self.toColumn = toColumn
    }
}

/// The statements and the arithmetic of the diagram.
public enum Diagram {
    /// The columns of every table: table, column, type, whether it is in the primary key.
    public static func columnsSQL(for driver: Driver) -> String? {
        switch driver {
        case .postgres:
            """
            SELECT c.relname AS table_name, a.attname AS column_name, format_type(a.atttypid, a.atttypmod) AS type,
                   EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = c.oid AND i.indisprimary AND a.attnum = ANY(i.indkey)) AS is_key
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            JOIN pg_attribute a ON a.attrelid = c.oid
            WHERE c.relkind IN ('r', 'p') AND n.nspname = current_schema() AND a.attnum > 0 AND NOT a.attisdropped
            ORDER BY c.relname, a.attnum
            """
        case .mysql, .mariadb:
            """
            SELECT c.TABLE_NAME AS table_name, c.COLUMN_NAME AS column_name, c.COLUMN_TYPE AS type, c.COLUMN_KEY = 'PRI' AS is_key
            FROM information_schema.COLUMNS c
            JOIN information_schema.TABLES t ON t.TABLE_SCHEMA = c.TABLE_SCHEMA AND t.TABLE_NAME = c.TABLE_NAME
            WHERE c.TABLE_SCHEMA = DATABASE() AND t.TABLE_TYPE = 'BASE TABLE'
            ORDER BY c.TABLE_NAME, c.ORDINAL_POSITION
            """
        case .sqlite:
            """
            SELECT m.name AS table_name, p.name AS column_name, p.type AS type, p.pk > 0 AS is_key
            FROM sqlite_master m JOIN pragma_table_info(m.name) p
            WHERE m.type = 'table' AND m.name NOT LIKE 'sqlite_%'
            ORDER BY m.name, p.cid
            """
        case .redis, .valkey, .mongodb:
            nil
        }
    }

    /// The foreign keys: table, column, the table and column it points to.
    public static func linksSQL(for driver: Driver) -> String? {
        switch driver {
        case .postgres:
            """
            SELECT c.relname AS from_table, a.attname AS from_column, rc.relname AS to_table, ra.attname AS to_column
            FROM pg_constraint k
            JOIN pg_class c ON c.oid = k.conrelid
            JOIN pg_namespace n ON n.oid = c.relnamespace
            JOIN pg_class rc ON rc.oid = k.confrelid
            JOIN LATERAL unnest(k.conkey, k.confkey) AS u(col, refcol) ON true
            JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum = u.col
            JOIN pg_attribute ra ON ra.attrelid = rc.oid AND ra.attnum = u.refcol
            WHERE k.contype = 'f' AND n.nspname = current_schema()
            ORDER BY 1, 2
            """
        case .mysql, .mariadb:
            """
            SELECT TABLE_NAME AS from_table, COLUMN_NAME AS from_column, REFERENCED_TABLE_NAME AS to_table, REFERENCED_COLUMN_NAME AS to_column
            FROM information_schema.KEY_COLUMN_USAGE
            WHERE TABLE_SCHEMA = DATABASE() AND REFERENCED_TABLE_NAME IS NOT NULL
            ORDER BY 1, 2
            """
        case .sqlite:
            """
            SELECT m.name AS from_table, f."from" AS from_column, f."table" AS to_table, f."to" AS to_column
            FROM sqlite_master m JOIN pragma_foreign_key_list(m.name) f
            WHERE m.type = 'table' AND m.name NOT LIKE 'sqlite_%'
            ORDER BY 1, 2
            """
        case .redis, .valkey, .mongodb:
            nil
        }
    }

    static func text(_ value: GridValue) -> String? {
        switch value {
        case .null: nil
        case .bool(let flag): flag ? "true" : "false"
        default: value.display
        }
    }

    static func flag(_ value: GridValue) -> Bool {
        ["true", "t", "1", "yes"].contains((text(value) ?? "").lowercased())
    }

    /// The tables of the columns' rows, in the order they came, with the foreign key columns marked.
    public static func tables(columns rows: [[GridValue]], links: [DiagramLink]) -> [DiagramTable] {
        var order: [String] = []
        var byName: [String: DiagramTable] = [:]
        let foreign = Set(links.map { $0.fromTable + "\u{0}" + $0.fromColumn })
        for row in rows where row.count >= 4 {
            guard let table = text(row[0]), let column = text(row[1]) else { continue }
            if byName[table] == nil {
                byName[table] = DiagramTable(name: table, columns: [])
                order.append(table)
            }
            byName[table]?.columns.append(.init(
                name: column, type: text(row[2]) ?? "", isKey: flag(row[3]), isForeign: foreign.contains(table + "\u{0}" + column)
            ))
        }
        return order.compactMap { byName[$0] }
    }

    public static func links(_ rows: [[GridValue]]) -> [DiagramLink] {
        var seen = Set<DiagramLink>()
        return rows.compactMap { row in
            guard row.count >= 4, let from = text(row[0]), let column = text(row[1]), let to = text(row[2]) else { return nil }
            let link = DiagramLink(fromTable: from, fromColumn: column, toTable: to, toColumn: text(row[3]))
            return seen.insert(link).inserted ? link : nil
        }
    }

    // MARK: Layout

    public static let boxWidth: CGFloat = 230
    public static let headerHeight: CGFloat = 30
    public static let rowHeight: CGFloat = 20
    /// A table with more columns shows this many and a line that counts the rest.
    public static let shownColumns = 24
    static let gapX: CGFloat = 90
    static let gapY: CGFloat = 28
    static let margin: CGFloat = 30
    static let columnHeight: CGFloat = 1500

    public static func size(of table: DiagramTable) -> CGSize {
        let rows = min(table.columns.count, shownColumns) + (table.columns.count > shownColumns ? 1 : 0)
        return CGSize(width: boxWidth, height: headerHeight + CGFloat(max(rows, 1)) * rowHeight + 6)
    }

    /// How far a table is from the tables that point to nothing: 0 for those, one more than
    /// the farthest table it points to for the others. A circle of keys does not go round for ever.
    public static func levels(_ tables: [DiagramTable], _ links: [DiagramLink]) -> [String: Int] {
        let names = Set(tables.map(\.name))
        var parents: [String: Set<String>] = [:]
        for link in links where link.fromTable != link.toTable && names.contains(link.toTable) && names.contains(link.fromTable) {
            parents[link.fromTable, default: []].insert(link.toTable)
        }
        var levels: [String: Int] = [:]
        func level(_ name: String, _ path: Set<String>) -> Int {
            if let known = levels[name] { return known }
            if path.contains(name) { return 0 }
            let above = (parents[name] ?? []).sorted().map { level($0, path.union([name])) }
            let mine = above.max().map { $0 + 1 } ?? 0
            if path.isEmpty { levels[name] = mine }
            return mine
        }
        for table in tables { _ = level(table.name, []) }
        return levels
    }

    /// Where each table's top left corner goes: the linked tables in columns by level, left to right,
    /// then the tables with no link at all in columns after them.
    public static func layout(_ tables: [DiagramTable], _ links: [DiagramLink]) -> [String: CGPoint] {
        let levels = levels(tables, links)
        let linked = Set(links.flatMap { [$0.fromTable, $0.toTable] })
        var groups: [[DiagramTable]] = []
        let withLinks = tables.filter { linked.contains($0.name) }
        for level in Set(withLinks.map { levels[$0.name] ?? 0 }).sorted() {
            groups.append(withLinks.filter { (levels[$0.name] ?? 0) == level }.sorted { $0.name.lowercased() < $1.name.lowercased() })
        }
        let alone = tables.filter { !linked.contains($0.name) }.sorted { $0.name.lowercased() < $1.name.lowercased() }
        if !alone.isEmpty { groups.append(alone) }

        var places: [String: CGPoint] = [:]
        var x = margin
        for group in groups {
            var y = margin
            for table in group {
                let height = size(of: table).height
                if y > margin, y + height > columnHeight {
                    x += boxWidth + gapX
                    y = margin
                }
                places[table.name] = CGPoint(x: x, y: y)
                y += height + gapY
            }
            x += boxWidth + gapX
        }
        return places
    }

    /// The area that holds every table, with a margin.
    public static func canvas(_ tables: [DiagramTable], _ places: [String: CGPoint]) -> CGSize {
        var width: CGFloat = 400, height: CGFloat = 300
        for table in tables {
            guard let at = places[table.name] else { continue }
            let size = size(of: table)
            width = max(width, at.x + size.width + margin)
            height = max(height, at.y + size.height + margin)
        }
        return CGSize(width: width, height: height)
    }

    /// The middle of a column's line in its table's box, counted from the box's top.
    static func rowOffset(_ table: DiagramTable, column: String?) -> CGFloat {
        let index = column.flatMap { name in table.columns.firstIndex { $0.name == name } }
            ?? table.columns.firstIndex(where: \.isKey) ?? 0
        return headerHeight + (CGFloat(min(index, shownColumns)) + 0.5) * rowHeight
    }
}

/// The diagram of one database: its tables, its foreign keys and where each box is.
@MainActor
@Observable
public final class DiagramModel {
    public private(set) var tables: [DiagramTable] = []
    public private(set) var links: [DiagramLink] = []
    public private(set) var positions: [String: CGPoint] = [:]
    public private(set) var zoom: CGFloat = 1
    public private(set) var problem: String?
    public private(set) var isLoading = false
    public private(set) var hasLoaded = false
    /// What an export or the like wants to say.
    public var message: String?

    @ObservationIgnored private let runner: QueryRunning
    @ObservationIgnored private let driver: Driver
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let place: String
    @ObservationIgnored private var dragStart: (table: String, at: CGPoint)?
    public let title: String

    static let positionsKey = "diagram.positions"
    public static let zoomSteps: [CGFloat] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2]

    init(runner: QueryRunning, driver: Driver, defaults: UserDefaults, place: String, title: String) {
        self.runner = runner
        self.driver = driver
        self.defaults = defaults
        self.place = place
        self.title = title
    }

    public var summary: String {
        "\(tables.count) table\(tables.count == 1 ? "" : "s"), \(links.count) foreign key column\(links.count == 1 ? "" : "s")"
    }

    public var canvas: CGSize { Diagram.canvas(tables, positions) }

    /// Reads the tables and the keys. Boxes the user moved stay where they were put.
    public func load() async {
        guard !isLoading, let columnsSQL = Diagram.columnsSQL(for: driver), let linksSQL = Diagram.linksSQL(for: driver) else { return }
        isLoading = true
        defer {
            isLoading = false
            hasLoaded = true
        }
        let columns = await runner.run(sql: columnsSQL, maxRows: nil)
        if let failure = columns.failure {
            problem = failure
            return
        }
        let keys = await runner.run(sql: linksSQL, maxRows: nil)
        if let failure = keys.failure {
            problem = failure
            return
        }
        let links = Diagram.links(keys.results.last?.rows ?? [])
        let tables = Diagram.tables(columns: columns.results.last?.rows ?? [], links: links)
        self.links = links.filter { link in tables.contains { $0.name == link.toTable } }
        self.tables = tables
        problem = nil
        var places = Diagram.layout(tables, self.links)
        for (name, at) in saved() where places[name] != nil { places[name] = at }
        positions = places
    }

    private func saved() -> [String: CGPoint] {
        let all = defaults.dictionary(forKey: Self.positionsKey) as? [String: [String: [Double]]] ?? [:]
        return (all[place] ?? [:]).compactMapValues { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
    }

    private func save(_ moved: [String: CGPoint]) {
        var all = defaults.dictionary(forKey: Self.positionsKey) as? [String: [String: [Double]]] ?? [:]
        all[place] = moved.isEmpty ? nil : moved.mapValues { [Double($0.x), Double($0.y)] }
        defaults.set(all, forKey: Self.positionsKey)
    }

    /// A drag of a table's box: `translation` is how far the pointer went on screen since the drag began.
    public func drag(_ table: String, translation: CGSize) {
        guard let now = positions[table] else { return }
        if dragStart?.table != table { dragStart = (table, now) }
        guard let start = dragStart else { return }
        positions[table] = CGPoint(
            x: max(0, start.at.x + translation.width / zoom),
            y: max(0, start.at.y + translation.height / zoom)
        )
    }

    /// The drag is over: the place is remembered for this database.
    public func endDrag() {
        guard let moved = dragStart?.table, let at = positions[moved] else { return }
        dragStart = nil
        var all = saved()
        all[moved] = at
        save(all)
    }

    /// "Reset layout": every box back where the app would put it.
    public func resetLayout() {
        save([:])
        positions = Diagram.layout(tables, links)
    }

    public var canZoomIn: Bool { zoom < (Self.zoomSteps.last ?? 2) }
    public var canZoomOut: Bool { zoom > (Self.zoomSteps.first ?? 0.25) }

    public func zoomIn() {
        zoom = Self.zoomSteps.first { $0 > zoom + 0.001 } ?? zoom
    }

    public func zoomOut() {
        zoom = Self.zoomSteps.last { $0 < zoom - 0.001 } ?? zoom
    }

    /// The two ends of a link's line, at the sides of the boxes that face each other.
    func ends(of link: DiagramLink) -> (from: CGPoint, to: CGPoint)? {
        guard let from = tables.first(where: { $0.name == link.fromTable }), let to = tables.first(where: { $0.name == link.toTable }),
              let a = positions[from.name], let b = positions[to.name] else { return nil }
        let ay = a.y + Diagram.rowOffset(from, column: link.fromColumn)
        let by = b.y + Diagram.rowOffset(to, column: link.toColumn)
        if from.name == to.name {
            return (CGPoint(x: a.x + Diagram.boxWidth, y: ay), CGPoint(x: b.x + Diagram.boxWidth, y: by))
        }
        // The line leaves each box on the side nearer the other box.
        let fromRight = a.x + Diagram.boxWidth / 2 < b.x + Diagram.boxWidth / 2
        return (
            CGPoint(x: fromRight ? a.x + Diagram.boxWidth : a.x, y: ay),
            CGPoint(x: fromRight ? b.x : b.x + Diagram.boxWidth, y: by)
        )
    }
}

extension WorkspaceModel {
    /// Whether the open connection has a diagram: a SQL database that is connected.
    public var hasDiagram: Bool {
        link == .connected && backend?.runner != nil && Diagram.columnsSQL(for: connection.driver) != nil
    }

    /// "Show Diagram": shows the diagram's tab, opening it when there is none.
    public func openDiagram() {
        guard hasDiagram, let runner = backend?.runner else { return }
        if let open = tabs.first(where: { $0.kind == .diagram }) {
            select(open.id)
            return
        }
        let tab = newTab(.diagram)
        let database = activeConnection.database
        let model = DiagramModel(
            runner: runner, driver: connection.driver, defaults: pinDefaults, place: localListsPlace,
            title: database.isEmpty ? connection.name : database
        )
        diagrams[tab] = model
        Task { await model.load() }
    }

    /// Opens a table of the diagram, as a double-click on it in the list would.
    public func openDiagramTable(_ name: String) {
        guard let item = sections.lazy.flatMap(\.items).first(where: { $0.name == name && $0.kind == .table }) else { return }
        openItem(item, inNewTab: true)
    }
}

/// The diagram's tab.
struct DiagramView: View {
    @Bindable var model: DiagramModel
    let workspace: WorkspaceModel
    let style: AppStyle

    var body: some View {
        VStack(spacing: 0) {
            bar
            Divider()
            if let problem = model.problem {
                Placeholder(symbol: "exclamationmark.triangle", title: "The diagram could not be read", text: problem, style: style)
                    .uiID("diagram.problem", text: problem)
            } else if !model.hasLoaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.tables.isEmpty {
                Placeholder(symbol: "rectangle.connected.to.line.below", title: "No tables", text: "This database has no table to draw.", style: style)
                    .uiID("diagram.empty")
            } else {
                ScrollView([.horizontal, .vertical]) {
                    DiagramCanvas(model: model, style: style, open: { workspace.openDiagramTable($0) })
                        .frame(width: model.canvas.width, height: model.canvas.height, alignment: .topLeading)
                        .scaleEffect(model.zoom, anchor: .topLeading)
                        .frame(width: model.canvas.width * model.zoom, height: model.canvas.height * model.zoom, alignment: .topLeading)
                }
                .defaultScrollAnchor(.topLeading)
            }
        }
    }

    private var bar: some View {
        HStack(spacing: 8) {
            Text(model.hasLoaded ? model.summary : "Reading the tables…")
                .font(.callout)
                .foregroundStyle(style.secondary)
                .uiID("diagram.count", text: model.hasLoaded ? model.summary : "")
            if let message = model.message {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(style.secondary)
                    .lineLimit(1)
                    .uiID("diagram.message", text: message)
            }
            Spacer()
            Text("Drag a table to move it · double-click to open it")
                .font(.caption)
                .foregroundStyle(style.secondary)
                .lineLimit(1)
                .layoutPriority(-1)
            if ChatSettings.shared.isOn {
                Button { workspace.showAssistant() } label: { Image(systemName: "sparkles") }
                    .help("Ask the Assistant").accessibilityLabel("Assistant").uiID("diagram.assistant")
            }
            Button("Reset layout") { model.resetLayout() }
                .help("Put every table back where the app would place it")
                .uiID("diagram.reset")
            icon("minus.magnifyingglass", "Zoom out", "diagram.zoomOut", enabled: model.canZoomOut) { model.zoomOut() }
            Text("\(Int((model.zoom * 100).rounded()))%")
                .font(.callout.monospacedDigit())
                .frame(width: 44)
                .uiID("diagram.zoom", text: "\(Int((model.zoom * 100).rounded()))%")
            icon("plus.magnifyingglass", "Zoom in", "diagram.zoomIn", enabled: model.canZoomIn) { model.zoomIn() }
            icon("square.and.arrow.down", "Download as a picture", "diagram.export", enabled: !model.tables.isEmpty) { export() }
            icon("arrow.clockwise", "Refresh", "diagram.refresh", enabled: !model.isLoading) { Task { await model.load() } }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func icon(_ symbol: String, _ name: String, _ id: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .disabled(!enabled)
            .help(name)
            .accessibilityLabel(name)
            .uiID(id)
    }

    /// Saves the whole diagram, at twice its size, as a PNG file.
    private func export() {
        var url: URL?
        #if DEBUG
        url = DebugDriver.panelURL()
        #endif
        if url == nil {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(model.title) diagram.png"
            panel.allowedContentTypes = [.png]
            guard panel.runModal() == .OK else { return }
            url = panel.url
        }
        guard let url else { return }
        let picture = DiagramCanvas(model: model, style: style, open: { _ in }, forPicture: true)
            .frame(width: model.canvas.width, height: model.canvas.height, alignment: .topLeading)
            .background(style.background.color)
        let renderer = ImageRenderer(content: picture)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            model.message = "The picture could not be made."
            return
        }
        do {
            try data.write(to: url)
            model.message = "Saved \(url.lastPathComponent)"
        } catch {
            model.message = "The picture could not be saved: \(error.localizedDescription)"
        }
    }
}

/// The boxes and the lines, at their natural size.
private struct DiagramCanvas: View {
    let model: DiagramModel
    let style: AppStyle
    let open: (String) -> Void
    /// For the saved picture: the boxes alone, without what only a window can hold (gestures, test marks).
    var forPicture = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for link in model.links {
                    guard let ends = model.ends(of: link) else { continue }
                    var path = Path()
                    path.move(to: ends.from)
                    if link.fromTable == link.toTable {
                        // A table that points to itself: a loop out of its right side.
                        let out = ends.from.x + 44
                        path.addCurve(to: ends.to, control1: CGPoint(x: out, y: ends.from.y), control2: CGPoint(x: out, y: ends.to.y))
                    } else {
                        let reach = max(40, abs(ends.to.x - ends.from.x) / 2)
                        let leaves: CGFloat = ends.from.x <= ends.to.x ? 1 : -1
                        path.addCurve(
                            to: ends.to,
                            control1: CGPoint(x: ends.from.x + reach * leaves, y: ends.from.y),
                            control2: CGPoint(x: ends.to.x - reach * leaves, y: ends.to.y)
                        )
                    }
                    context.stroke(path, with: .color(style.accent.color.opacity(0.75)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                    // A dot at the column that is pointed to.
                    context.fill(Path(ellipseIn: CGRect(x: ends.to.x - 3.5, y: ends.to.y - 3.5, width: 7, height: 7)), with: .color(style.accent.color))
                }
            }
            .allowsHitTesting(false)
            ForEach(model.tables) { table in
                let at = model.positions[table.name] ?? .zero
                if forPicture {
                    DiagramBox(table: table, style: style, forPicture: true)
                        .offset(x: at.x, y: at.y)
                } else {
                DiagramBox(table: table, style: style)
                    .offset(x: at.x, y: at.y)
                    .gesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .global)
                            .onChanged { model.drag(table.name, translation: $0.translation) }
                            .onEnded { _ in model.endDrag() }
                    )
                    .simultaneousGesture(TapGesture(count: 2).onEnded { open(table.name) })
                    .uiID("diagram.table.\(table.name)", text: "\(Int(at.x)),\(Int(at.y))")
                }
            }
        }
    }
}

private struct DiagramBox: View {
    let table: DiagramTable
    let style: AppStyle
    var forPicture = false

    var body: some View {
        let size = Diagram.size(of: table)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "tablecells")
                    .font(.caption)
                Text(table.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .foregroundStyle(style.foreground.color)
            .padding(.horizontal, 9)
            .frame(height: Diagram.headerHeight)
            .frame(maxWidth: .infinity)
            .background(style.accent.color.opacity(0.22))
            ForEach(Array(table.columns.prefix(Diagram.shownColumns).enumerated()), id: \.offset) { _, column in
                HStack(spacing: 5) {
                    Image(systemName: column.isKey ? "key.fill" : column.isForeign ? "link" : "circle.fill")
                        .font(.system(size: column.isKey || column.isForeign ? 9 : 4))
                        .foregroundStyle(column.isKey ? Color.yellow : column.isForeign ? style.accent.color : style.secondary.opacity(0.5))
                        .frame(width: 12)
                        .accessibilityLabel(column.isKey ? "Primary key" : column.isForeign ? "Foreign key" : "")
                    Text(column.name)
                        .font(.system(size: 12))
                        .foregroundStyle(style.foreground.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(column.type)
                        .font(.system(size: 11))
                        .foregroundStyle(style.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 96, alignment: .trailing)
                }
                .padding(.horizontal, 8)
                .frame(height: Diagram.rowHeight)
            }
            if table.columns.count > Diagram.shownColumns {
                Text("… \(table.columns.count - Diagram.shownColumns) more columns")
                    .font(.system(size: 11))
                    .foregroundStyle(style.secondary)
                    .padding(.horizontal, 8)
                    .frame(height: Diagram.rowHeight)
            }
            Spacer(minLength: 0)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .background(style.background.color)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(style.foreground.color.opacity(0.22), lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
        .modifier(BoxHelp(text: forPicture ? nil : "\(table.name): \(table.columns.count) column\(table.columns.count == 1 ? "" : "s")"))
    }
}

/// A tooltip, left out of the saved picture: a picture has nothing to hover over.
private struct BoxHelp: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        if let text { content.help(text) } else { content }
    }
}
