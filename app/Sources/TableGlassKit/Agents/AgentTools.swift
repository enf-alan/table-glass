import Foundation

/// One thing an AI agent can ask for.
struct AgentTool: Sendable {
    typealias Work = @MainActor @Sendable (AgentDesk, AgentCaller, JSONValue) async throws -> AgentAnswer

    var name: String
    var title: String
    var about: String
    /// The parameters, as a JSON Schema: name, type, what it is, whether it is needed.
    var parameters: [Parameter] = []
    var changes = false
    /// Under which heading the activity log lists it.
    var category: String
    var work: Work

    struct Parameter: Sendable {
        var name: String
        var schema: JSONValue
        var isNeeded: Bool

        static func text(_ name: String, _ about: String, needed: Bool = false) -> Parameter {
            Parameter(name: name, schema: .object(["type": .string("string"), "description": .string(about)]), isNeeded: needed)
        }
        static func choice(_ name: String, _ about: String, _ values: [String], needed: Bool = false) -> Parameter {
            Parameter(name: name, schema: .object(["type": .string("string"), "enum": .array(values.map { .string($0) }), "description": .string(about)]), isNeeded: needed)
        }
        static func texts(_ name: String, _ about: String, needed: Bool = false) -> Parameter {
            Parameter(name: name, schema: .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string(about)]), isNeeded: needed)
        }
        static func flag(_ name: String, _ about: String) -> Parameter {
            Parameter(name: name, schema: .object(["type": .string("boolean"), "description": .string(about)]), isNeeded: false)
        }
        static func number(_ name: String, _ about: String, needed: Bool = false) -> Parameter {
            Parameter(name: name, schema: .object(["type": .string("integer"), "description": .string(about)]), isNeeded: needed)
        }
    }

    var schema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object(parameters.map { JSONField($0.name, $0.schema) }),
            "required": .array(parameters.filter(\.isNeeded).map { .string($0.name) }),
            "additionalProperties": .bool(false),
        ])
    }
}

/// What a tool gives back, and what the activity log says about it.
struct AgentAnswer: Sendable {
    var text: String
    var connection = ""
    var query = ""

    init(_ text: String, connection: String = "", query: String = "") {
        self.text = text
        self.connection = connection
        self.query = query
    }

    init(_ json: JSONValue, connection: String = "") { self.init(json.text, connection: connection) }
}

extension JSONValue {
    var boolValue: Bool? { if case .bool(let flag) = self { flag } else { nil } }

    /// A number the way JSON writes it; text when it is none (such as NaN).
    static func plain(_ value: GridValue) -> JSONValue {
        switch value {
        case .null, .absent: .null
        case .bool(let flag): .bool(flag)
        case .number(let text):
            // Long numbers stay text: readers of JSON would round them.
            text.count <= 15 && (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) is NSNumber ? .number(text) : .string(text)
        case .binary(let data): .string(data.count > 256 ? "0x\(data.prefix(256).map { String(format: "%02X", $0) }.joined())… (\(data.count) bytes)" : value.display)
        default: .string(value.copyText)
        }
    }

    /// Strict JSON from outside the app.
    init(strict data: Data) throws {
        func make(_ value: Any) -> JSONValue {
            switch value {
            case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): .bool(number.boolValue)
            case let number as NSNumber: .number(number.stringValue)
            case let text as String: .string(text)
            case let items as [Any]: .array(items.map(make))
            case let fields as [String: Any]: .object(fields.sorted { $0.key < $1.key }.map { JSONField($0.key, make($0.value)) })
            default: .null
            }
        }
        self = make(try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed))
    }
}

/// The rows of a result as an agent reads them, cut where they would fill its memory.
enum AgentRows {
    static let standardRows = 500, mostRows = 5000, mostText = 200_000

    static func text(_ results: [QueryResult]) -> String {
        var left = mostText
        let parts = results.map { result -> JSONValue in
            guard !result.columns.isEmpty else {
                return .object(["rows_affected": result.rowsAffected.map { .number("\($0)") } ?? .null, "elapsed_ms": .number(String(format: "%.1f", result.elapsedMs))])
            }
            var rows: [JSONValue] = []
            for row in result.rows {
                let line = JSONValue.array(row.map(JSONValue.plain))
                left -= line.text.utf8.count
                // The first row always shows what the rows are like.
                if left < 0, !rows.isEmpty { break }
                rows.append(line)
            }
            var fields: [JSONField] = [
                JSONField("columns", .array(result.columns.map { .object(["name": .string($0.name), "type": .string($0.typeName)]) })),
                JSONField("rows", .array(rows)),
                JSONField("row_count", .number("\(rows.count)")),
                JSONField("elapsed_ms", .number(String(format: "%.1f", result.elapsedMs))),
            ]
            if result.truncated || rows.count < result.rows.count {
                fields.append(JSONField("note", .string("There are more rows than these. Use LIMIT, a WHERE or an aggregate to get what you need.")))
            }
            return .object(fields)
        }
        return (parts.count == 1 ? parts[0] : .array(parts)).text
    }
}

