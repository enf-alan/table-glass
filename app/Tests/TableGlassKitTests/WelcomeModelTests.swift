import Foundation
import Testing
@testable import TableGlassKit

private struct FakeTester: ConnectionTester {
    var result: Result<String, TestFailure>

    struct TestFailure: Error, LocalizedError {
        var errorDescription: String? { "password authentication failed for user \"tableglass\"" }
    }

    func test(_ connection: SavedConnection, password: String, sshPassword: String) async throws -> String {
        try result.get()
    }
}

@MainActor
@Suite("Welcome window")
struct WelcomeModelTests {
    private struct Fixture {
        let store: ConnectionStore
        let secrets: MemorySecretStore
        let model: WelcomeModel
    }

    private func fixture(tester: ConnectionTester? = nil) -> Fixture {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("tableglass-tests-\(UUID().uuidString)/connections.json")
        let store = ConnectionStore(fileURL: file)
        let secrets = MemorySecretStore()
        return Fixture(store: store, secrets: secrets, model: WelcomeModel(store: store, secrets: secrets, tester: tester))
    }

    private func form(_ model: WelcomeModel) throws -> ConnectionFormModel {
        guard case .form(let form) = model.sheet else {
            Issue.record("the connection form is not open")
            throw CancellationError()
        }
        return form
    }

    @Test("Open All on a group: also the groups inside it, in order; failures are named, a cancelled one is not")
    func openAll() async throws {
        let f = fixture()
        let outer = try f.store.addGroup(name: "Project"), inner = try f.store.addGroup(name: "Inner", in: outer.id), empty = try f.store.addGroup(name: "Empty")
        for (name, group) in [("One", outer.id), ("Two", inner.id), ("Three", outer.id)] {
            var connection = SavedConnection(driver: .postgres)
            connection.name = name
            try f.store.add(connection, to: group)
        }
        var opened: [[String]] = [], reasons = ["", "", ""]
        f.model.connectTogether = { connections in
            opened.append(connections.map(\.name))
            #expect(f.model.connectingID == outer.id)
            return zip(connections, reasons).filter { $0.1 != "ok" }.map { OpenFailure(connection: $0.0, reason: $0.1) }
        }
        await f.model.openAllNow(outer.id)
        #expect(opened == [["Two", "One", "Three"]] && f.model.alert == nil && f.model.connectingID == nil)
        reasons = ["ok", "refused", "ok"]
        await f.model.openAllNow(outer.id)
        #expect(f.model.alert?.title.contains("One") == true && f.model.alert?.message == "refused")
        reasons = ["down", "refused", "ok"]
        await f.model.openAllNow(outer.id)
        #expect(f.model.alert?.message.contains("Two: down") == true && f.model.alert?.message.contains("One: refused") == true)
        await f.model.openAllNow(empty.id)
        #expect(opened.count == 3)
    }

    @Test("New connection: chooser, form, save; the password goes to the password store, not the file")
    func create() throws {
        let f = fixture()
        f.model.newConnection()
        guard case .driverChooser(let chooser) = f.model.sheet else {
            Issue.record("the driver chooser is not open")
            return
        }
        chooser.search = "maria"
        #expect(chooser.drivers == [.mariadb])
        #expect(chooser.chosen == .mariadb)
        chooser.create()

        let form = try form(f.model)
        #expect(form.isNew)
        #expect(form.draft.driver == .mariadb)
        form.draft.name = "  Shop  "
        form.draft.host = "127.0.0.1"
        form.draft.port = "33062"
        form.password = "tableglass-test"
        f.model.saveForm(form)

        #expect(f.model.sheet == nil)
        #expect(f.store.allConnections.map(\.name) == ["Shop"])
        #expect(f.model.selection == form.draft.id)
        #expect(try f.secrets.secret(.password, for: form.draft.id) == "tableglass-test")
        let file = try String(contentsOf: f.store.fileURL, encoding: .utf8)
        #expect(!file.contains("tableglass-test"))
    }

