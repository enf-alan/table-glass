import Foundation
import Testing
import TableGlassCore

@testable import TableGlassKit

/// Two servers with databases, and tools that only write down what they were asked.
private final class Servers: DumpRunning, @unchecked Sendable {
    private let lock = NSLock()
    var facts: [String: DatabaseFacts] = [:]
    var databases: [String: [String]] = [:]
    var created: [String] = []
    private var calls: [DumpInvocation] = []
    var fails: String?
    var holds = false
    private var stopped = false
    var ran: [DumpInvocation] { lock.withLock { calls } }

    func run(_ invocation: DumpInvocation, onLog: @escaping @Sendable (String) -> Void) async -> DumpResult {
        lock.withLock { calls.append(invocation) }
        if holds { while !lock.withLock({ stopped }) { try? await Task.sleep(for: .milliseconds(5)) }; return DumpResult(status: 15) }
        let name = (invocation.executable as NSString).lastPathComponent
        if let fails, fails == name { onLog("ERROR: no luck\n"); return DumpResult(status: 1) }
        let raw = invocation.arguments.first { $0.hasPrefix("--file=") }.map { String($0.dropFirst(7)) }
        if let file = invocation.outputFile ?? raw {
            let text = name == "pg_dump" ? "PGDMP x" : "/*M!999999\\- enable the sandbox mode */\nCREATE TABLE a (b text COLLATE utf8mb4_uca1400_ai_ci);\n"
            try? Data(text.utf8).write(to: URL(fileURLWithPath: file))
        }
        return DumpResult(status: 0)
    }
    func cancel() { lock.withLock { stopped = true } }

    var services: BackupServices {
        BackupServices(
            databases: { self.databases[$0.name] ?? [] },
            createDatabase: { self.created.append($1); self.databases[$0.name, default: []].append($1) },
            access: { DumpAccess(connection: $0, password: "pw") },
            facts: { self.facts["\($0.name).\($1)"] ?? DatabaseFacts(version: $0.driver == .postgres ? "PostgreSQL 18.1" : "MySQL 8.4.1") },
            tools: { family in
                family == .postgres
                    ? [DumpTool(family: family, dump: "/t/pg_dump", restore: "/t/pg_restore", client: "/t/psql", version: "19.0")]
                    : [DumpTool(family: family, dump: "/t/mysqldump", client: "/t/mysql", version: "8.4.1")]
            },
            runner: self
        )
    }
}

private func server(_ name: String, _ driver: Driver = .postgres, database: String = "shop") -> SavedConnection {
    var connection = SavedConnection(driver: driver)
    connection.name = name
    connection.host = "\(name).example.test"
    connection.database = database
    return connection
}
private func table(_ name: String, _ schema: String = "public") -> DatabaseFacts.Table { .init(schema: schema, name: name) }
private func newFolder() -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tg-sync-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

@MainActor
@Suite("Sync database")
struct SyncTests {
    private func model(_ servers: Servers, _ connections: [SavedConnection], password: String? = nil) -> SyncModel {
        SyncModel(connections: connections, services: servers.services, backupFolder: newFolder(), defaults: UserDefaults(suiteName: testSuite("sync-\(UUID().uuidString)"))!, password: { _ in password })
    }
    private func finish(_ model: SyncModel) async { while model.isBusy { try? await Task.sleep(for: .milliseconds(5)) } }

