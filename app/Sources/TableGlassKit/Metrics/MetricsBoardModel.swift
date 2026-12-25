import AppKit
import Observation
import SwiftUI

/// What a board needs from the app.
@MainActor
public struct MetricsEnvironment {
    var connections: () -> [SavedConnection]
    /// A link to a database of its own, without a window.
    var open: (SavedConnection, String?) -> WorkspaceModel
    /// Brings the window of a workspace forward.
    var show: (WorkspaceModel) -> Void

    public init(
        connections: @escaping () -> [SavedConnection], open: @escaping (SavedConnection, String?) -> WorkspaceModel, show: @escaping (WorkspaceModel) -> Void = { _ in }
    ) {
        self.connections = connections
        self.open = open
        self.show = show
    }
}

/// One object of the shown board while it is on screen: its rows, its value, how its last run went.
@MainActor
@Observable
public final class BoardObjectState {
    public internal(set) var table: ChartTable?
    public internal(set) var grid: TableGridModel?
    @ObservationIgnored var rows: ResultRows?
    public internal(set) var data: ChartData?
    public internal(set) var isLoading = false
    public internal(set) var problem: String?
    /// Something to know that is no error: why it did not run, or what it did.
    public internal(set) var note: String?
    public internal(set) var lastRun: Date?
    public var value = ""
    /// The value it sent last; what others use.
    public internal(set) var sent = ""
    public internal(set) var options: [String] = []
    var pointed: String?
    @ObservationIgnored var timer: Task<Void, Never>?
    @ObservationIgnored var run = 0
    /// The query and columns the rows are from.
    @ObservationIgnored var shownQuery: String?
}

/// The Metrics Board window: its boards, and the one that is shown with all it runs.
@MainActor
@Observable
public final class MetricsBoardModel {
    public let store: MetricsStore
    @ObservationIgnored let environment: MetricsEnvironment
    /// The workspace that opened the board; its connection is the one objects use by themselves.
    @ObservationIgnored public private(set) weak var origin: WorkspaceModel?
    public private(set) var originTitle = ""

    public private(set) var selectedBoardID: UUID?
    public private(set) var isRunning = true
    public private(set) var states: [UUID: BoardObjectState] = [:]
    public private(set) var selected: UUID?
    /// The settings being changed; kept with OK, or when another object is chosen.
    public var draft: BoardObject?
    /// While something is dragged: its frame, or the end of a new arrow.
    public internal(set) var moving: (id: UUID, frame: CGRect)?
    public internal(set) var linking: (from: UUID, to: CGPoint)?
    public var deleting: UUID?
    public var deletingBoard: UUID?
    public var renaming: UUID?
    public var newName = ""
    /// Where the pointer was last on the canvas: a menu does not tell.
    @ObservationIgnored var pointer: CGPoint?
    /// How wide the canvas is with the settings open; new objects are placed in what can be seen.
    @ObservationIgnored var canvasWidth = 640.0
    /// Counts up when the chosen object should be scrolled to.
    private(set) var revealed = 0
    /// Counts up when the start of the canvas should be shown.
    private(set) var rearranged = 0
    /// Takes the keyboard from a text field, so that Delete and the arrow keys are for the chosen object.
    @ObservationIgnored var takeKeyboard: () -> Void = {}
    /// The selected text of the settings' editors.
    var selections: [String: NSRange] = [:]

    /// Links to databases, by connection and database.
    private(set) var sources: [String: WorkspaceModel] = [:]
    /// Each link runs one query at a time.
    @ObservationIgnored private var queues: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var undoes: [MetricsBoard] = []
    @ObservationIgnored private var redoes: [MetricsBoard] = []

    /// More rows than these are not kept for a table or a chart.
    static let mostRows = 5000

    public init(store: MetricsStore, environment: MetricsEnvironment, origin: WorkspaceModel) {
        self.store = store
        self.environment = environment
        use(origin)
        show(store.boards.first?.id)
    }