    @Test("The chooser with a search that matches nothing creates nothing")
    func chooserNoMatch() {
        let chooser = DriverChooserModel()
        var created: [Driver] = []
        chooser.onCreate = { created.append($0) }
        chooser.search = "oracle"
        #expect(chooser.drivers.isEmpty)
        #expect(chooser.chosen == nil)
        chooser.create()
        #expect(created.isEmpty)
        chooser.search = ""
        chooser.selection = .redis
        chooser.create()
        #expect(created == [.redis])
    }

    @Test("A form with a problem says what is wrong and does not save", arguments: [
        (Driver.sqlite, "", "Choose the database file."),
        (.mongodb, "", "Type the connection URL, for example mongodb://localhost:27017/admin."),
        (.mongodb, "localhost:27017", "A MongoDB URL starts with mongodb:// or mongodb+srv://."),
        (.postgres, "abc", "Port must be a number from 1 to 65535."),
        (.postgres, "0", "Port must be a number from 1 to 65535."),
        (.mysql, "70000", "Port must be a number from 1 to 65535."),
    ])
    func problems(driver: Driver, value: String, expected: String) {
        let f = fixture()
        var c = SavedConnection(driver: driver)
        switch driver {
        case .sqlite: c.filePath = value
        case .mongodb: c.url = value
        default: c.port = value
        }
        let form = ConnectionFormModel(connection: c, isNew: true, store: f.store, secrets: f.secrets)
        #expect(form.save() == false)
        #expect(form.message == .failure(expected))
        #expect(f.store.items.isEmpty)
    }

    @Test("SSH, socket and password command each need their own field")
    func moreProblems() {
        let f = fixture()
        var c = SavedConnection(driver: .mysql)
        c.ssh.isEnabled = true
        var form = ConnectionFormModel(connection: c, isNew: true, store: f.store, secrets: f.secrets)
        #expect(form.problem() == "Type the SSH server.")
        form.draft.ssh.host = "bastion"
        form.draft.ssh.port = "x"
        #expect(form.problem() == "SSH port must be a number from 1 to 65535.")
        form.draft.ssh.port = ""
        #expect(form.problem() == nil)

        c = SavedConnection(driver: .redis)
        c.usesSocket = true
        c.port = "not used"
        form = ConnectionFormModel(connection: c, isNew: true, store: f.store, secrets: f.secrets)
        #expect(form.problem() == "Type the path of the socket file.")
        form.draft.host = "/tmp/redis.sock"
        #expect(form.problem() == nil)

        c = SavedConnection(driver: .postgres)
        c.passwordMode = .commandLine
        form = ConnectionFormModel(connection: c, isNew: true, store: f.store, secrets: f.secrets)
        #expect(form.problem() == "Type the command that prints the password.")
    }

    @Test("A password is kept only in the mode that stores it")
    func passwordModes() throws {
        let f = fixture()
        var c = SavedConnection(driver: .postgres)
        c.ssh.isEnabled = true
        c.ssh.host = "bastion"
        let form = ConnectionFormModel(connection: c, isNew: true, store: f.store, secrets: f.secrets)
        form.password = "db"
        form.sshPassword = "ssh"
        #expect(form.save())
        #expect(try f.secrets.secret(.password, for: c.id) == "db")
        #expect(try f.secrets.secret(.sshPassword, for: c.id) == "ssh")

        // Edit: the stored passwords are shown again, then switched off.
        let edit = ConnectionFormModel(connection: form.draft, isNew: false, store: f.store, secrets: f.secrets)
        #expect(edit.password == "db")
        #expect(edit.sshPassword == "ssh")
        edit.draft.passwordMode = .askEveryTime
        edit.draft.ssh.isEnabled = false
        #expect(edit.save())
        #expect(f.secrets.count == 0)
        #expect(f.store.items.count == 1)
    }