enum AgentTools {
    private static let workspaceID = AgentTool.Parameter.text("workspace_id", "Which open connection, from list_open_connections. Not needed when only one is open.")
    private static let maxRows = AgentTool.Parameter.number("max_rows", "At most this many rows for each statement; \(AgentRows.standardRows) when left out, \(AgentRows.mostRows) at most.")

    /// All of them, in the order they are listed.
    static let all: [AgentTool] = database + ConnectionTools.all + saved + BoardTools.all

    static func named(_ name: String) -> AgentTool? { all.first { $0.name == name } }

    @MainActor private static func about(_ connection: SavedConnection, _ desk: AgentDesk, _ caller: AgentCaller) -> JSONValue {
        let groups = desk.environment.groups(connection.id).map(\.name)
        // No user, no password, no key files: an agent opens a connection by its id.
        return .object([
            "connection_id": .string(connection.id.uuidString), "name": .string(connection.title), "driver": .string(connection.driver.displayName),
            "host": .string(connection.host), "database": .string(connection.database), "group": .string(groups.joined(separator: "/")), "tag": .string(connection.tag),
            "safe_mode": .string(connection.safeMode.label), "access": .string(caller.right(connection.id) == .write ? "read and write" : "read only"),
            "is_open": .bool(desk.environment.workspaces().contains { $0.connection.id == connection.id }),
        ])
    }

    @MainActor static func about(_ workspace: WorkspaceModel, _ desk: AgentDesk, _ caller: AgentCaller) -> JSONValue {
        var fields: [JSONField] = [
            JSONField("workspace_id", .string(desk.id(of: workspace))), JSONField("connection_id", .string(workspace.connection.id.uuidString)),
            JSONField("name", .string(workspace.connection.title)), JSONField("driver", .string(workspace.connection.driver.displayName)),
            JSONField("server_version", .string(workspace.serverVersion)), JSONField("database", .string(workspace.statusDatabase)),
            JSONField("is_connected", .bool(workspace.link == .connected)),
            JSONField("access", .string(caller.right(workspace.connection.id) == .write ? "read and write" : "read only")),
        ]
        if !workspace.schemas.isEmpty {
            fields.append(JSONField("schema", .string(workspace.shownSchema ?? workspace.schemas.first { $0.isDefault }?.name ?? "")))
            fields.append(JSONField("schemas", .array(workspace.schemas.map { .string($0.name) })))
        }
        return .object(fields)
    }

    @MainActor private static func query(_ desk: AgentDesk, _ caller: AgentCaller, _ input: JSONValue, reads: Bool) async throws -> AgentAnswer {
        let workspace = try desk.workspace(input["workspace_id"]?.stringValue, for: caller)
        guard let sql = input["query"]?.stringValue else { throw ConnectionFailure("Give the statement in \"query\".") }
        let rows = min(max(1, input["max_rows"]?.intValue ?? AgentRows.standardRows), AgentRows.mostRows)
        let results = try await desk.run(sql, on: workspace, mustRead: reads, maxRows: rows, for: caller)
        return AgentAnswer(AgentRows.text(results), connection: workspace.shortName, query: sql)
    }