    /// The Assistant beside the board; each board has a chat of its own.
    var showsAssistant = false
    @ObservationIgnored private var chats: [UUID: ChatModel] = [:]
    func assistant(_ id: UUID) -> ChatModel {
        if let chat = chats[id] { return chat }
        let made = ChatModel(.board(self, id))
        chats[id] = made
        return made
    }
    func stopAssistants() { chats.values.forEach { $0.stop() } }

    public var board: MetricsBoard? { store[selectedBoardID] }
    public var isLocked: Bool { board?.isLocked ?? true }

    public func state(_ id: UUID) -> BoardObjectState {
        if let state = states[id] { return state }
        let state = BoardObjectState()
        states[id] = state
        return state
    }

    // MARK: The boards

    /// Runs the board on the connection of this workspace from now on.
    public func use(_ workspace: WorkspaceModel) {
        guard origin !== workspace else { return }
        origin = workspace
        originTitle = workspace.connection.title
        if board != nil { reload() }
    }

    public func show(_ id: UUID?) {
        guard id != selectedBoardID || states.isEmpty else { return }
        keepDraft()
        selectedBoardID = id
        selected = nil
        undoes = []
        redoes = []
        reload()
    }

    /// Runs everything on the board from the start.
    private func reload() {
        for state in states.values { state.timer?.cancel(); state.run += 1 }
        states = [:]
        guard let board else { return }
        for object in board.objects { states[object.id] = BoardObjectState() }
        // First the values others use.
        for object in board.objects where object.kind.holdsValue { prepare(object) }
        guard isRunning else { return }
        for object in board.objects where object.kind.showsRows { Task { await load(object.id) } }
        schedule()
    }

    private func prepare(_ object: BoardObject) {
        let state = state(object.id)
        state.value = object.value
        state.sent = object.value
        guard object.kind == .dropdown else { return }
        if object.readsChoices {
            Task { await load(object.id) }
        } else {
            state.options = object.options([])
            choose(among: state)
        }
    }

    /// A dropdown always has one of its values.
    private func choose(among state: BoardObjectState) {
        guard !state.options.contains(state.value) else { return }
        state.value = state.options.first ?? ""
        state.sent = state.value
    }

    public func newBoard() { show(store.make().id) }

    public func duplicateBoard(_ id: UUID) { if let made = store.duplicate(id) { show(made.id) } }

    public func askRename(_ id: UUID) {
        newName = store[id]?.name ?? ""
        renaming = id
    }

    public func finishRename(_ keeps: Bool) {
        if keeps, let renaming { store.rename(renaming, to: newName) }
        renaming = nil
    }

    public func deleteBoard(_ id: UUID) {
        store.delete(id)
        guard selectedBoardID == id, store[id] == nil else { return }
        draft = nil
        show(store.boards.first?.id)
        if store.boards.isEmpty { reload() }
    }

    /// Short facts for the question before a board is deleted.
    func facts(_ id: UUID) -> String {
        guard let board = store[id] else { return "" }
        let count = board.objects.count
        let names = board.objects.prefix(3).map(\.title).joined(separator: ", ")
        return "\(count) object\(count == 1 ? "" : "s")\(names.isEmpty ? "" : ": \(names)\(count > 3 ? ", …" : "")")\nCreated \(board.created.formatted(date: .abbreviated, time: .shortened))"
    }

    public func importBoard(_ file: URL) { if let made = store.importBoard(file) { show(made.id) } }

    // MARK: Changes, with undo

    /// Changes the board, unless it is locked.
    public func change(_ make: (inout MetricsBoard) -> Void) {
        guard let old = board, !old.isLocked else { return }
        var new = old
        make(&new)
        guard new != old else { return }
        undoes.append(old)
        if undoes.count > 100 { undoes.removeFirst() }
        redoes = []
        store.save(new)
    }

    public var canUndo: Bool { !undoes.isEmpty && !isLocked }
    public var canRedo: Bool { !redoes.isEmpty && !isLocked }
    public func undo() { step(&undoes, &redoes) }
    public func redo() { step(&redoes, &undoes) }