    @Test("The password inside a MongoDB URL is kept in the password store, not in the file")
    func mongoPassword() throws {
        let f = fixture()
        var c = SavedConnection(driver: .mongodb)
        c.url = "mongodb://tableglass:p%40ss-word@127.0.0.1:27018/tableglass?authSource=admin"
        let form = ConnectionFormModel(connection: c, isNew: true, store: f.store, secrets: f.secrets)
        #expect(form.save())
        #expect(f.store.connection(c.id)?.url == "mongodb://tableglass@127.0.0.1:27018/tableglass?authSource=admin")
        #expect(try f.secrets.secret(.password, for: c.id) == "p@ss-word")
        #expect(try String(contentsOf: f.store.fileURL, encoding: .utf8).contains("ss-word") == false)

        // Editing shows the whole URL again; saving unchanged keeps everything.
        let saved = try #require(f.store.connection(c.id))
        let edit = ConnectionFormModel(connection: saved, isNew: false, store: f.store, secrets: f.secrets)
        #expect(edit.draft.url == c.url)
        #expect(edit.save())
        #expect(try f.secrets.secret(.password, for: c.id) == "p@ss-word")

        // A URL without a password removes the stored one.
        edit.draft.url = "mongodb://127.0.0.1:27018/tableglass"
        #expect(edit.save())
        #expect(f.secrets.count == 0)
        #expect(ConnectionURL.splitPassword("mongodb://h/db").password == nil)
        #expect(ConnectionURL.insertPassword("x", into: "mongodb://h/db") == "mongodb://h/db")
    }

    @Test("Test button: success, failure, and no test with a broken form")
    func testButton() async {
        let f = fixture()
        var c = SavedConnection(driver: .postgres)
        c.host = "127.0.0.1"

        var form = ConnectionFormModel(
            connection: c, isNew: true, store: f.store, secrets: f.secrets, tester: FakeTester(result: .success("PostgreSQL 18.1"))
        )
        await form.test()
        #expect(form.message == .success("Connection is OK · PostgreSQL 18.1"))
        #expect(f.store.items.isEmpty)

        form = ConnectionFormModel(
            connection: c, isNew: true, store: f.store, secrets: f.secrets, tester: FakeTester(result: .failure(.init()))
        )
        await form.test()
        #expect(form.message == .failure("password authentication failed for user \"tableglass\""))

        form.draft.port = "nope"
        await form.test()
        #expect(form.message == .failure("Port must be a number from 1 to 65535."))

        form = ConnectionFormModel(connection: c, isNew: true, store: f.store, secrets: f.secrets)
        await form.test()
        #expect(form.message == .failure("This build cannot open connections yet."))
    }

    @Test("Connect from the form saves and opens; double-click opens; a group opens and closes")
    func connect() async throws {
        let f = fixture()
        var opened: [String] = []
        f.model.connect = { opened.append($0.title); return nil }

        f.model.newConnection()
        if case .driverChooser(let chooser) = f.model.sheet {
            chooser.selection = .sqlite
            chooser.create()
        }
        let form = try form(f.model)
        await f.model.connectFormNow(form)
        #expect(opened.isEmpty)
        #expect(f.model.sheet != nil)

        form.draft.filePath = "/tmp/shop.sqlite"
        await f.model.connectFormNow(form)
        #expect(opened == ["/tmp/shop.sqlite"])
        #expect(f.model.sheet == nil)

        await f.model.openConnectionNow(form.draft.id)
        #expect(opened.count == 2)

        let group = try f.store.addGroup(name: "G")
        f.model.open(group.id)
        #expect(f.store.group(group.id)?.isExpanded == false)
        #expect(opened.count == 2)

        // A connection that fails: the list shows why, the form stays open with the reason.
        f.model.connect = { _ in "The server refused the password." }
        await f.model.openConnectionNow(form.draft.id)
        #expect(f.model.alert?.message == "The server refused the password.")
        f.model.alert = nil
        f.model.edit(form.draft.id)
        let again = try self.form(f.model)
        await f.model.connectFormNow(again)
        #expect(again.message == .failure("The server refused the password."))
        #expect(f.model.sheet != nil)
    }

