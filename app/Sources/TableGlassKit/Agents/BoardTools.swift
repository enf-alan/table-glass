import Foundation

/// The Metrics Board for AI agents: they build boards the way a person does in the window.
enum BoardTools {
    private static let boardID = AgentTool.Parameter.text("board_id", "From metrics_board_list; the board on screen when left out.")

    static let all: [AgentTool] = [
        AgentTool(name: "metrics_board_list", title: "List Metrics Boards", about: "Lists the metrics boards (dashboards of queries) and tells which one is on screen.", category: "Metrics Board") { _, _, _ in
            let shown = MetricsWindowController.shared?.model.selectedBoardID
            return AgentAnswer(.array((MetricsWindowController.store?.boards ?? []).map {
                .object(["board_id": .string($0.id.uuidString), "name": .string($0.name), "is_locked": .bool($0.isLocked), "items": .number("\($0.objects.count)"), "is_on_screen": .bool($0.id == shown)])
            }))
        },
        AgentTool(name: "metrics_board_get", title: "Read Metrics Board", about: "Reads a board: its settings, its items with their place, size and query, and the arrows between them.", parameters: [boardID], category: "Metrics Board") { _, _, input in
            AgentAnswer(json(try board(input)))
        },
        AgentTool(name: "metrics_board_log", title: "Metrics Board Log", about: "Tells how the items of the board on screen ran: errors, notes, row counts and queries.", category: "Metrics Board") { _, _, _ in
            guard let model = MetricsWindowController.shared?.model, let board = model.board else { throw ConnectionFailure("No board is on screen.") }
            return AgentAnswer(.array(board.objects.map { object in
                let state = model.state(object.id)
                return .object([
                    "item_id": .string(object.id.uuidString), "label": .string(object.title), "is_running": .bool(state.isLoading), "error": state.problem.map { .string($0) } ?? .null,
                    "note": state.note.map { .string($0) } ?? .null, "row_count": state.table.map { .number("\($0.rows.count)") } ?? .null,
                    "last_run": state.lastRun.map { .string($0.ISO8601Format()) } ?? .null, "query": .string(object.query),
                ])
            }))
        },
        AgentTool(name: "metrics_board_connections", title: "Metrics Board Connections", about: "Lists the saved connections a connection item of a board can use.", category: "Metrics Board") { desk, caller, _ in
            AgentAnswer(.array(desk.environment.connections().filter { caller.right($0.id) != nil }.map {
                .object(["connection_id": .string($0.id.uuidString), "name": .string($0.title), "driver": .string($0.driver.displayName), "database": .string($0.database)])
            }))
        },
        AgentTool(
            name: "metrics_board_create", title: "Create Metrics Board", about: "Adds an empty board and shows it.",
            parameters: [.text("name", "Name of the board.", needed: true), .text("workspace_id", "The open connection whose data it shows, from list_open_connections.")], changes: true, category: "Metrics Board"
        ) { desk, caller, input in
            let model = try window(desk, caller, input), name = (input["name"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let made = model.store.make(name.isEmpty ? "Board" : name)
            model.show(made.id)
            return AgentAnswer(json(made), connection: model.originTitle)
        },
        AgentTool(
            name: "metrics_board_apply", title: "Change Metrics Board",
            about: """
            Changes a board with a list of operations, in order; if one is wrong nothing is changed. Operations: \
            {"op":"add","ref":"a","item":{...}}, {"op":"update","item_id":"...","item":{...}}, {"op":"remove","item_id":"..."}, \
            {"op":"connect","from":"...","to":"..."}, {"op":"disconnect","from":"...","to":"..."}, {"op":"settings","name":"...","shows_grid":true,"shows_arrows":true}. \
            "ref" is a name of your own that later operations can use instead of an item_id. An item has: kind (\(BoardObject.Kind.allCases.map(\.rawValue).joined(separator: ", "))), label, \
            x, y, width, height (in points, steps of 20), query, refresh ("never", "on_event" or seconds: \(BoardObject.Refresh.seconds.map(String.init).joined(separator: ", "))), \
            chart_x (column), chart_y (columns, at most \(ChartSpec.mostSeries)), score_column, detail_column, variable and value (input, dropdown), choices (list for a dropdown), \
            choices_from_query, format (exporter: CSV, JSON, SQL, Excel), table, connection_id and database (connection). \
            Input and dropdown send $variable along an arrow to the items whose query uses it. The value replaces $variable as it is, so write quotes around it for text: status = '$status'; a button sends an event to items with refresh on_event; a connection item gives its connection to the items it points to.
            """,
            parameters: [
                boardID,
                AgentTool.Parameter(name: "operations", schema: .object(["type": .string("array"), "items": .object(["type": .string("object")]), "description": .string("The operations, in order.")]), isNeeded: true),
            ], changes: true, category: "Metrics Board"
        ) { desk, caller, input in
            let model = try editing(desk, caller, input)
            let old = model.board!
            let new = try applying(input["operations"]?.items ?? [], to: old, desk, caller)
            model.replace(new)
            return AgentAnswer(json(model.board ?? new), connection: model.originTitle)
        },
        AgentTool(
            name: "metrics_board_arrange", title: "Arrange Metrics Board", about: "Lays out a board along its arrows.",
            parameters: [boardID, .text("direction", "\"left_to_right\" (when left out) or \"top_to_bottom\".")], changes: true, category: "Metrics Board"
        ) { desk, caller, input in
            let model = try editing(desk, caller, input)
            model.arrange(input["direction"]?.stringValue == "top_to_bottom" ? .topToBottom : .leftToRight)
            return AgentAnswer(json(model.board!), connection: model.originTitle)
        },
        AgentTool(
            name: "metrics_board_run", title: "Run Metrics Board Item", about: "Runs an item as if the user clicked it. A query that changes data waits for the user. Exporters, importers and connections are never run.",
            parameters: [boardID, .text("item_id", "Which item, from metrics_board_get.", needed: true), .text("value", "Input or dropdown: the value to send.")], changes: true, category: "Metrics Board"
        ) { desk, caller, input in
            let model = try editing(desk, caller, input, locked: true)
            guard let id = input["item_id"]?.stringValue.flatMap(UUID.init), let object = model.board?[id] else { throw ConnectionFailure("There is no such item on this board.") }
            @MainActor func takers(_ id: UUID, _ seen: inout Set<UUID>) -> [BoardObject] {
                guard seen.insert(id).inserted, let board = model.board else { return [] }
                let next = board.links.filter { $0.from == id }.compactMap { board[$0.to] }
                return next + next.flatMap { takers($0.id, &seen) }
            }
            var seen = Set<UUID>()
            guard ![.exporter, .importer, .connection].contains(object.kind), !takers(id, &seen).contains(where: { $0.kind == .exporter || $0.kind == .importer }) else {
                throw ConnectionFailure("Only the user can run exporters and importers.")
            }
            let state = model.state(id)
            // The statements are looked at as they are sent: a value can change what they do.
            await MetricsBoardModel.$agentGate.withValue({ try await desk.approve($1, on: $0, for: caller) }) {
                if object.kind.showsRows {
                    await model.load(id, asked: true)
                } else {
                    if let value = input["value"]?.stringValue { state.value = value }
                    await model.send(id)
                }
            }
            if state.note == "Not sent." { throw ConnectionFailure("The user did not allow this query. Do not send it again without asking them.") }
            return AgentAnswer(state.problem.map { "Failed: \($0)" } ?? state.note ?? "Done.\(state.table.map { " \($0.rows.count) rows." } ?? "")", connection: model.originTitle, query: object.query)
        },
    ]

    // MARK: Finding a board

    @MainActor private static func board(_ input: JSONValue) throws -> MetricsBoard {
        let id = input["board_id"]?.stringValue.map { UUID(uuidString: $0) } ?? MetricsWindowController.shared?.model.selectedBoardID
        guard let board = MetricsWindowController.store?[id] else { throw ConnectionFailure("There is no such board. Use metrics_board_list.") }
        return board
    }

    /// The window, opened on a connection when it is closed.
    @MainActor private static func window(_ desk: AgentDesk, _ caller: AgentCaller, _ input: JSONValue) throws -> MetricsBoardModel {
        guard caller.changes else { throw ConnectionFailure("This needs read and write access.") }
        if input["workspace_id"] == nil, let open = MetricsWindowController.shared?.model, let origin = open.origin {
            guard caller.right(origin.connection.id) == .write else { throw ConnectionFailure("The board on screen shows \(origin.connection.title), which you may not change.") }
            return open
        }
        let workspace = try desk.workspace(input["workspace_id"]?.stringValue, for: caller)
        guard caller.right(workspace.connection.id) == .write else { throw ConnectionFailure("The access to \(workspace.connection.title) is read only.") }
        guard let model = MetricsWindowController.show(from: workspace) else { throw ConnectionFailure("The Metrics Board could not be opened.") }
        return model
    }

    @MainActor private static func editing(_ desk: AgentDesk, _ caller: AgentCaller, _ input: JSONValue, locked: Bool = false) throws -> MetricsBoardModel {
        let model = try window(desk, caller, .object([])), board = try board(input)
        // A board can hold connections of its own.
        for object in board.objects { if let id = object.connectionID, caller.right(id) != .write { throw ConnectionFailure("This board uses \(object.connectionName), which you may not change.") } }
        model.show(board.id)
        guard locked || !model.isLocked else { throw ConnectionFailure("The board is locked. Only the user can unlock it.") }
        return model
    }

    // MARK: Reading and writing its JSON

    static func json(_ board: MetricsBoard) -> JSONValue {
        .object([
            "board_id": .string(board.id.uuidString), "name": .string(board.name), "is_locked": .bool(board.isLocked), "shows_grid": .bool(board.showsGrid), "shows_arrows": .bool(board.showsLinks),
            "items": .array(board.objects.map(json)),
            "arrows": .array(board.links.map { .object(["from": .string($0.from.uuidString), "to": .string($0.to.uuidString)]) }),
        ])
    }

    static func json(_ object: BoardObject) -> JSONValue {
        func number(_ value: Double) -> JSONValue { .number("\(Int(value))") }
        var fields = [JSONField("item_id", .string(object.id.uuidString)), JSONField("kind", .string(object.kind.rawValue)), JSONField("label", .string(object.label))]
        fields += [("x", object.frame.minX), ("y", object.frame.minY), ("width", object.frame.width), ("height", object.frame.height)].map { JSONField($0.0, number(Double($0.1))) }
        func add(_ name: String, _ text: String) { if !text.isEmpty { fields.append(JSONField(name, .string(text))) } }
        add("query", object.query)
        if object.kind.showsRows {
            let refresh: JSONValue = switch object.refresh {
            case .never: .string("never")
            case .onEvent: .string("on_event")
            case .every(let seconds): .number("\(seconds)")
            }
            fields.append(JSONField("refresh", refresh))
        }
        if object.kind.chart != nil {
            add("chart_x", object.chart.x)
            fields.append(JSONField("chart_y", .array(object.chart.ys.map { .string($0) })))
        }
        add("score_column", object.score)
        add("detail_column", object.detail)
        if object.kind.holdsValue {
            add("variable", object.variable)
            add("value", object.value)
        }
        if object.kind == .dropdown {
            fields.append(JSONField("choices", .array(object.choices.split(separator: "\n").map { .string(String($0)) })))
            fields.append(JSONField("choices_from_query", .bool(object.readsChoices)))
        }
        if object.kind == .exporter { add("format", object.format.rawValue) }
        add("table", object.table)
        if let id = object.connectionID {
            fields.append(JSONField("connection_id", .string(id.uuidString)))
            add("connection_name", object.connectionName)
            add("database", object.database)
        }
        return .object(fields)
    }

    @MainActor static func applying(_ operations: [JSONValue], to old: MetricsBoard, _ desk: AgentDesk, _ caller: AgentCaller) throws -> MetricsBoard {
        var board = old, refs: [String: UUID] = [:]
        guard !operations.isEmpty else { throw ConnectionFailure("Give at least one operation.") }
        for (index, step) in operations.enumerated() {
            func wrong(_ what: String) -> ConnectionFailure { ConnectionFailure("Operation \(index + 1): \(what) Nothing was changed.") }
            func item(_ name: String) throws -> UUID {
                guard let text = step[name]?.stringValue, let id = refs[text] ?? UUID(uuidString: text), board[id] != nil else { throw wrong("\"\(name)\" is no item of this board.") }
                return id
            }
            switch step["op"]?.stringValue {
            case "add":
                guard let input = step["item"], let kind = input["kind"]?.stringValue.flatMap(BoardObject.Kind.init) else {
                    throw wrong("\"item\" needs a \"kind\": \(BoardObject.Kind.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                var object = BoardObject(kind)
                try fill(&object, input, desk, caller, wrong)
                if input["x"] == nil || input["y"] == nil { object.frame.origin = board.freePlace(object.frame.size, near: nil) }
                board.objects.append(object)
                if let ref = step["ref"]?.stringValue { refs[ref] = object.id }
            case "update":
                let id = try item("item_id")
                guard var object = board[id], let input = step["item"] else { throw wrong("\"item\" is missing.") }
                if let kind = input["kind"]?.stringValue, kind != object.kind.rawValue { throw wrong("The kind of an item stays. Remove it and add another.") }
                try fill(&object, input, desk, caller, wrong)
                board[id] = object
            case "remove": board[try item("item_id")] = nil
            case "connect":
                let from = try item("from"), to = try item("to")
                guard board.canLink(from, to) else { throw wrong("These two cannot be connected.") }
                board.links.append(BoardLink(from: from, to: to))
            case "disconnect":
                let link = BoardLink(from: try item("from"), to: try item("to"))
                board.links.removeAll { $0 == link }
            case "settings":
                if let name = step["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { board.name = name }
                if let shows = step["shows_grid"]?.boolValue { board.showsGrid = shows }
                if let shows = step["shows_arrows"]?.boolValue { board.showsLinks = shows }
            default: throw wrong("\"op\" must be add, update, remove, connect, disconnect or settings.")
            }
        }
        return board
    }

    @MainActor private static func fill(_ object: inout BoardObject, _ input: JSONValue, _ desk: AgentDesk, _ caller: AgentCaller, _ wrong: (String) -> ConnectionFailure) throws {
        let known = ["item_id", "kind", "label", "x", "y", "width", "height", "query", "refresh", "chart_x", "chart_y", "score_column", "detail_column", "variable", "value", "choices", "choices_from_query", "format", "table", "connection_id", "connection_name", "database"]
        if let odd = input.fields?.first(where: { !known.contains($0.name) }) { throw wrong("An item has no \"\(odd.name)\".") }
        func text(_ name: String, _ set: (String) -> Void) { if let value = input[name]?.stringValue { set(value) } }
        text("label") { object.label = $0 }
        text("query") { object.query = $0 }
        text("chart_x") { object.chart.x = $0 }
        text("score_column") { object.score = $0 }
        text("detail_column") { object.detail = $0 }
        text("variable") { object.variable = $0.hasPrefix("$") ? String($0.dropFirst()) : $0 }
        text("value") { object.value = $0 }
        text("table") { object.table = $0 }
        text("database") { object.database = $0 }
        if let columns = input["chart_y"] { object.chart.ys = Array((columns.items?.compactMap(\.stringValue) ?? columns.stringValue.map { [$0] } ?? []).prefix(ChartSpec.mostSeries)) }
        if let choices = input["choices"]?.items { object.choices = choices.map { $0.stringValue ?? $0.text }.joined(separator: "\n") }
        if let reads = input["choices_from_query"]?.boolValue { object.readsChoices = reads }
        if let format = input["format"]?.stringValue {
            guard let known = BoardObject.ExportFormatName.allCases.first(where: { $0.rawValue.lowercased() == format.lowercased() }) else { throw wrong("There is no format \(format).") }
            object.format = known
        }
        if let refresh = input["refresh"] {
            switch refresh {
            case .string("never"): object.refresh = .never
            case .string("on_event"): object.refresh = .onEvent
            default:
                guard let seconds = refresh.intValue, BoardObject.Refresh.seconds.contains(seconds) else { throw wrong("\"refresh\" is never, on_event or one of the listed seconds.") }
                object.refresh = .every(seconds)
            }
        }
        if let id = input["connection_id"]?.stringValue {
            guard let id = UUID(uuidString: id), caller.right(id) == .write, let connection = desk.environment.connections().first(where: { $0.id == id }) else { throw wrong("There is no such connection, or you may not use it here.") }
            object.connectionID = id
            object.connectionName = connection.title
        }
        func length(_ name: String, _ least: Double) -> Double? { input[name]?.intValue.map { min(max(least, MetricsBoard.snap(Double($0))), 20_000) } }
        let least = BoardObject.Kind.smallest
        object.frame = CGRect(
            x: length("x", 0) ?? object.frame.minX, y: length("y", 0) ?? object.frame.minY,
            width: length("width", least.width) ?? object.frame.width, height: length("height", least.height) ?? object.frame.height
        )
    }
}