    private func step(_ from: inout [MetricsBoard], _ to: inout [MetricsBoard]) {
        guard let now = board, !now.isLocked, var other = from.popLast() else { return }
        // What is not an edit of the objects stays as it is.
        other.name = now.name
        other.showsGrid = now.showsGrid
        other.showsLinks = now.showsLinks
        to.append(now)
        put(other, for: now)
    }

    /// Shows another version of the board, and runs what is different in it.
    private func put(_ other: MetricsBoard, for now: MetricsBoard) {
        store.save(other)
        draft = nil
        if let selected, other[selected] == nil { self.selected = nil } else { draft = selected.flatMap { other[$0] } }
        for object in other.objects {
            guard let old = now[object.id] else { restart(object.id); continue }
            // What it is given by others is different too.
            let gets = { (board: MetricsBoard) in Set(board.links.filter { $0.to == object.id }.map(\.from)) }
            if Self.runsAnew(old, object) || gets(now) != gets(other) { restart(object.id) } else if old != object { redraw(object.id) }
        }
        for object in now.objects where other[object.id] == nil { drop(object.id) }
    }

    /// The changes of an AI agent, as one step of undo.
    func replace(_ new: MetricsBoard) {
        keepDraft()
        guard let old = board, !old.isLocked, new != old else { return }
        undoes.append(old)
        if undoes.count > 100 { undoes.removeFirst() }
        redoes = []
        put(new, for: old)
    }

    /// Settings of the view, which are no edits: they work on a locked board, and undo leaves them.
    public func set(_ make: (inout MetricsBoard) -> Void) {
        guard var new = board else { return }
        make(&new)
        store.save(new)
    }

    public func toggleLock() {
        keepDraft()
        set { $0.isLocked.toggle() }
        draft = isLocked ? nil : selected.flatMap { board?[$0] }
    }

    @discardableResult
    public func add(_ kind: BoardObject.Kind, at point: CGPoint? = nil) -> UUID? {
        guard let board, !board.isLocked else { return nil }
        var object = BoardObject(kind)
        object.frame.origin = board.freePlace(object.frame.size, near: point, within: canvasWidth)
        if kind.holdsValue {
            // Two fields with one name could not be told apart.
            let names = Set(board.objects.filter(\.kind.holdsValue).map(\.variable))
            var number = 2
            while names.contains(object.variable) {
                object.variable = "\(kind.rawValue)\(number)"
                number += 1
            }
        }
        change { $0.objects.append(object) }
        if kind.holdsValue { prepare(object) }
        select(object.id)
        revealed += 1
        return object.id
    }

    /// "Add to Metrics Board" of a chart: a new object on that board, or on a new one.
    public func add(chart spec: ChartSpec, query: String, to id: UUID?) {
        let target = id ?? store.make().id
        show(target)
        guard let board, !board.isLocked else { return }
        var object = BoardObject(BoardObject.Kind(spec.kind))
        object.chart = spec
        object.query = query
        if spec.ys.count == 1, let name = spec.ys.first { object.label = "\(name) by \(spec.x)" }
        object.frame.origin = board.freePlace(object.frame.size, near: nil, within: canvasWidth)
        change { $0.objects.append(object) }
        select(object.id)
        revealed += 1
        Task { await load(object.id) }
        schedule(object.id)
    }

    public func duplicate(_ id: UUID) {
        guard var copy = board?[id] else { return }
        copy.id = UUID()
        copy.frame.origin.x += MetricsBoard.step
        copy.frame.origin.y += MetricsBoard.step
        change { $0.objects.append(copy) }
        select(copy.id)
        restart(copy.id)
    }

    public func delete(_ id: UUID) {
        guard !isLocked else { return }
        change { $0[id] = nil }
        if selected == id {
            selected = nil
            draft = nil
        }
        drop(id)
    }

    private func drop(_ id: UUID) {
        states[id]?.timer?.cancel()
        states[id]?.run += 1
        states[id] = nil
    }