    @Test("Edit opens the form for a connection and the group editor for a group")
    func edit() throws {
        let f = fixture()
        var c = SavedConnection(driver: .redis)
        c.name = "Cache"
        try f.store.add(c)
        let group = try f.store.addGroup(name: "Old", icon: "")

        f.model.edit(c.id)
        let form = try form(f.model)
        #expect(form.isNew == false)
        form.draft.name = "Cache 2"
        f.model.saveForm(form)
        #expect(f.store.connection(c.id)?.name == "Cache 2")
        #expect(f.store.items.count == 2)

        f.model.edit(group.id)
        guard case .group(let editor) = f.model.sheet else {
            Issue.record("the group editor is not open")
            return
        }
        #expect(editor.isNew == false)
        editor.name = "   "
        #expect(editor.save() == false)
        editor.name = " New name "
        editor.icon = "star"
        #expect(editor.save())
        #expect(f.store.group(group.id)?.name == "New name")
        #expect(f.store.group(group.id)?.icon == "star")
    }

    @Test("A new group goes into the selected group, or next to the selected connection")
    func newGroupPlace() throws {
        let f = fixture()
        let outer = try f.store.addGroup(name: "Outer")
        let c = SavedConnection(driver: .postgres)
        try f.store.add(c, to: outer.id)

        f.model.selection = c.id
        #expect(f.model.targetGroup == outer.id)
        f.model.newGroup()
        if case .group(let editor) = f.model.sheet {
            editor.name = "Inner"
            editor.save()
        }
        let inner = try #require(f.store.group(outer.id)?.items.last)
        #expect(inner.name == "Inner")
        #expect(f.model.selection == inner.id)

        f.model.selection = nil
        #expect(f.model.targetGroup == nil)
    }

    @Test("Duplicate copies the passwords too")
    func duplicate() throws {
        let f = fixture()
        var c = SavedConnection(driver: .mysql)
        c.name = "Shop"
        try f.store.add(c)
        try f.secrets.setSecret("pw", .password, for: c.id)

        f.model.duplicate(c.id)
        let copy = try #require(f.store.allConnections.last)
        #expect(copy.name == "Shop copy")
        #expect(f.model.selection == copy.id)
        #expect(try f.secrets.secret(.password, for: copy.id) == "pw")
    }

    @Test("Delete asks first; cancel keeps everything; confirm removes passwords too")
    func delete() throws {
        let f = fixture()
        let group = try f.store.addGroup(name: "Work")
        var a = SavedConnection(driver: .mysql)
        a.name = "A"
        let b = SavedConnection(driver: .postgres)
        try f.store.add(a, to: group.id)
        try f.store.add(b, to: group.id)
        try f.secrets.setSecret("pw", .password, for: a.id)
        f.model.selection = group.id

        f.model.requestDelete(a.id)
        var alert = try #require(f.model.alert)
        #expect(alert.title == "Delete the connection \"A\"?")
        #expect(alert.confirmLabel == "Delete")
        #expect(alert.isDestructive)
        f.model.alert = nil
        #expect(f.store.allConnections.count == 2)

        f.model.requestDelete(group.id)
        alert = try #require(f.model.alert)
        #expect(alert.title == "Delete the group \"Work\"?")
        #expect(alert.message.hasPrefix("The 2 connections inside it are deleted too"))
        alert.confirm()
        #expect(f.store.items.isEmpty)
        #expect(f.secrets.count == 0)
        #expect(f.model.selection == nil)

        f.model.alert = nil
        f.model.requestDelete(UUID())
        #expect(f.model.alert == nil)
    }

