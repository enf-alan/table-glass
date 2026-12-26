import AppKit

/// What an AI agent needs from the app.
@MainActor
public struct AgentEnvironment {
    var connections: () -> [SavedConnection]
    /// The groups a connection is in, from the outermost one.
    var groups: (UUID) -> [(id: UUID, name: String)] = { _ in [] }
    var workspaces: () -> [WorkspaceModel]
    /// Opens a saved connection in a workspace; gives the reason when it could not.
    var open: (SavedConnection, _ database: String?, _ newWindow: Bool) async -> String?
    var close: (WorkspaceModel) -> Void
    /// A link to a database of its own, without a window.
    var link: (SavedConnection, String?) -> WorkspaceModel
    var show: (WorkspaceModel) -> Void
    var isLocked: () -> Bool = { false }
    /// The connection list, for the tools that change it.
    var library: AgentLibrary?
}

/// Who asks, and what it may do.
public struct AgentCaller: Sendable {
    public enum Right: Int, Codable, Comparable, Sendable {
        case read, write
        public static func < (a: Right, b: Right) -> Bool { a.rawValue < b.rawValue }
    }

    public var name: String
    /// `nil`: it may not see the connection at all.
    public var right: @MainActor @Sendable (UUID) -> Right?
    /// Asks before statements that may change something, also in Silent Mode.
    public var asksBeforeChanges: Bool
    /// May change boards.
    public var changes: Bool

    public init(name: String, asksBeforeChanges: Bool = true, changes: Bool = true, right: @escaping @MainActor @Sendable (UUID) -> Right?) {
        self.name = name
        self.asksBeforeChanges = asksBeforeChanges
        self.changes = changes
        self.right = right
    }
}

/// Does the work AI agents ask for: it lists connections, opens them, and runs their queries on links of
/// their own, so that the user's transactions and variables are never touched.
@MainActor
public final class AgentDesk {
    static weak var shared: AgentDesk?

    let environment: AgentEnvironment
    /// A query that takes longer is stopped.
    var timeLimit = Duration.seconds(300)

    private struct Links { var read: WorkspaceModel?; var write: WorkspaceModel? }
    private var links: [ObjectIdentifier: Links] = [:]
    /// Each link runs one query at a time.
    private var queues: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var names: [ObjectIdentifier: String] = [:]
    private var count = 0

    public init(environment: AgentEnvironment) {
        self.environment = environment
        Self.shared = self
    }

    // MARK: Workspaces

    /// A short name an agent can pass back: "w1".
    func id(of workspace: WorkspaceModel) -> String {
        let key = ObjectIdentifier(workspace)
        if let name = names[key] { return name }
        count += 1
        names[key] = "w\(count)"
        return "w\(count)"
    }

    func workspace(_ id: String?, for caller: AgentCaller) throws -> WorkspaceModel {
        let open = environment.workspaces().filter { caller.right($0.connection.id) != nil }
        guard let id else {
            guard open.count == 1 else {
                throw ConnectionFailure(open.isEmpty ? "No connection is open. Use open_connection first." : "Several connections are open. Give a workspace_id from list_open_connections.")
            }
            return open[0]
        }
        guard let found = open.first(where: { self.id(of: $0) == id }) else { throw ConnectionFailure("There is no open workspace \(id). Use list_open_connections.") }
        return found
    }

    func workspaceClosed(_ workspace: WorkspaceModel) {
        let key = ObjectIdentifier(workspace)
        names[key] = nil
        guard let old = links.removeValue(forKey: key) else { return }
        for link in [old.read, old.write].compactMap({ $0 }) { drop(link) }
    }

    private func drop(_ link: WorkspaceModel) {
        queues[ObjectIdentifier(link)] = nil
        Task { await link.disconnect() }
    }