    public func link(_ from: UUID, _ to: UUID) {
        guard let board, board.canLink(from, to) else { return }
        change { $0.links.append(BoardLink(from: from, to: to)) }
        // It can only be right now, with the value or the connection it was waiting for.
        if board[from]?.kind != .button, board[to]?.kind.showsRows == true, isRunning { Task { await load(to) } }
    }

    public func unlink(_ link: BoardLink) { change { $0.links.removeAll { $0 == link } } }

    // MARK: Selection and settings

    public func select(_ id: UUID?) {
        guard id != selected else { return }
        keepDraft()
        selected = id
        draft = isLocked ? nil : id.flatMap { board?[$0] }
        takeKeyboard()
    }

    public func arrange(_ direction: MetricsBoard.Direction) {
        change { $0.arrange(direction) }
        draft = draft.flatMap { old in board?[old.id].map { new in var kept = old; kept.frame = new.frame; return kept } }
        rearranged += 1
    }

    /// OK in the settings.
    public func keepDraft() {
        guard let draft, let id = selectedBoardID, let old = store[id]?[draft.id] else { return }
        var new = draft
        // Moving it does not wait for OK.
        new.frame = old.frame
        guard new != old else { return }
        change { $0[new.id] = new }
        self.draft = new
        if Self.runsAnew(old, new) { restart(new.id) } else { redraw(new.id) }
    }

    public func cancelDraft() {
        draft = nil
        selected = nil
    }

    public var draftIsChanged: Bool {
        guard var draft, let old = board?[draft.id] else { return false }
        draft.frame = old.frame
        return draft != old
    }

    private static func runsAnew(_ old: BoardObject, _ new: BoardObject) -> Bool {
        old.query != new.query || old.refresh != new.refresh || old.readsChoices != new.readsChoices || old.choices != new.choices || old.value != new.value
            || old.variable != new.variable || old.connectionID != new.connectionID || old.database != new.database
    }

    private func restart(_ id: UUID) {
        guard let object = board?[id] else { return }
        state(id).timer?.cancel()
        if object.kind.holdsValue { prepare(object) }
        if object.kind == .connection {
            for taker in takers(of: id) where taker.kind.showsRows { Task { await load(taker.id) } }
        }
        guard isRunning, object.kind.showsRows else { return }
        Task { await load(id) }
        schedule(id)
    }

    // MARK: Dragging

    public func move(_ id: UUID, by offset: CGSize, edges: Edge.Set = []) {
        guard !isLocked, let frame = board?[id]?.frame else { return }
        var new = frame
        let least = BoardObject.Kind.smallest
        if edges.isEmpty {
            new.origin.x = MetricsBoard.snap(frame.minX + offset.width)
            new.origin.y = MetricsBoard.snap(frame.minY + offset.height)
        }
        if edges.contains(.trailing) { new.size.width = max(least.width, MetricsBoard.snap(frame.maxX + offset.width) - frame.minX) }
        if edges.contains(.bottom) { new.size.height = max(least.height, MetricsBoard.snap(frame.maxY + offset.height) - frame.minY) }
        if edges.contains(.leading) {
            new.origin.x = min(frame.maxX - least.width, MetricsBoard.snap(frame.minX + offset.width))
            new.size.width = frame.maxX - new.minX
        }
        if edges.contains(.top) {
            new.origin.y = min(frame.maxY - least.height, MetricsBoard.snap(frame.minY + offset.height))
            new.size.height = frame.maxY - new.minY
        }
        moving = (id, new)
    }

    public func endMove() {
        guard let moving else { return }
        self.moving = nil
        change { $0[moving.id]?.frame = moving.frame }
        draft?.frame = moving.frame
    }

    /// The arrow keys move the chosen object by one step.
    public func nudge(_ x: Double, _ y: Double) {
        guard let selected else { return }
        move(selected, by: CGSize(width: x * MetricsBoard.step, height: y * MetricsBoard.step))
        endMove()
    }

