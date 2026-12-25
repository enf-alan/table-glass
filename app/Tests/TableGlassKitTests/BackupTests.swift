import Foundation
import Testing
@testable import TableGlassKit

private final class FakeRunner: DumpRunning, @unchecked Sendable {
    var invocations: [DumpInvocation] = []
    var status: Int32 = 0
    var says = ""
    var cancels = 0
    /// What a backup "writes".
    var writes: String? = "-- dump"

    func run(_ invocation: DumpInvocation, onLog: @escaping @Sendable (String) -> Void) async -> DumpResult {
        invocations.append(invocation)
        if let writes, let path = invocation.outputFile { try? writes.write(toFile: path, atomically: true, encoding: .utf8) }
        if !says.isEmpty { onLog(says) }
        return DumpResult(status: status)
    }

    func cancel() { cancels += 1 }
}

private final class World: @unchecked Sendable {
    var databases: [String: [String]] = ["pg": ["postgres", "shop"], "my": ["shop", "logs"]]
    var created: [String] = []
    var password = "s3cret"
    var listFailure: String?
    var tools: [DumpFamily: [DumpTool]] = [
        .postgres: [DumpTool(family: .postgres, dump: "/t/pg_dump", restore: "/t/pg_restore", client: "/t/psql", version: "19.0")],
        .mysql: [DumpTool(family: .mysql, dump: "/t/mysqldump", client: "/t/mysql", version: "8.4.13")],
    ]
    let runner = FakeRunner()
}

@MainActor
@Suite("Backup and restore")
struct BackupTests {
    private func connection(_ name: String, _ driver: Driver, database: String = "shop") -> SavedConnection {
        var connection = SavedConnection(driver: driver)
        connection.name = name
        connection.host = "db.example.test"
        connection.port = "5433"
        connection.user = "app"
        connection.database = database
        return connection
    }

    private func model(_ mode: BackupMode, _ world: World = World()) -> (BackupModel, World, [SavedConnection]) {
        let list = [connection("pg", .postgres), connection("my", .mysql), connection("cache", .redis), connection("file", .sqlite)]
        let services = BackupServices(
            databases: { connection in
                if let failure = world.listFailure { throw ConnectionFailure(failure) }
                return world.databases[connection.name] ?? []
            },
            createDatabase: { connection, name in
                world.created.append(name)
                world.databases[connection.name, default: []].append(name)
            },
            access: { DumpAccess(connection: $0, password: world.password) },
            tools: { world.tools[$0] ?? [] },
            runner: world.runner
        )
        let suite = "backup-tests-\(UUID().uuidString)"
        let model = BackupModel(mode: mode, connections: list, services: services, defaults: UserDefaults(suiteName: testSuite(suite))!)
        return (model, world, list)
    }