    @Test("A plan says what is replaced, created and kept; a new database is made; the restore is one transaction")
    func plain() async {
        let servers = Servers()
        servers.databases = ["live": ["shop", "blog"], "local": ["shop"]]
        servers.facts["live.shop"] = .init(version: "PostgreSQL 18.1", tables: [table("orders"), table("customers")])
        servers.facts["local.shop"] = .init(version: "PostgreSQL 18.1", tables: [table("orders"), table("notes")])
        let live = server("live"), local = server("local"), model = model(servers, [live, local, server("my", .mysql)])
        await model.pick(live, .from)
        #expect(model.ticked == ["shop"] && model.choices(.to).map(\.name) == ["live", "local"])
        await model.pick(local, .to)
        #expect(model.problem == "Pick the database to copy to")
        model.pickTarget("shop")
        await model.syncNow()
        #expect(model.plan?.items.first?.lines.map { "\($0.table.title) \($0.action.rawValue)" } == ["customers Create", "notes Kept", "orders Replace"])
        model.confirm()
        await finish(model)
        #expect(servers.ran.map { ($0.executable as NSString).lastPathComponent } == ["pg_dump", "pg_restore", "psql"])
        #expect(servers.ran[2].arguments.contains("--single-transaction") && servers.ran[2].arguments.contains("--host=local.example.test"))
        #expect(servers.ran.allSatisfy { !$0.arguments.joined().contains("pw") })
        guard case .done = model.phase else { Issue.record("\(model.phase)"); return }

        model.newName = "shop"
        model.addDatabase()
        #expect(model.to.problem != nil)
        model.newName = "copy"
        model.addDatabase()
        await model.syncNow()
        #expect(model.plan?.items.first?.unit.creates == true)
        model.confirm()
        await finish(model)
        #expect(servers.created == ["copy"])
        // The list is read again after the sync has ended.
        for _ in 0..<400 where !model.to.databases.contains("copy") { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(model.to.databases.contains("copy"))
    }

    @Test("Itself, an older server and tables others are built on are refused; dependents can be added")
    func refusals() async {
        let servers = Servers()
        servers.databases = ["live": ["shop"], "old": ["shop"], "local": ["shop"]]
        let both = [table("orders"), table("customers"), table("totals")]
        servers.facts["live.shop"] = .init(version: "PostgreSQL 18.1", tables: both)
        servers.facts["old.shop"] = .init(version: "PostgreSQL 15.1")
        servers.facts["local.shop"] = .init(version: "PostgreSQL 18.1", tables: both)
        servers.facts["local.shop"]?.uses = [.init(used: table("customers"), by: table("orders")), .init(used: table("orders"), by: table("totals"))]
        let live = server("live"), model = model(servers, [live, server("old"), server("local")])
        await model.pick(live, .from)
        for (place, words) in [("live", "itself"), ("old", "older")] {
            await model.pick(model.connections.first { $0.name == place }!, .to)
            model.pickTarget("shop")
            await model.syncNow()
            #expect(model.plan?.items.first?.problem?.contains(words) == true)
            model.confirm()
            #expect(servers.ran.isEmpty)
        }
        await model.expand("shop")
        model.toggle(table("orders"), of: "shop")
        model.toggle(table("totals"), of: "shop")
        #expect(model.someTables["shop"] == [table("customers")])
        await model.pick(model.connections[2], .to)
        model.pickTarget("shop")
        await model.syncNow()
        #expect(model.plan?.items.first?.dependents == [table("orders"), table("totals")])
        await model.addDependents()
        #expect(model.plan?.isBlocked == false && model.someTables["shop"]?.count == 3)
        model.confirm()
        await finish(model)
        #expect(servers.ran.first?.arguments.filter { $0.hasPrefix("--table=") }.count == 3)
        #expect(servers.ran.first?.arguments.contains("--table=\"public\".\"orders\"") == true)
    }

    @Test("Several databases: names that are taken are skipped, written over or kept beside")
    func duplicates() async {
        let servers = Servers()
        servers.databases = ["live": ["a", "b"], "local": ["a", "a_2"]]
        let live = server("live", database: "a"), local = server("local"), model = model(servers, [live, local])
        await model.pick(live, .from)
        await model.pick(local, .to)
        model.toggle("b")
        await model.syncNow()
        #expect(model.duplicates == ["a"] && model.plan == nil)
        await model.syncNow(.skip)
        #expect(model.plan?.items.map(\.unit.target) == ["b"])
        model.showsPlan = false
        await model.syncNow()
        await model.syncNow(.keepBoth)
        #expect(model.plan?.items.map(\.unit.target) == ["a_3", "b"])
        await model.pick(local, .to)
        await model.syncNow()
        await model.syncNow(.override)
        #expect(model.plan?.items.map(\.unit.target) == ["a", "b"])
    }

    @Test("Safe Mode asks for the password of the connection that is written")
    func safeMode() async {
        let servers = Servers()
        servers.databases = ["live": ["shop"], "local": ["shop"]]
        var local = server("local")
        local.safeMode = .safe2
        let live = server("live"), model = model(servers, [live, local], password: "secret")
        await model.pick(live, .from)
        await model.pick(local, .to)
        model.pickTarget("shop")
        await model.syncNow()
        model.confirm()
        #expect(model.passwordProblem != nil && servers.ran.isEmpty)
        model.askedPassword = "secret"
        model.confirm()
        await finish(model)
        #expect(servers.ran.count == 3)
    }

    @Test("To a folder: a file for each database, never over one that is there; names can be changed")
    func toFolder() async throws {
        let servers = Servers(), folder = newFolder()
        servers.databases = ["my": ["shop", "blog", "mysql"]]
        try Data("old".utf8).write(to: folder.appendingPathComponent("shop.sql"))
        let my = server("my", .mysql), model = model(servers, [my])
        await model.pick(my, .from)
        #expect(model.allSources == ["shop", "blog"])
        await model.pick(folder: folder, .to)
        model.toggle("blog")
        model.startRenaming("blog")
        model.renameText = "../news"
        model.finishRenaming()
        await model.syncNow()
        model.confirm()
        await finish(model)
        #expect(model.savedFiles.map(\.lastPathComponent) == ["shop_2.sql", "-news.sql"])
        #expect(try String(contentsOf: folder.appendingPathComponent("shop.sql"), encoding: .utf8) == "old")
        await model.pick(folder: folder, .from)
        #expect(model.from.problem == "Only one side can be a folder.")
    }

    @Test("MySQL: the target is saved first, stays as a file when the restore fails, and can be put back")
    func rescue() async {
        let servers = Servers()
        servers.databases = ["my": ["shop"], "maria": ["shop"]]
        servers.facts["my.shop"] = .init(version: "MySQL 8.4.1", tables: [table("a", "")])
        servers.facts["maria.shop"] = .init(version: "MariaDB 11.4.1", tables: [table("a", "")])
        servers.fails = "mysql"
        let my = server("my", .mysql), maria = server("maria", .mariadb), model = model(servers, [my, maria])
        await model.pick(my, .from)
        await model.pick(maria, .to)
        model.pickTarget("shop")
        await model.syncNow()
        model.confirm()
        await finish(model)
        guard case .failed(let text) = model.phase, let backup = model.rescue?.backup else { Issue.record("\(model.phase)"); return }
        #expect(text.contains("no luck") && FileManager.default.fileExists(atPath: backup.path))
        servers.fails = nil
        model.restoreBackup()
        await finish(model)
        #expect(servers.ran.last?.inputFile == backup.path && !FileManager.default.fileExists(atPath: backup.path))
    }

    @Test("Stop ends the tool and says so")
    func stop() async {
        let servers = Servers()
        servers.databases = ["live": ["shop"], "local": ["shop"]]
        servers.holds = true
        let live = server("live"), local = server("local"), model = model(servers, [live, local])
        await model.pick(live, .from)
        await model.pick(local, .to)
        model.pickTarget("shop")
        await model.syncNow()
        model.confirm()
        while servers.ran.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        model.stop()
        await finish(model)
        #expect(model.phase == .failed("The sync was stopped.") && servers.ran.count == 1)
    }

    @Test("Flags the app sets itself are refused; the options of one database stay its own")
    func options() async {
        for flag in ["--host=x", "-hx", "-p", "--format=plain", "-Fc", "--file=/x"] { #expect(SyncOptions.isRefused(flag, .postgres), "\(flag)") }
        for flag in ["--result-file=x", "-r", "-psecret", "--databases"] { #expect(SyncOptions.isRefused(flag, .mysql), "\(flag)") }
        #expect(!SyncOptions.isRefused("--exclude-table=x", .postgres) && !SyncOptions.isRefused("--skip-lock-tables", .mysql))
        let servers = Servers()
        servers.databases = ["live": ["a", "b"]]
        let live = server("live", database: "a"), model = model(servers, [live])
        await model.pick(live, .from)
        model.showOptions("a")
        model.addFlag("no-owner")
        #expect(model.flagProblem != nil)
        model.addFlag("--host=x")
        #expect(model.flagProblem?.contains("--host") == true)
        model.addFlag("--verbose")
        #expect(model.options(of: "b").flags == ["--verbose"])
        model.applyOptions(toAll: false)
        model.addFlag("--no-comments")
        #expect(model.options(of: "a").flags.count == 2 && model.options(of: "b").flags.count == 1)
        let tool = DumpTool(family: .mysql, dump: "/t/mysqldump", version: "8.4.1")
        #expect(SyncOptions().arguments(.mysql, tool: tool, source: .init(version: "MariaDB 11.4")).contains("--column-statistics=0"))
        #expect(!SyncOptions().arguments(.mysql, tool: tool, source: .init(version: "MySQL 8.4.1")).contains("--column-statistics=0"))
    }

    @Test("Between MySQL and MariaDB the names of collations change, the rows never")
    func dialects() throws {
        #expect(DumpText.translate("  `a` text COLLATE utf8mb4_0900_ai_ci,", number: 9, toMariaDB: true) == "  `a` text COLLATE utf8mb4_unicode_ci,")
        #expect(DumpText.translate("INSERT INTO `a` VALUES ('utf8mb4_0900_ai_ci');", number: 9, toMariaDB: true) == "INSERT INTO `a` VALUES ('utf8mb4_0900_ai_ci');")
        #expect(DumpText.translate("/*M!999999\\- enable the sandbox mode */ ", number: 1, toMariaDB: false) == nil)
        #expect(DumpText.translate("COLLATE=utf8mb4_uca1400_ai_ci;", number: 5, toMariaDB: false) == "COLLATE=utf8mb4_0900_ai_ci;")
        let folder = newFolder(), from = folder.appendingPathComponent("a"), to = folder.appendingPathComponent("b")
        let bytes = Data("one\ntwo\n".utf8) + Data([0xff, 0xfe, 10]) + Data("last".utf8)
        try bytes.write(to: from)
        try DumpText.rewrite(from, to: to) { line, _ in line == "two" ? nil : line }
        #expect(try Data(contentsOf: to) == Data("one\n".utf8) + Data([0xff, 0xfe, 10]) + Data("last".utf8))
        #expect(["shop_2026-12-23_042640.sql.gz", "shop_2.dump", "shop.tar", "2026.sql", "my-app 3.sql"].map { SyncModel.stem($0) } == ["shop", "shop", "shop", "2026", "my-app"])
    }
}

@MainActor
@Suite("Scheduled tasks")
struct ScheduleTests {
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private func day(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    @Test("The next time of each kind of repeat")
    func times() {
        var r = TaskRepeat()
        let now = day("2027-01-30T10:15:00Z")
        func next() -> Date? { r.next(after: now, calendar: utc) }
        #expect(next() == day("2027-01-31T02:00:00Z"))
        r.kind = .hourly; r.minute = 5
        #expect(next() == day("2027-01-30T11:05:00Z"))
        r.kind = .weekly; r.weekdays = [2, 7]
        #expect(next() == day("2027-02-01T02:05:00Z"))
        r.kind = .monthly; r.day = 30; r.minute = 0
        #expect(next() == day("2027-02-28T02:00:00Z"))
        r.kind = .once; r.date = now; r.hour = 23
        #expect(next() == day("2027-01-30T23:00:00Z"))
        r.hour = 1
        #expect(next() == nil)
        r.kind = .manually
        #expect(next() == nil)
    }

    private final class Clock { var now = Date(timeIntervalSince1970: 1_800_000_000) }

    private func center(_ servers: Servers, _ connections: [SavedConnection], folder: URL = newFolder(), clock: Clock = Clock(), password: String? = nil) -> TaskCenter {
        TaskCenter(folder: folder, connection: { id in connections.first { $0.id == id } }, services: { servers.services }, password: { _ in password }, now: { clock.now })
    }

    @Test("A backup runs when due, once for all it missed, keeps the last files, and is there after a restart")
    func backup() async {
        let servers = Servers(), clock = Clock(), folder = newFolder(), store = newFolder()
        servers.databases = ["live": ["shop"]]
        let live = server("live"), center = center(servers, [live], folder: store, clock: clock)
        var said: [String] = []
        center.notify = { title, _, _ in said.append(title) }
        var task = ScheduledTask()
        task.name = "Nightly"
        task.fromConnection = live.id
        task.databases = ["shop"]
        task.toFolder = folder.path
        task.keepLast = 2
        task.after = "echo done $TABLEGLASS_STATUS"
        center.save(task)
        center.checkClock()
        #expect(center.runs.isEmpty)
        // Not a backup of this task: it is never removed.
        try? Data("mine".utf8).write(to: folder.appendingPathComponent("a.dump"))
        for _ in 0..<4 {
            clock.now += 3 * 86400
            center.checkClock()
            await center.waitForAll()
        }
        #expect(center.runs.count == 4 && center.runs.allSatisfy { $0.outcome == .worked }, "\(center.runs.map(\.text))")
        #expect((try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.count == 3)
        #expect(center.log(center.runs[0].id).contains("done worked") && said.isEmpty)
        let again = self.center(servers, [live], folder: store, clock: clock)
        #expect(again.tasks == center.tasks && again.runs == center.runs)
        again.delete(task.id)
        #expect(again.tasks.isEmpty && again.runs.isEmpty && FileManager.default.fileExists(atPath: folder.appendingPathComponent("a.dump").path))
    }

    @Test("A script that fails stops the backup; a script that takes too long is ended; failures are told")
    func scripts() async {
        let servers = Servers(), live = server("live"), center = center(servers, [live])
        servers.databases = ["live": ["shop"]]
        var said: [String] = []
        center.notify = { title, _, _ in said.append(title) }
        var task = ScheduledTask()
        task.name = "B"; task.fromConnection = live.id; task.databases = ["shop"]; task.toFolder = newFolder().path
        task.before = "exit 3"
        center.save(task)
        await center.run(task.id)?.value
        #expect(center.runs[0].text.contains("status 3") && servers.ran.isEmpty && said == ["B: failed"] && center.hasNews)
        task.before = "sleep 5"; task.timeout = 1
        center.save(task)
        await center.run(task.id)?.value
        #expect(center.runs[0].text.contains("within 1 seconds") && servers.ran.isEmpty)
        task.before = ""; task.toFolder = "/nowhere/at/all"
        center.save(task)
        await center.run(task.id)?.value
        #expect(center.runs[0].text.contains("is not there"))
    }

    @Test("A sync waits for approval, and asks again when it would replace more")
    func approval() async {
        let servers = Servers(), live = server("live")
        var local = server("local")
        local.safeMode = .safe1
        servers.databases = ["live": ["shop"], "local": ["shop"]]
        servers.facts["live.shop"] = .init(version: "PostgreSQL 18.1", tables: [table("a"), table("b")])
        servers.facts["local.shop"] = .init(version: "PostgreSQL 18.1", tables: [table("a")])
        let center = center(servers, [live, local], password: "pw")
        var task = ScheduledTask()
        task.name = "S"; task.fromConnection = live.id; task.databases = ["shop"]; task.toConnection = local.id
        center.save(task)
        await center.run(task.id)?.value
        #expect(center.runs[0].outcome == .skipped && servers.ran.isEmpty)
        await center.approve(task.id)
        center.finishApproval()
        #expect(center.approving?.problem != nil)
        center.approving?.password = "pw"
        center.finishApproval()
        #expect(center.approving == nil && !center.needsApproval(center.tasks[0]))
        await center.run(task.id)?.value
        #expect(center.runs[0].outcome == .worked, "\(center.runs[0].text)")
        // The first run made b; it may be replaced now. c was not there when it was agreed.
        servers.facts["local.shop"]?.tables = [table("a"), table("b")]
        await center.run(task.id)?.value
        #expect(center.runs[0].outcome == .worked)
        servers.facts["live.shop"]?.tables.append(table("c"))
        servers.facts["local.shop"]?.tables.append(table("c"))
        let before = servers.ran.count
        await center.run(task.id)?.value
        #expect(center.runs[0].outcome == .skipped && center.runs[0].text.contains("shop.c") && servers.ran.count == before)
        // Another target is another question.
        var changed = center.tasks[0]
        changed.targetDatabase = "other"
        center.save(changed)
        #expect(center.needsApproval(center.tasks[0]))
    }

    @Test("A folder of dumps: the newest of each name, and never the same file twice")
    func fromFolder() async {
        let servers = Servers(), local = server("local"), folder = newFolder()
        servers.databases = ["local": ["shop", "blog"]]
        let old = folder.appendingPathComponent("shop_2027-01-01.dump")
        for name in ["shop_2027-01-01.dump", "shop_2027-01-02.dump", "blog.dump", "x.sql"] { try? Data("PGDMP".utf8).write(to: folder.appendingPathComponent(name)) }
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -9000)], ofItemAtPath: old.path)
        let center = center(servers, [local])
        var task = ScheduledTask()
        task.name = "R"; task.fromFolder = folder.path; task.toConnection = local.id
        center.save(task)
        await center.approve(task.id)
        center.finishApproval()
        await center.run(task.id)?.value
        #expect(center.runs[0].outcome == .worked && servers.ran.count == 4, "\(center.runs[0].text)")
        await center.run(task.id)?.value
        #expect(center.runs[0].text.contains("no new dump file") && servers.ran.count == 4)
    }

    @Test("The launch agent starts the app at the times of the tasks that are on")
    func agent() {
        var a = ScheduledTask(), b = ScheduledTask(), c = ScheduledTask()
        a.rhythm.kind = .weekly; a.rhythm.weekdays = [1, 3]
        b.rhythm.kind = .monthly; b.rhythm.day = 30
        c.isOn = false
        let times = TaskStarter.times([a, b, c])
        #expect(times.compactMap { $0["Weekday"] } == [0, 2] && times.compactMap { $0["Day"] } == [28, 29, 30])
        #expect(TaskStarter().content([c]) == nil)
    }

    @Test("The form refuses what cannot run")
    func form() async {
        var asks = server("asks")
        asks.passwordMode = .askEveryTime
        let live = server("live"), form = TaskFormModel(ScheduledTask(), isNew: true, connections: [live, asks, server("r", .redis)], databases: { _ in ["shop", "blog"] })
        var saved: ScheduledTask?
        form.onSave = { saved = $0 }
        form.save()
        #expect(form.problem != nil && form.connections.count == 2)
        await form.pickFrom(live.id)
        #expect(form.task.databases == ["shop"])
        form.pickTo(folder: newFolder())
        form.task.rhythm.kind = .once
        form.task.rhythm.date = Date(timeIntervalSinceNow: -9 * 86400)
        form.save()
        #expect(form.problem?.contains("passed") == true)
        form.task.rhythm.kind = .daily
        form.save()
        #expect(saved?.name.hasPrefix("shop to ") == true)
        saved = nil
        await form.pickFrom(asks.id)
        form.save()
        #expect(saved == nil && form.problem?.contains("asks for its password") == true)
    }
}