    static let database: [AgentTool] = [
        AgentTool(name: "list_connections", title: "List Connections", about: "Lists the saved connections in TableGlass that you can use, and whether they are open.", category: "Connection") { desk, caller, _ in
            AgentAnswer(.array(desk.environment.connections().filter { caller.right($0.id) != nil }.map { about($0, desk, caller) }))
        },
        AgentTool(name: "list_open_connections", title: "List Open Connections", about: "Lists the connections that are open in TableGlass now, with the workspace_id other tools take.", category: "Connection") { desk, caller, _ in
            AgentAnswer(.array(desk.environment.workspaces().filter { caller.right($0.connection.id) != nil }.map { about($0, desk, caller) }))
        },
        AgentTool(
            name: "open_connection", title: "Open Connection", about: "Opens a saved connection in TableGlass and returns its workspace_id. The user sees it, and may be asked for a password.",
            parameters: [
                .text("connection_id", "From list_connections.", needed: true), .text("database", "Another database than the saved one."),
                .flag("new_window", "Opens a window of its own instead of a tab in the window that is there."),
            ], category: "Connection"
        ) { desk, caller, input in
            guard let id = input["connection_id"]?.stringValue.flatMap(UUID.init), caller.right(id) != nil, let connection = desk.environment.connections().first(where: { $0.id == id }) else {
                throw ConnectionFailure("There is no such connection. Use list_connections.")
            }
            let database = input["database"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            if let problem = await desk.environment.open(connection, database, input["new_window"]?.boolValue ?? false) {
                throw ConnectionFailure(problem.isEmpty ? "The user cancelled the connection." : problem)
            }
            guard let open = desk.environment.workspaces().last(where: { $0.connection.id == id && (database == nil || $0.openedDatabase == database || $0.connection.database == database) }) else {
                throw ConnectionFailure("The connection was closed.")
            }
            return AgentAnswer(about(open, desk, caller), connection: open.shortName)
        },
        AgentTool(name: "disconnect", title: "Disconnect", about: "Closes an open connection.", parameters: [.text("workspace_id", "From list_open_connections.", needed: true)], category: "Connection") { desk, caller, input in
            let workspace = try desk.workspace(input["workspace_id"]?.stringValue ?? "", for: caller), name = workspace.shortName
            guard workspace.unsavedNames.isEmpty else { throw ConnectionFailure("\(name) has changes the user has not saved, so it stays open.") }
            desk.environment.close(workspace)
            return AgentAnswer("Closed \(name).", connection: name)
        },
        AgentTool(
            name: "execute_read_query", title: "Execute Read Query",
            about: "Runs statements that only read (SELECT, SHOW, EXPLAIN, WITH ... SELECT; find and aggregate for MongoDB; GET and such for Redis) and returns the rows as JSON. They run on a link of their own, in a read-only transaction.",
            parameters: [.text("query", "One or more statements in the language of the database.", needed: true), workspaceID, maxRows], category: "Query"
        ) { try await query($0, $1, $2, reads: true) },
        AgentTool(
            name: "execute_query", title: "Execute Query", about: "Runs any statements, also those that change data or structure. The user may be asked to allow it. Needs read and write access.",
            parameters: [.text("query", "One or more statements in the language of the database.", needed: true), workspaceID, maxRows], changes: true, category: "Query"
        ) { desk, caller, input in
            let workspace = try desk.workspace(input["workspace_id"]?.stringValue, for: caller)
            guard caller.right(workspace.connection.id) == .write else { throw ConnectionFailure("The access to \(workspace.connection.title) is read only. Use execute_read_query.") }
            return try await query(desk, caller, input, reads: false)
        },
        AgentTool(
            name: "list_tables", title: "List Tables", about: "Lists the tables and views of the open database (collections in MongoDB, databases in Redis).",
            parameters: [workspaceID, .text("schema", "PostgreSQL: another schema than the one shown.")], category: "Schema"
        ) { desk, caller, input in
            let workspace = try desk.workspace(input["workspace_id"]?.stringValue, for: caller)
            let items = try await desk.items(of: workspace, schema: input["schema"]?.stringValue).filter { $0.hasRows || $0.kind == .database }
            return AgentAnswer(.array(items.map { item in
                .object([JSONField("name", .string(item.name)), JSONField("type", .string(item.kind == .database ? "database" : item.kind == .view ? (item.group.hasPrefix("Mat") ? "materialized view" : "view") : "table"))]
                    + (item.schema.map { [JSONField("schema", .string($0))] } ?? []))
            }), connection: workspace.shortName)
        },
        AgentTool(
            name: "describe_table", title: "Describe Table", about: "Returns the CREATE statement of a table or view, with its columns, keys and indexes; for a MongoDB collection the fields and their types.",
            parameters: [.text("table", "Name of the table or view.", needed: true), .text("schema", "PostgreSQL: the schema it is in."), workspaceID], category: "Schema"
        ) { desk, caller, input in
            let workspace = try desk.workspace(input["workspace_id"]?.stringValue, for: caller)
            guard let name = input["table"]?.stringValue, !name.isEmpty else { throw ConnectionFailure("Give the name in \"table\".") }
            return AgentAnswer(try await desk.describe(name, schema: input["schema"]?.stringValue, on: workspace), connection: workspace.shortName, query: name)
        },
    ]

    static let saved: [AgentTool] = [
        AgentTool(name: "list_saved_queries", title: "List Saved Queries", about: "Lists the queries the user saved for this connection, with their text.", parameters: [workspaceID, .text("search", "Only those with this text in the name.")], category: "Library") { desk, caller, input in
            let workspace = try desk.workspace(input["workspace_id"]?.stringValue, for: caller)
            workspace.library?.reloadSaved()
            let found = (workspace.library?.saved(matching: input["search"]?.stringValue ?? "") ?? []).prefix(100)
            return AgentAnswer(.array(found.map { .object(["name": .string($0.name), "query": .string(String((workspace.text(of: $0) ?? "").prefix(20_000)))]) }), connection: workspace.shortName)
        },
        AgentTool(
            name: "query_history", title: "Query History", about: "Lists what the user ran on this connection, the newest first.",
            parameters: [workspaceID, .text("search", "Only queries with this text."), .number("limit", "How many; 50 when left out, 500 at most.")], category: "Library"
        ) { desk, caller, input in
            let workspace = try desk.workspace(input["workspace_id"]?.stringValue, for: caller)
            let limit = min(max(1, input["limit"]?.intValue ?? 50), 500)
            let found = (workspace.library?.history(matching: input["search"]?.stringValue ?? "") ?? []).sorted { $0.time > $1.time }.prefix(limit)
            return AgentAnswer(.array(found.map { .object(["time": .string($0.time.ISO8601Format()), "query": .string(String($0.sql.prefix(20_000)))]) }), connection: workspace.shortName)
        },
    ]
}