    private func temporaryFile(_ name: String) -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tg-backup-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(name)
    }

    @Test("The version is read from what each tool prints")
    func versions() {
        #expect(DumpToolFinder.parseVersion("pg_dump (PostgreSQL) 19.0\n") == "19.0")
        #expect(DumpToolFinder.parseVersion("pg_dump (PostgreSQL) 18.7 (Debian 18.7-1.pgdg13+5)") == "18.7")
        #expect(DumpToolFinder.parseVersion("mysqldump  Ver 8.4.13 for Linux on aarch64 (MySQL Community Server - GPL)") == "8.4.13")
        #expect(DumpToolFinder.parseVersion("mariadb-dump from 11.4.14-MariaDB, client 10.19 for debian-linux-gnu (aarch64)") == "11.4.14-MariaDB")
        #expect(DumpToolFinder.parseVersion("mysqldump  Ver 10.19 Distrib 10.11.6-MariaDB, for osx10.19 (arm64)") == "10.11.6-MariaDB")
        #expect(DumpToolFinder.parseVersion("") == "?")
    }

    @Test("Tools are found in the folders given, each once, with what restores beside them")
    func found() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tg-tools-\(UUID().uuidString)")
        let other = folder.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        for name in ["pg_dump", "pg_restore", "psql", "mariadb-dump", "mariadb"] {
            let file = folder.appendingPathComponent(name)
            try "#!/bin/sh\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        try FileManager.default.createSymbolicLink(at: other.appendingPathComponent("pg_dump"), withDestinationURL: folder.appendingPathComponent("pg_dump"))
        let folders = [folder.path, other.path, "/nowhere"]
        let postgres = DumpToolFinder.find(.postgres, in: folders) { _ in "pg_dump (PostgreSQL) 17.2" }
        #expect(postgres.count == 1)
        #expect(postgres.first?.version == "17.2" && postgres.first?.restore?.hasSuffix("/pg_restore") == true && postgres.first?.client?.hasSuffix("/psql") == true)
        #expect(postgres.first?.name == "pg_dump 17.2")
        let mysql = DumpToolFinder.find(.mysql, in: folders) { _ in "mariadb-dump from 11.4.14-MariaDB, client 10.19" }
        #expect(mysql.map(\.name) == ["mariadb-dump 11.4.14-MariaDB"] && mysql.first?.client?.hasSuffix("/mariadb") == true)
        #expect(DumpToolFinder.find(.mysql, in: ["/nowhere"]) { _ in "x" }.isEmpty)
        #expect(DumpToolFinder.folders(custom: " ~/tools ").first == NSHomeDirectory() + "/tools")
    }

    @Test("Options are split into words; quotes keep spaces; the format option is understood")
    func options() {
        #expect(DumpPlan.splitOptions("  --clean  --table='my table' \"--where=a = 1\" ") == ["--clean", "--table=my table", "--where=a = 1"])
        #expect(DumpPlan.splitOptions("").isEmpty)
        #expect(DumpPlan.postgresFormat(in: ["--format=custom"]) == "custom")
        #expect(DumpPlan.postgresFormat(in: ["-Fc"]) == "custom")
        #expect(DumpPlan.postgresFormat(in: ["-F", "t"]) == "tar")
        #expect(DumpPlan.postgresFormat(in: ["--format", "plain"]) == nil)
        #expect(DumpPlan.postgresFormat(in: ["--clean"]) == nil)
    }

    @Test("The file name follows the pattern and gets the ending of its format")
    func names() {
        let date = Date(timeIntervalSince1970: 1_798_000_000)
        func name(_ pattern: String, _ family: DumpFamily = .postgres, _ options: [String] = [], gzip: Bool = false) -> String {
            DumpPlan.fileName(pattern: pattern, place: .init(connection: "Shop live", database: "shop"), date: date, family: family, options: options, gzip: gzip, timeZone: TimeZone(identifier: "UTC")!)
        }
        #expect(name("{database}_{date}_{time}") == "shop_2026-12-23_042640.sql")
        #expect(name("", gzip: true) == "shop_2026-12-23_042640.sql.gz")
        #expect(name("{connection}-{database}", .postgres, ["--format=custom"], gzip: true) == "Shop live-shop.dump")
        #expect(name("{database}", .mysql, ["--format=custom"]) == "shop.sql")
        #expect(name("../{database}") == "_.-shop.sql")
    }

    @Test("A dump file is told from its first bytes")
    func formats() {
        #expect(DumpFileFormat.of(Data([0x1f, 0x8b, 0x08])) == .gzip)
        #expect(DumpFileFormat.of(Data("PGDMP\u{1}".utf8)) == .postgresCustom)
        #expect(DumpFileFormat.of(Data("-- PostgreSQL database dump".utf8)) == .sql)
        #expect(DumpFileFormat.of(Data()) == .sql)
    }

    @Test("The commands: the password travels in the environment, never in the arguments")
    func commands() throws {
        let world = World()
        let pg = connection("pg", .postgres)
        let pgTool = world.tools[.postgres]![0]
        let plain = DumpPlan.backup(DumpAccess(connection: pg, password: "s3cret"), database: "shop", tool: pgTool, options: ["--clean"], gzip: false, output: "/b/shop.sql")
        #expect(plain.executable == "/t/pg_dump")
        #expect(plain.arguments == ["--host=db.example.test", "--port=5433", "--username=app", "--no-password", "--clean", "--file=/b/shop.sql", "--dbname=shop"])
        #expect(plain.environment == ["PGPASSWORD": "s3cret"] && plain.gzipTo == nil && plain.outputFile == "/b/shop.sql")
        #expect(!plain.display.contains("s3cret"))
        let packed = DumpPlan.backup(DumpAccess(connection: pg, password: ""), database: "shop", tool: pgTool, options: [], gzip: true, output: "/b/shop.sql.gz")
        #expect(packed.gzipTo == "/b/shop.sql.gz" && !packed.arguments.contains { $0.hasPrefix("--file") } && packed.environment.isEmpty)
        // The custom format is not packed again.
        let custom = DumpPlan.backup(DumpAccess(connection: pg, password: ""), database: "shop", tool: pgTool, options: ["-Fc"], gzip: true, output: "/b/shop.dump")
        #expect(custom.gzipTo == nil && custom.arguments.contains("--file=/b/shop.dump"))

        var my = connection("my", .mysql)
        my.port = ""
        let myTool = world.tools[.mysql]![0]
        let dump = DumpPlan.backup(DumpAccess(connection: my, password: "pw"), database: "shop", tool: myTool, options: ["--single-transaction"], gzip: false, output: "/b/shop.sql")
        #expect(dump.arguments == ["--host=db.example.test", "--port=3306", "--protocol=TCP", "--user=app", "--single-transaction", "--result-file=/b/shop.sql", "shop"])
        #expect(dump.environment == ["MYSQL_PWD": "pw"])
        my.usesSocket = true
        my.host = "/tmp/mysql.sock"
        #expect(DumpPlan.backup(DumpAccess(connection: my, password: ""), database: "shop", tool: myTool, options: [], gzip: false, output: "/o").arguments.first == "--socket=/tmp/mysql.sock")

        let sql = try DumpPlan.restore(DumpAccess(connection: pg, password: "s3cret"), database: "shop", tool: pgTool, options: ["--clean", "--single-transaction"], input: "/b/in.sql", format: .sql)
        #expect(sql.executable == "/t/psql" && sql.inputFile == "/b/in.sql" && !sql.unzips)
        #expect(sql.arguments == ["--host=db.example.test", "--port=5433", "--username=app", "--no-password", "--dbname=shop", "--set=ON_ERROR_STOP=1", "--quiet", "--single-transaction"])
        let dumpFile = try DumpPlan.restore(DumpAccess(connection: pg, password: ""), database: "shop", tool: pgTool, options: ["--clean"], input: "/b/in.dump", format: .postgresCustom)
        #expect(dumpFile.executable == "/t/pg_restore" && dumpFile.arguments.suffix(3) == ["--dbname=shop", "--clean", "/b/in.dump"] && dumpFile.inputFile == nil)
        let gz = try DumpPlan.restore(DumpAccess(connection: connection("my", .mysql), password: "pw"), database: "shop", tool: myTool, options: [], input: "/b/in.sql.gz", format: .gzip)
        #expect(gz.executable == "/t/mysql" && gz.unzips && gz.arguments.last == "shop")
        #expect(gz.display == "gzip -dc /b/in.sql.gz | mysql --host=db.example.test --port=5433 --protocol=TCP --user=app shop")
        #expect(throws: DumpPlan.Refusal.self) {
            _ = try DumpPlan.restore(DumpAccess(connection: connection("my", .mysql), password: ""), database: "shop", tool: myTool, options: [], input: "/x", format: .postgresCustom)
        }
        #expect(DumpPlan.problem(with: pg) == nil)
    }

    @Test("Only SQL servers are listed; picking one reads its databases and tools and picks its own database")
    func picking() async {
        let (model, world, list) = model(.backup)
        #expect(model.connections.map(\.name) == ["pg", "my"])
        #expect(model.startProblem == "Pick a connection" && !model.canStart)
        model.connectionSearch = "MY"
        #expect(model.visibleConnections.map(\.name) == ["my"])
        await model.pickConnection(list[0].id)
        #expect(model.databases == ["postgres", "shop"] && model.database == "shop")
        #expect(model.tool?.name == "pg_dump 19.0" && model.canStart)
        model.databaseSearch = "post"
        #expect(model.visibleDatabases == ["postgres"])
        // MySQL starts with its usual options; PostgreSQL with none.
        #expect(model.options.isEmpty)
        await model.pickConnection(list[1].id)
        #expect(model.options == "--single-transaction --no-tablespaces" && model.tool?.family == .mysql)
        world.tools[.mysql] = []
        world.listFailure = "Access denied"
        await model.pickConnection(list[0].id)
        #expect(model.databaseProblem?.contains("Access denied") == true && model.database == nil)
        world.listFailure = nil
        await model.pickConnection(list[1].id)
        #expect(model.startProblem == "No mysqldump was found on this Mac. Install it with: brew install mysql-client")
    }

    @Test("A backup runs the tool, says where the file went, and remembers the options for next time")
    func backedUp() async {
        let (model, world, list) = model(.backup)
        await model.pickConnection(list[0].id)
        model.addOption("--clean")
        model.addOption("--clean")
        #expect(model.options == "--clean")
        #expect(!model.offeredOptions.contains { $0.option == "--clean" })
        model.gzip = true
        #expect(model.gzipAdvice?.contains("--format=custom") == true)
        #expect(model.fileName.hasSuffix(".sql.gz"))
        let file = temporaryFile("shop.sql.gz")
        world.runner.says = "pg_dump: dumping contents of table orders\n"
        await model.backup(to: file)
        #expect(world.runner.invocations.count == 1 && world.runner.invocations[0].gzipTo == file.path)
        #expect(world.runner.invocations[0].environment["PGPASSWORD"] == "s3cret")
        guard case let .done(text) = model.phase else { Issue.record("not done: \(model.phase)"); return }
        #expect(text.hasPrefix("shop was saved to shop.sql.gz (7 bytes)"))
        #expect(model.log.contains("$ pg_dump") && model.log.contains("dumping contents") && !model.log.contains("s3cret"))
        #expect(model.lastFile == file)
        // The same choices come back for the next PostgreSQL connection.
        await model.pickConnection(list[1].id)
        await model.pickConnection(list[0].id)
        #expect(model.options == "--clean" && model.gzip)
    }

    @Test("A backup that fails says why and leaves no half file; a stopped one says so")
    func failed() async {
        let (model, world, list) = model(.backup)
        await model.pickConnection(list[0].id)
        let file = temporaryFile("shop.sql")
        world.runner.status = 1
        world.runner.says = "pg_dump: error: connection to server failed: FATAL:  password authentication failed for user \"app\"\n"
        await model.backup(to: file)
        #expect(model.phase == .failed("The backup failed. pg_dump: error: connection to server failed: FATAL:  password authentication failed for user \"app\"."))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        world.runner.says = ""
        await model.backup(to: file)
        #expect(model.phase == .failed("The backup failed. The tool ended with status 1."))
    }

    @Test("Restore: a new database can be made first; the file's kind picks the tool; an error is reported")
    func restored() async throws {
        let (model, world, list) = model(.restore)
        await model.pickConnection(list[0].id)
        model.newDatabaseName = " "
        await model.createDatabase()
        #expect(model.databaseProblem == "The new database needs a name.")
        model.newDatabaseName = "shop"
        await model.createDatabase()
        #expect(model.databaseProblem == "There is already a database named shop." && world.created.isEmpty)
        model.newDatabaseName = "shop_copy"
        await model.createDatabase()
        #expect(world.created == ["shop_copy"] && model.database == "shop_copy" && model.newDatabaseName == nil)

        let sql = temporaryFile("in.sql")
        try "create table t (a int);".write(to: sql, atomically: true, encoding: .utf8)
        await model.restore(from: sql)
        #expect(world.runner.invocations.last?.executable == "/t/psql" && world.runner.invocations.last?.inputFile == sql.path)
        guard case let .done(text) = model.phase else { Issue.record("not done: \(model.phase)"); return }
        #expect(text.hasPrefix("in.sql was restored into shop_copy"))

        let custom = temporaryFile("in.dump")
        try Data("PGDMP....".utf8).write(to: custom)
        world.runner.status = 1
        world.runner.says = "pg_restore: error: could not execute query: ERROR:  relation \"t\" already exists\n"
        await model.restore(from: custom)
        #expect(world.runner.invocations.last?.executable == "/t/pg_restore")
        guard case let .failed(why) = model.phase else { Issue.record("not failed"); return }
        #expect(why.contains("already exists") && why.hasSuffix("What ran before the error stays in shop_copy."))

        // A PostgreSQL file is not sent to MySQL.
        await model.pickConnection(list[1].id)
        model.pickDatabase("shop")
        let before = world.runner.invocations.count
        await model.restore(from: custom)
        #expect(world.runner.invocations.count == before)
        #expect(model.phase == .failed("This file is a PostgreSQL custom format dump. It cannot be restored into MySQL."))
    }

    @Test("The real runner: output is packed with gzip, a failing tool fails the run, and input is unpacked")
    func realRunner() async throws {
        let folder = temporaryFile("x").deletingLastPathComponent()
        let tool = folder.appendingPathComponent("fakedump")
        try "#!/bin/sh\necho \"-- rows for $1\"\necho \"working on $1\" >&2\n[ \"$1\" = bad ] && exit 3\nexit 0\n".write(to: tool, atomically: true, encoding: .utf8)
        let reader = folder.appendingPathComponent("fakeclient")
        try "#!/bin/sh\ncat > \"$1\"\n".write(to: reader, atomically: true, encoding: .utf8)
        for file in [tool, reader] { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path) }
        let runner = ProcessDumpRunner()
        let said = Said()
        let packed = folder.appendingPathComponent("out.sql.gz")
        let good = await runner.run(DumpInvocation(executable: tool.path, arguments: ["shop"], environment: [:], gzipTo: packed.path, outputFile: packed.path)) { said.add($0) }
        #expect(good.succeeded)
        #expect(said.text.contains("working on shop"))
        #expect(DumpFileFormat.of(file: packed) == .gzip)
        // The packed file goes back in through gzip to a tool that reads its input.
        let copy = folder.appendingPathComponent("copy.txt")
        let back = await runner.run(DumpInvocation(executable: reader.path, arguments: [copy.path], environment: [:], inputFile: packed.path, unzips: true)) { _ in }
        #expect(back.succeeded)
        #expect((try? String(contentsOf: copy, encoding: .utf8)) == "-- rows for shop\n")
        let plain = folder.appendingPathComponent("plain.txt")
        let direct = await runner.run(DumpInvocation(executable: reader.path, arguments: [plain.path], environment: [:], inputFile: copy.path)) { _ in }
        #expect(direct.succeeded && (try? String(contentsOf: plain, encoding: .utf8)) == "-- rows for shop\n")
        // The tool fails, gzip does not: the run still fails.
        let bad = await runner.run(DumpInvocation(executable: tool.path, arguments: ["bad"], environment: [:], gzipTo: packed.path, outputFile: packed.path)) { _ in }
        #expect(bad.status == 3)
        // Stop ends a run that would go on, with and without the gzip pipe, and every part of it.
        let slow = folder.appendingPathComponent("slowdump")
        try "#!/bin/sh\necho started >&2\nexec sleep 30\n".write(to: slow, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slow.path)
        for piped in [false, true] {
            let began = Date()
            let stopper = Task {
                try? await Task.sleep(for: .milliseconds(500))
                runner.cancel()
            }
            let stopped = await runner.run(DumpInvocation(executable: slow.path, arguments: [], environment: [:], gzipTo: piped ? packed.path : nil)) { _ in }
            await stopper.value
            #expect(!stopped.succeeded)
            #expect(Date().timeIntervalSince(began) < 10)
        }
        let missing = await runner.run(DumpInvocation(executable: folder.appendingPathComponent("nothing").path, arguments: [], environment: [:])) { _ in }
        #expect(!missing.succeeded)
    }
}

private final class Said: @unchecked Sendable {
    private let lock = NSLock()
    private var parts = ""
    func add(_ text: String) { lock.withLock { parts += text } }
    var text: String { lock.withLock { parts } }
}