    /// The link of an agent beside a workspace: one for reading, one for what changes something.
    private func link(_ workspace: WorkspaceModel, reads: Bool) -> WorkspaceModel {
        let key = ObjectIdentifier(workspace)
        let old = reads ? links[key]?.read : links[key]?.write
        if let old {
            // The workspace went on with another database, or the connection was edited.
            let same = old.openedDatabase == workspace.openedDatabase && old.shownSchema == workspace.shownSchema && old.activeConnection.host == workspace.activeConnection.host
                && old.activeConnection.port == workspace.activeConnection.port && old.activeConnection.user == workspace.activeConnection.user
            if same { return old }
            drop(old)
        }
        let made = environment.link(workspace.connection, workspace.openedDatabase)
        made.shownSchema = workspace.shownSchema
        if reads { links[key, default: Links()].read = made } else { links[key, default: Links()].write = made }
        return made
    }

    private func inTurn<T: Sendable>(_ link: WorkspaceModel, _ work: @escaping @MainActor (WorkspaceBackend) async throws -> T) async throws -> T {
        let key = ObjectIdentifier(link)
        let before = queues[key]
        let task = Task { @MainActor () async throws -> T in
            await before?.value
            try Task.checkCancellation()
            if link.link != .connected {
                await link.connect()
                if case .failed(let reason) = link.link { throw ConnectionFailure(reason.isEmpty ? "The connection was cancelled." : reason) }
            }
            guard let backend = link.backend else { throw ConnectionFailure("The connection is closed.") }
            return try await work(backend)
        }
        queues[key] = Task { _ = try? await task.value }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    // MARK: Queries

    /// Runs the statements of an agent. `mustRead`: they are refused unless they surely only read, and run where
    /// nothing can be changed.
    func run(_ sql: String, on workspace: WorkspaceModel, mustRead: Bool, maxRows: Int, for caller: AgentCaller) async throws -> [QueryResult] {
        guard !environment.isLocked() else { throw ConnectionFailure("TableGlass is locked. Ask the user to unlock it.") }
        guard workspace.link == .connected, let front = workspace.backend?.runner else { throw ConnectionFailure("\(workspace.shortName) is not connected.") }
        guard let right = caller.right(workspace.connection.id) else { throw ConnectionFailure("This connection is not available.") }
        let language = front.language, escapes = front.usesBackslashEscapes
        let statements = BoardQuery.statements(sql, front)
        guard !statements.isEmpty else { throw ConnectionFailure("There is no statement in the query.") }
        let reads = statements.allSatisfy { BoardQuery.onlyReads($0, language: language, backslashEscapes: escapes) }
        if mustRead, !reads { throw ConnectionFailure("Only statements that read are allowed here (such as SELECT, SHOW or EXPLAIN). Use execute_query for one that may change something.") }
        if !reads, right < .write { throw ConnectionFailure("The access to \(workspace.connection.title) is read only.") }
        let agreed = try await workspace.confirmAgent(caller.name, sends: statements, asksAnyway: !reads && caller.asksBeforeChanges) { [environment] in environment.show(workspace) }
        guard agreed else { throw ConnectionFailure("The user did not allow this query. Do not send it again without asking them.") }
        try Task.checkCancellation()
        guard workspace.link == .connected else { throw ConnectionFailure("\(workspace.shortName) was closed.") }

        let link = link(workspace, reads: reads && mustRead)
        let limit = timeLimit, driver = workspace.connection.driver, began = Date()
        let outcome = try await inTurn(link) { backend in
            guard let runner = backend.runner else { throw ConnectionFailure("This connection runs no queries.") }
            let watch = Task {
                try await Task.sleep(for: limit)
                await runner.cancelQuery()
            }
            defer { watch.cancel() }
            return try await withTaskCancellationHandler {
                try await StatementLog.$isTyped.withValue(true) {
                    let fence = reads && mustRead ? Self.fence(driver) : nil
                    if let fence {
                        let opened = await runner.run(sql: fence.open, maxRows: 0)
                        if let failure = opened.failure { throw ConnectionFailure(failure) }
                    }
                    let outcome = await runner.run(sql: sql, maxRows: maxRows)
                    if let fence { _ = await runner.run(sql: fence.close, maxRows: 0) }
                    return outcome
                }
            } onCancel: {
                Task { await runner.cancelQuery() }
            }
        }
        let took = Date().timeIntervalSince(began)
        for (index, statement) in statements.enumerated() {
            let done = index < outcome.results.count, failed = index == outcome.results.count && outcome.failure != nil
            guard done || failed else { break }
            workspace.logStatement(statement, outcome: "AI: \(caller.name)", kind: .query, elapsedMs: done ? outcome.results[index].elapsedMs : took * 1000, failed: failed)
        }
        if !reads, statements.contains(where: { Self.changesItems($0, language) }) { Task { await workspace.reloadItems() } }
        if let failure = outcome.failure {
            // A link that is gone is made again by the next query.
            if case .connected = link.link, (try? await link.backend?.ping()) == nil { await link.disconnect() }
            if Task.isCancelled {
                await link.disconnect()
                throw CancellationError()
            }
            throw ConnectionFailure(outcome.cancelled ? "The query took longer than \(Int(limit.components.seconds)) seconds and was stopped." : failure)
        }
        return outcome.results
    }

    /// Asks before the statements of a board an agent runs. The question shows on the board, over its own link.
    func approve(_ statements: [String], on workspace: WorkspaceModel, for caller: AgentCaller) async throws -> Bool {
        guard !environment.isLocked() else { throw ConnectionFailure("TableGlass is locked.") }
        guard caller.right(workspace.connection.id) == .write, let runner = workspace.backend?.runner else { throw ConnectionFailure("The access to \(workspace.connection.title) is read only.") }
        let reads = statements.allSatisfy { BoardQuery.onlyReads($0, language: runner.language, backslashEscapes: runner.usesBackslashEscapes) }
        return try await workspace.confirmAgent(caller.name, sends: statements, asksAnyway: !reads && caller.asksBeforeChanges) {}
    }

    /// A transaction in which the server itself refuses every change; what it did is thrown away after it.
    static func fence(_ driver: Driver) -> (open: String, close: String)? {
        switch driver {
        case .postgres: ("BEGIN TRANSACTION READ ONLY", "ROLLBACK")
        case .mysql, .mariadb: ("START TRANSACTION READ ONLY", "ROLLBACK")
        case .sqlite: ("PRAGMA query_only = 1", "PRAGMA query_only = 0")
        default: nil
        }
    }

    private static func changesItems(_ statement: String, _ language: QueryLanguage) -> Bool {
        let words = Set(statement.lowercased().split { !$0.isLetter }.map(String.init))
        return language == .sql ? !words.isDisjoint(with: ["create", "drop", "alter", "rename"]) : language == .mongo
    }

    /// How a table, view, function or collection is defined.
    func describe(_ name: String, schema: String?, on workspace: WorkspaceModel) async throws -> String {
        let item = find(name, schema: schema, in: workspace)
        let schema = schema ?? item?.schema
        return try await inTurn(link(workspace, reads: true)) { backend in
            if let item, item.kind != .table, let reader = backend as? DefinitionReading, reader.hasDefinition(item) { return try await reader.definition(of: item) }
            if let script = backend as? TableScripting { return try await script.tableScript(table: name, schema: schema) }
            guard let editor = backend as? StructureEditing else { throw ConnectionFailure("This database does not describe its items.") }
            let columns = try await editor.definition(table: name, schema: schema).columns
            guard !columns.isEmpty else { throw ConnectionFailure("There is no \(name) here.") }
            return columns.map { "\($0.name): \($0.dataType)" }.joined(separator: "\n")
        }
    }

    func find(_ name: String, schema: String?, in workspace: WorkspaceModel) -> SidebarItem? {
        let shown = workspace.sections.flatMap(\.items), others = workspace.otherSchemas.values.flatMap { $0 }.flatMap(\.items)
        return (schema == nil ? shown : shown + others).first { $0.name == name && (schema == nil || $0.schema == schema) }
    }

    func items(of workspace: WorkspaceModel, schema: String?) async throws -> [SidebarItem] {
        guard let schema, schema != workspace.shownSchema else { return workspace.sections.flatMap(\.items) }
        return try await inTurn(link(workspace, reads: true)) { backend in
            guard let lister = backend as? SchemaListing else { throw ConnectionFailure("This database has no schemas.") }
            return try await lister.loadItems(inSchema: schema).flatMap(\.items)
        }
    }
}
