import Foundation
import Testing
@testable import TableGlassKit

private final class Sessions: @unchecked Sendable {
    var rows: [[String]] = [
        ["11", "app", "shop", "active", "select 1"],
        ["12", "app", "logs", "idle", ""],
        ["13", "bob", "shop", "active", "update t set a = 1"],
    ]
    var killed: [String] = []
    var refuses: Set<String> = []
    var listFailure: String?
    var has = true
}

private struct SessionBackend: WorkspaceBackend, ProcessListing {
    let sessions: Sessions

    func serverVersion() async throws -> String { "Fake 1.0" }
    func loadItems() async throws -> [SidebarSection] { [] }
    func disconnect() async {}

    var hasProcessList: Bool { sessions.has }
    func listProcesses() async throws -> ProcessTable {
        if let failure = sessions.listFailure { throw ConnectionFailure(failure) }
        return ProcessTable(columns: ["id", "user", "db", "state", "query"], rows: sessions.rows, idColumn: 0, databaseColumn: 2)
    }
    func killStatement(for id: String) -> String { "KILL \(id)" }
    func killProcess(id: String) async throws {
        if sessions.refuses.contains(id) { throw ConnectionFailure("not yours") }
        sessions.killed.append(id)
        sessions.rows.removeAll { $0[0] == id }
    }
}

private struct SessionConnector: WorkspaceConnector {
    let sessions: Sessions
    func open(_ connection: SavedConnection) async throws -> WorkspaceBackend { SessionBackend(sessions: sessions) }
}

@MainActor
@Suite("Process list")
struct ProcessListTests {
    private func connected(_ mode: SafeMode = .silent, sessions: Sessions = Sessions()) async -> (WorkspaceModel, Sessions) {
        var connection = SavedConnection(driver: .postgres)
        connection.safeMode = mode
        let model = WorkspaceModel(connection: connection, connector: SessionConnector(sessions: sessions))
        await model.connect()
        return (model, sessions)
    }

    @Test("The list shows every session; a database on the left narrows it; the search narrows the databases")
    func listed() async {
        let (model, _) = await connected()
        #expect(model.listsProcesses)
        model.openProcessList()
        #expect(model.showsProcesses)
        await model.loadProcesses()
        #expect(model.visibleProcesses.count == 3)
        #expect(model.processDatabases == ["logs", "shop"])
        model.processDatabaseSearch = "sh"
        #expect(model.processDatabases == ["shop"])
        model.processDatabaseSearch = ""
        model.pickProcess("12")
        await model.pickDatabaseOfProcesses("shop")
        #expect(model.visibleProcesses.map { model.processID(of: $0) } == ["11", "13"])
        // A picked session that is no longer on screen is not picked any more.
        #expect(model.selectedProcesses.isEmpty)
        await model.pickDatabaseOfProcesses(nil)
        #expect(model.visibleProcesses.count == 3)
    }

    @Test("A click picks one session; with ⌘ more; Kill stops the picked ones and reads the list again")
    func killed() async {
        let (model, sessions) = await connected()
        model.openProcessList()
        await model.loadProcesses()
        await model.killSelectedProcesses()
        #expect(model.processProblem == "Pick the sessions to stop first.")
        model.pickProcess("11")
        model.pickProcess("13")
        #expect(model.selectedProcesses == ["13"])
        model.pickProcess("11", adding: true)
        model.pickProcess("12", adding: true)
        model.pickProcess("12", adding: true)
        #expect(model.selectedProcesses == ["11", "13"])
        await model.killSelectedProcesses()
        #expect(sessions.killed == ["11", "13"])
        #expect(model.visibleProcesses.map { model.processID(of: $0) } == ["12"])
        #expect(model.selectedProcesses.isEmpty && model.processProblem == nil)
    }

    @Test("A session the server will not stop is named; the others are stopped")
    func refused() async {
        let (model, sessions) = await connected()
        sessions.refuses = ["13"]
        model.openProcessList()
        await model.loadProcesses()
        model.pickProcess("11")
        model.pickProcess("13", adding: true)
        await model.killSelectedProcesses()
        #expect(sessions.killed == ["11"])
        #expect(model.processProblem == "Could not stop session 13: not yours")
        #expect(model.visibleProcesses.count == 2)
    }

    @Test("The database picked on the left is let go when its last session ends")
    func databaseGone() async {
        let (model, _) = await connected()
        model.openProcessList()
        await model.loadProcesses()
        await model.pickDatabaseOfProcesses("logs")
        model.pickProcess("12")
        await model.killSelectedProcesses()
        #expect(model.processDatabase == nil)
        #expect(model.visibleProcesses.count == 2)
    }

    @Test("A list that cannot be read says why; a connection with no sessions has no list")
    func problems() async {
        let (model, sessions) = await connected()
        sessions.listFailure = "permission denied"
        model.openProcessList()
        await model.loadProcesses()
        #expect(model.processProblem == "permission denied")
        sessions.listFailure = nil
        await model.loadProcesses()
        #expect(model.processProblem == nil && model.visibleProcesses.count == 3)

        let none = Sessions()
        none.has = false
        let (file, _) = await connected(sessions: none)
        #expect(!file.listsProcesses)
        file.openProcessList()
        #expect(!file.showsProcesses)
    }

    @Test("Alert Mode asks before a kill: Cancel keeps the session, Send stops it")
    func safeMode() async {
        let (model, sessions) = await connected(.alert1)
        model.openProcessList()
        await model.loadProcesses()
        model.pickProcess("12")
        var task = Task { await model.killSelectedProcesses() }
        for _ in 0..<50 where model.safePrompt == nil { await Task.yield() }
        #expect(model.safePrompt?.statements == ["KILL 12"])
        // The list steps aside while the question is up.
        #expect(!model.showsProcesses)
        model.answerSafePrompt(send: false)
        await task.value
        #expect(model.showsProcesses && sessions.killed.isEmpty)
        #expect(model.selectedProcesses == ["12"])
        task = Task { await model.killSelectedProcesses() }
        for _ in 0..<50 where model.safePrompt == nil { await Task.yield() }
        model.answerSafePrompt(send: true)
        await task.value
        #expect(sessions.killed == ["12"])
    }
}