    @Test("Copy as URL includes the passwords, and asks first in a safe mode")
    func copyAsURL() throws {
        let f = fixture()
        var copied: [String] = []
        f.model.copy = { copied.append($0) }
        var c = SavedConnection(driver: .postgres)
        c.name = "Shop"
        c.host = "127.0.0.1"
        c.port = "54320"
        c.user = "tableglass"
        c.database = "tableglass"
        try f.store.add(c)
        try f.secrets.setSecret("tableglass-test", .password, for: c.id)

        f.model.copyAsURL(c.id)
        #expect(copied.count == 1)
        #expect(copied[0].hasPrefix("postgresql://tableglass:tableglass-test@127.0.0.1:54320/tableglass?"))
        let back = try ConnectionURL.parse(copied[0])
        #expect(back.connection.name == "Shop")
        #expect(back.password == "tableglass-test")

        c.safeMode = .safe1
        try f.store.save(c)
        f.model.copyAsURL(c.id)
        #expect(copied.count == 1)
        let alert = try #require(f.model.alert)
        #expect(alert.message.contains("Safe Mode 1"))
        #expect(alert.isDestructive == false)
        alert.confirm()
        #expect(copied.count == 2)
    }

    @Test("Import from URL: a wrong URL says why; a right one opens the form filled in")
    func importURL() throws {
        let f = fixture()
        f.model.importFromURL()
        guard case .importURL(let importer) = f.model.sheet else {
            Issue.record("the import window is not open")
            return
        }
        #expect(importer.importURL() == false)
        #expect(importer.error == "Type or paste a connection URL.")
        importer.text = "oracle://host"
        #expect(importer.error == nil)
        #expect(importer.importURL() == false)
        #expect(importer.error?.contains("not a database type TableGlass knows") == true)

        importer.text = "mysql+ssh://ops:sshpw@bastion/tableglass:tableglass-test@127.0.0.1:33061/tableglass?name=Imported&env=testing"
        #expect(importer.importURL())
        let form = try form(f.model)
        #expect(form.isNew)
        #expect(form.draft.name == "Imported")
        #expect(form.draft.tag == "testing")
        #expect(form.password == "tableglass-test")
        #expect(form.sshPassword == "sshpw")
        #expect(f.store.items.isEmpty)
        f.model.saveForm(form)
        #expect(f.store.allConnections.map(\.name) == ["Imported"])
        #expect(try f.secrets.secret(.sshPassword, for: form.draft.id) == "sshpw")
    }

    @Test("Search narrows the rows; sort and move go through to the list")
    func searchSortMove() throws {
        let f = fixture()
        var b = SavedConnection(driver: .mysql)
        b.name = "Beta"
        var a = SavedConnection(driver: .postgres)
        a.name = "Alpha"
        try f.store.add(b)
        try f.store.add(a)
        let group = try f.store.addGroup(name: "G")

        #expect(f.model.isSearching == false)
        f.model.search = " alp "
        #expect(f.model.isSearching)
        #expect(f.model.rows.map(\.item.name) == ["Alpha"])
        f.model.search = ""

        f.model.sort(by: .name)
        #expect(f.store.items.map(\.name) == ["G", "Alpha", "Beta"])
        f.model.move(a.id, to: group.id)
        #expect(f.store.parent(of: a.id) == group.id)
        f.model.move(a.id, to: nil)
        #expect(f.store.parent(of: a.id) == nil)
    }

    @Test("An unreadable list: retry reads again, reset asks first")
    func unreadable() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("tableglass-tests-\(UUID().uuidString)/connections.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: file)
        let store = ConnectionStore(fileURL: file)
        let model = WelcomeModel(store: store, secrets: MemorySecretStore())
        #expect(store.loadError != nil)

        try Data(#"{"version":1,"items":[],"tags":[]}"#.utf8).write(to: file)
        model.retryLoad()
        #expect(store.loadError == nil)

        try Data("broken again".utf8).write(to: file)
        model.retryLoad()
        #expect(store.loadError != nil)
        model.requestReset()
        let alert = try #require(model.alert)
        #expect(alert.confirmLabel == "Reset")
        alert.confirm()
        #expect(store.loadError == nil)
        #expect(store.items.isEmpty)
    }
}