    public func frame(_ object: BoardObject) -> CGRect { moving?.id == object.id ? moving?.frame ?? object.frame : object.frame }

    public func dragLink(from id: UUID, to point: CGPoint) {
        guard !isLocked else { return }
        linking = (id, point)
    }

    public func endLink() {
        guard let linking else { return }
        self.linking = nil
        // The one drawn on top.
        if let target = board?.objects.last(where: { $0.frame.contains(linking.to) && $0.id != linking.from }) { link(linking.from, target.id) }
    }

    /// The object an arrow being drawn would go to.
    public var linkTarget: UUID? {
        guard let linking, let board, let target = board.objects.last(where: { $0.frame.contains(linking.to) && $0.id != linking.from }) else { return nil }
        return board.canLink(linking.from, target.id) ? target.id : nil
    }

    // MARK: Running

    /// "Status": starts or stops the refreshing of the whole board.
    public func toggleRunning() {
        isRunning.toggle()
        guard isRunning, let board else {
            for state in states.values { state.timer?.cancel() }
            return
        }
        for object in board.objects where object.kind.showsRows { Task { await load(object.id) } }
        schedule()
    }

    private func schedule() { for object in board?.objects ?? [] { schedule(object.id) } }

    private func schedule(_ id: UUID) {
        let state = state(id)
        state.timer?.cancel()
        guard isRunning, let object = board?[id], object.kind.showsRows, case .every(let seconds) = object.refresh else { return }
        state.timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled, let self else { return }
                // A slow query is waited for, not sent once more on top.
                if !state.isLoading { await load(id) }
            }
        }
    }

    private func takers(of id: UUID) -> [BoardObject] {
        guard let board else { return [] }
        return board.links.filter { $0.from == id }.compactMap { board[$0.to] }
    }

    /// The values of the fields that are connected to it.
    public func values(for id: UUID) -> [String: String] {
        guard let board else { return [:] }
        var values: [String: String] = [:]
        for link in board.links where link.to == id {
            if let sender = board[link.from], sender.kind.holdsValue, !sender.variable.isEmpty { values[sender.variable] = state(sender.id).sent }
        }
        return values
    }

    /// Sends the value of a field, or the click of a button, along its arrows.
    public func send(_ id: UUID) async {
        var told: Set<UUID> = []
        await send(id, told: &told)
    }

    private func send(_ id: UUID, told: inout Set<UUID>) async {
        guard told.insert(id).inserted, let object = board?[id] else { return }
        if object.kind.holdsValue { state(id).sent = state(id).value }
        for taker in takers(of: id) {
            switch taker.kind {
            case .table, .score, .bar, .line, .pie:
                if taker.refresh == .onEvent { await load(taker.id, asked: true) }
            case .input, .dropdown:
                if taker.kind == .dropdown, taker.readsChoices { await load(taker.id, asked: true) }
                if taker.submit == .onEvent { await send(taker.id, told: &told) }
            case .exporter: await export(taker.id)
            case .importer: await startImport(taker.id)
            case .button: await send(taker.id, told: &told)
            case .connection: break
            }
        }
    }

    /// The connection an object uses: the one of a Connection object with an arrow to it, else the workspace's.
    func source(for id: UUID) async throws -> (key: String, workspace: WorkspaceModel) {
        let connection: SavedConnection, database: String?, schema: String?
        let chosen = board.flatMap { board in
            board.links.lazy.filter { $0.to == id }.compactMap { board[$0.from] }.first { $0.kind == .connection }
        }
        if let chosen {
            guard let wanted = chosen.connectionID else { throw ConnectionFailure("Choose a connection in the settings of “\(chosen.title)”.") }
            guard let saved = environment.connections().first(where: { $0.id == wanted }) else {
                throw ConnectionFailure("The connection “\(chosen.connectionName)” is not on this Mac. Choose another one in “\(chosen.title)”.")
            }
            (connection, database, schema) = (saved, chosen.database.isEmpty ? nil : chosen.database, nil)
        } else {
            guard let origin else { throw ConnectionFailure("The workspace of this board is closed. Open the board from a workspace.") }
            (connection, database, schema) = (origin.connection, origin.openedDatabase, origin.shownSchema)
        }
        let key = [connection.id.uuidString, database ?? "", schema ?? ""].joined(separator: "/")
        let workspace: WorkspaceModel
        if let known = sources[key] { workspace = known } else {
            workspace = environment.open(connection, database)
            workspace.shownSchema = schema
            sources[key] = workspace
        }
        // The level that is set now, not the one from when the board was opened.
        workspace.update(connection)
        if workspace.link != .connected { workspace.shownSchema = schema }
        return (key, workspace)
    }

    /// Waits for its turn on that link, connects when needed, and does the work.
    private func inTurn<T: Sendable>(_ source: (key: String, workspace: WorkspaceModel), _ work: @escaping @MainActor (WorkspaceModel) async throws -> T) async throws -> T {
        let before = queues[source.key]
        let task = Task { @MainActor () async throws -> T in
            await before?.value
            let workspace = source.workspace
            if workspace.link != .connected {
                await workspace.connect()
                if case .failed(let reason) = workspace.link { throw ConnectionFailure(reason) }
            }
            return try await work(workspace)
        }
        queues[source.key] = Task { _ = try? await task.value }
        return try await task.value
    }

    /// Runs the query of an object. `asked`: someone clicked for it. By itself a board only reads.
    public func load(_ id: UUID, asked: Bool = false) async {
        guard let object = board?[id], object.kind.showsRows || object.hasQuery else { return }
        let state = state(id)
        state.run += 1
        let mine = state.run
        state.note = nil
        guard !object.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            clear(state)
            state.note = isLocked ? "No query." : "Click here and type a query in the settings."
            return
        }
        state.isLoading = true
        do {
            let result = try await result(of: object, asked: asked, limit: Self.mostRows)
            guard mine == state.run else { return }
            state.isLoading = false
            state.problem = nil
            guard let result else { return state.note = "Not sent." }
            state.lastRun = Date()
            await show(result, of: object, in: state)
        } catch let wait as BoardWaits {
            guard mine == state.run else { return }
            state.isLoading = false
            state.note = wait.reason
        } catch {
            guard mine == state.run else { return }
            state.isLoading = false
            state.problem = error.localizedDescription
        }
    }

    /// Set while an AI agent runs an item: asks the user in its name.
    @TaskLocal static var agentGate: (@MainActor @Sendable (WorkspaceModel, [String]) async throws -> Bool)?

    /// The rows of the last statement; `nil` when Safe Mode's question was answered with no.
    private func result(of object: BoardObject, asked: Bool, limit: Int?) async throws -> QueryResult? {
        let source = try await source(for: object.id)
        let values = values(for: object.id)
        return try await inTurn(source) { workspace in
            guard let runner = workspace.backend?.runner else { throw ConnectionFailure("This connection runs no queries.") }
            let language = runner.language
            if let name = BoardQuery.missing(object.query, values, language: language).first {
                throw ConnectionFailure("Nothing gives $\(name) a value. Connect an input field or a dropdown with the name “\(name)” to this object.")
            }
            let text = BoardQuery.fill(object.query, values, language: language, backslashEscapes: runner.usesBackslashEscapes)
            let statements = BoardQuery.statements(text, runner)
            guard !statements.isEmpty else { throw ConnectionFailure("There is no statement in this query.") }
            if !asked {
                if !statements.allSatisfy({ BoardQuery.onlyReads($0, language: language, backslashEscapes: runner.usesBackslashEscapes) }) {
                    throw BoardWaits(reason: "This query may change data, so it does not run by itself. Click Refresh to run it.")
                }
                if SafeGate.asks(workspace.connection.safeMode, for: statements, language: language) {
                    throw BoardWaits(reason: "The Safe Mode of this connection (\(workspace.connection.safeMode.label)) asks before this query. Click Refresh to run it.")
                }
            } else if let gate = Self.agentGate {
                guard try await gate(workspace, statements) else { return nil }
            } else if await !workspace.confirmSending(statements) {
                return nil
            }
            let outcome = await runner.run(sql: text, maxRows: limit)
            if let failure = outcome.failure {
                // A link that is gone is made again by the next run.
                do { try await workspace.backend?.ping() } catch { await workspace.disconnect() }
                throw ConnectionFailure(failure)
            }
            return outcome.results.last { !$0.columns.isEmpty } ?? outcome.results.last ?? QueryResult()
        }
    }

    private func clear(_ state: BoardObjectState) {
        state.table = nil
        state.grid = nil
        state.rows = nil
        state.data = nil
        state.problem = nil
        state.isLoading = false
    }

    private func show(_ result: QueryResult, of object: BoardObject, in state: BoardObjectState) async {
        guard !result.columns.isEmpty else {
            clear(state)
            state.note = "Done.\(result.rowsAffected.map { " \($0.formatted()) row\($0 == 1 ? "" : "s") changed." } ?? "")"
            return
        }
        if result.truncated { state.note = "Only the first \(result.rows.count.formatted()) rows are shown." }
        let table = ChartTable(columns: result.columns, rows: result.rows)
        let sameColumns = state.table?.columns == table.columns && state.shownQuery == object.query
        state.table = table
        state.shownQuery = object.query
        switch object.kind {
        case .table:
            // The same grid goes on, so what is scrolled and selected does not jump with every refresh.
            if sameColumns, let rows = state.rows, let grid = state.grid {
                guard rows.rows != result.rows else { break }
                rows.replace(result.rows)
                grid.resultRowCount = result.rows.count
                grid.resultWasCut = result.truncated
                await grid.load()
            } else {
                let rows = ResultRows(columns: result.columns, rows: result.rows)
                let grid = TableGridModel(table: object.title, schema: nil, browser: rows, readOnlyReason: "A board only shows rows.", isQueryResult: true, limit: Int(Int32.max))
                grid.resultRowCount = result.rows.count
                grid.resultWasCut = result.truncated
                state.rows = rows
                state.grid = grid
                await grid.load()
            }
        case .dropdown:
            state.options = object.options(result.rows)
            choose(among: state)
        default:
            redraw(object.id)
        }
    }

    /// Draws the chart of the rows that are here. Without columns to draw it takes the likely ones, and keeps them.
    private func redraw(_ id: UUID) {
        guard let object = board?[id], let kind = object.kind.chart, let table = states[id]?.table else { return }
        states[id]?.data = ChartData.make(Self.spec(object, kind, table), table)
    }

    static func spec(_ object: BoardObject, _ kind: ChartSpec.Kind, _ table: ChartTable) -> ChartSpec {
        var spec = object.chart
        spec.kind = kind
        let likely = ChartSpec.suggested(for: table)
        if spec.x.isEmpty { spec.x = likely.x }
        if spec.ys.isEmpty { spec.ys = likely.ys }
        if kind == .pie { spec.ys = Array(spec.ys.prefix(1)) }
        return spec
    }

    /// The two texts of a scoreboard, from the first row.
    public func score(_ object: BoardObject) -> (score: String, detail: String)? {
        guard let table = states[object.id]?.table, let row = table.rows.first else { return nil }
        func text(_ name: String, _ standard: Int) -> String {
            let at = name.isEmpty ? (table.columns.indices.contains(standard) ? standard : nil) : table.index(of: name)
            guard let at else { return name.isEmpty ? "" : "no column “\(name)”" }
            return row[at].display
        }
        return (text(object.score, 0), text(object.detail, 1))
    }

    /// Reads the columns of the query in the settings, so they can be chosen before OK.
    public func readColumns() async {
        keepDraft()
        guard let selected else { return }
        await load(selected, asked: true)
    }

    // MARK: Export and import

    /// Asks for a file and writes the rows of the query to it.
    public func export(_ id: UUID) async {
        guard let object = board?[id], object.kind == .exporter else { return }
        let state = state(id)
        guard !state.isLoading else { return }
        state.note = nil
        state.problem = nil
        guard !object.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return state.problem = "Type a query in the settings first." }
        if object.format == .sql, object.table.isEmpty { return state.problem = "An SQL file needs the name of the table to insert into. Type it in the settings." }
        var options = ExportOptions.standard
        options.format = switch object.format { case .csv: .csv; case .json: .json; case .sql: .sql; case .excel: .excel }
        options.gzip = false
        guard let url = await Self.fileToWrite(object.title + "." + options.fileExtension) else { return }
        state.isLoading = true
        defer { state.isLoading = false }
        var output: ExportFile?
        do {
            guard let result = try await result(of: object, asked: true, limit: nil) else { return state.note = "Not sent." }
            guard !result.columns.isEmpty else { throw ConnectionFailure("The query returned no columns.") }
            let names = result.columns.map(\.name)
            let rows = ResultRows(columns: result.columns, rows: result.rows)
            let grid = TableGridModel(table: "Result", schema: nil, browser: rows, readOnlyReason: "", isQueryResult: true, limit: Int(Int32.max))
            await grid.load()
            var statements: [String] = []
            let values = try await grid.exportRows(.page, columns: names, offset: 0, limit: .max)
            if options.format == .sql {
                guard let writer = try await source(for: id).workspace.backend?.browser else { throw ConnectionFailure("This connection writes no SQL.") }
                rows.target = ResultRows.Target(table: object.table, schema: nil, writer: writer)
                statements = try grid.insertStatements(columns: names, rows: values)
            }
            let file = try ExportFile(url, options: options)
            output = file
            try file.startTable(object.title, columns: names)
            try file.add(values, statements: statements)
            try file.endTable()
            try file.close()
            state.note = "Exported \(values.count.formatted()) row\(values.count == 1 ? "" : "s") to \(url.lastPathComponent).\(file.note)"
            state.lastRun = Date()
        } catch {
            output?.discard()
            state.problem = error.localizedDescription
        }
    }

    static func fileToWrite(_ name: String) async -> URL? {
        #if DEBUG
        if let url = DebugDriver.panelURL() { return url }
        #endif
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name.replacingOccurrences(of: "/", with: "-")
        return await panel.begin() == .OK ? panel.url : nil
    }

    /// Opens the import window for the object's kind of file and table.
    public func startImport(_ id: UUID) async {
        guard let object = board?[id], object.kind == .importer else { return }
        let state = state(id)
        state.problem = nil
        do {
            let source = try await source(for: id)
            try await inTurn(source) { workspace in
                let kind: ImportKind = switch object.importKind { case .csv: .csv; case .json: .json; case .sql: .sqlDump }
                guard kind == .sqlDump ? workspace.canImportSQL : workspace.canImportRows else {
                    throw ConnectionFailure("Files cannot be imported into this database.")
                }
                @MainActor func find() -> SidebarItem? { workspace.sections.flatMap(\.items).first { $0.kind == .table && $0.name == object.table } }
                // The table may have been made since the list was read.
                if kind != .sqlDump, find() == nil || object.table.isEmpty { await workspace.reloadItems() }
                let item = find()
                if kind != .sqlDump, !object.table.isEmpty, item == nil { throw ConnectionFailure("There is no table \(object.table) in this database.") }
                workspace.startImport(kind, into: item)
            }
        } catch { state.problem = error.localizedDescription }
    }

    /// Ends the timers and the links; the window is closed.
    public func close() {
        keepDraft()
        for state in states.values { state.timer?.cancel(); state.run += 1 }
        states = [:]
        selectedBoardID = nil
        selected = nil
        draft = nil
        let open = sources.values
        sources = [:]
        queues = [:]
        for workspace in open {
            workspace.answerSafePrompt(send: false)
            Task { await workspace.disconnect() }
        }
    }
}

/// Why a query was not run by itself.
private struct BoardWaits: Error { let reason: String }
