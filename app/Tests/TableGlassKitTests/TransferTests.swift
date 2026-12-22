import Foundation
import Testing
@testable import TableGlassKit

@MainActor
@Suite("Export and import of connections, tag manager")
struct TransferTests {
    private struct Fixture {
        let store: ConnectionStore
        let secrets: MemorySecretStore
        let model: WelcomeModel
        let folder: URL
    }

    private func fixture() -> Fixture {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tableglass-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = ConnectionStore(fileURL: folder.appendingPathComponent("connections.json"))
        let secrets = MemorySecretStore()
        return Fixture(store: store, secrets: secrets, model: WelcomeModel(store: store, secrets: secrets, tester: nil), folder: folder)
    }

    /// A group "Shop" with a PostgreSQL connection (database and SSH password,
    /// custom tag) and a loose Redis connection.
    private func fill(_ f: Fixture) throws -> (group: UUID, postgres: UUID, redis: UUID) {
        try f.store.addTag(name: "customer", color: "AF52DE")
        let group = try f.store.addGroup(name: "Shop")
        var pg = SavedConnection(driver: .postgres)
        pg.name = "Orders"
        pg.host = "db.example.test"
        pg.tag = "customer"
        pg.ssh.isEnabled = true
        pg.ssh.keyPath = "~/.ssh/id_ed25519"
        try f.store.add(pg, to: group.id)
        try f.secrets.setSecret("db-secret", .password, for: pg.id)
        try f.secrets.setSecret("ssh-secret", .sshPassword, for: pg.id)
        var redis = SavedConnection(driver: .redis)
        redis.name = "Cache"
        redis.host = "cache.example.test"
        redis.tag = "local"
        try f.store.add(redis)
        try f.secrets.setSecret("redis-secret", .password, for: redis.id)
        return (group.id, pg.id, redis.id)
    }

    private func exportModel(_ f: Fixture) throws -> ExportModel {
        guard case .export(let model) = f.model.sheet else {
            Issue.record("the export window is not open")
            throw CancellationError()
        }
        return model
    }

    @Test("Export all without passwords: the file has the list and no secret; import adds copies")
    func plainRoundTrip() async throws {
        let f = fixture()
        let ids = try fill(f)
        let file = f.folder.appendingPathComponent("all.tableglassconnection")
        f.model.chooseExportFile = { _ in file }

        f.model.export(nil)
        let export = try exportModel(f)
        #expect(export.title == "Export all connections")
        #expect(export.summary == "2 connections, 1 group")
        #expect(export.suggestedName == "TableGlass connections.tableglassconnection")
        #expect(await export.save())

        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("db.example.test"))
        #expect(!text.contains("db-secret"))
        #expect(!text.contains("ssh-secret"))
        #expect(!text.contains("redis-secret"))
        // The key's path is kept; there is no key material to keep.
        #expect(text.contains("id_ed25519"))

        f.model.importFile(at: file)
        #expect(f.model.alert?.title == "Imported 2 connections, 1 group")
        #expect(f.store.allConnections.count == 4)
        #expect(Set(f.store.allConnections.map(\.id)).count == 4)
        let copy = try #require(f.store.allConnections.last { $0.name == "Orders" && $0.id != ids.postgres })
        #expect(copy.tag == "customer")
        #expect(try f.secrets.secret(.password, for: copy.id) == nil)
        // The first imported item is selected, so the user sees where it went.
        #expect(f.model.selection != nil)
        #expect(f.model.selection != ids.group)
    }

    @Test("Choices in the export window decide which passwords go into the file")
    func passwordChoices() async throws {
        let f = fixture()
        let ids = try fill(f)
        let file = f.folder.appendingPathComponent("group.tableglassconnection")
        f.model.chooseExportFile = { _ in file }

        f.model.export(ids.group)
        var export = try exportModel(f)
        #expect(export.title == "Export the group \"Shop\"")
        #expect(export.summary == "1 connection, 1 group")
        export.includeDatabasePasswords = true
        #expect(export.includesPasswords)
        #expect(await export.save())
        var contents = try ConnectionExport.decode(try Data(contentsOf: file))
        #expect(contents.secrets[ids.postgres.uuidString] == ["password": "db-secret"])
        #expect(contents.tags.map(\.name) == ["customer"])

        f.model.export(ids.postgres)
        export = try exportModel(f)
        #expect(export.title == "Export \"Orders\"")
        export.includeServerPasswords = true
        #expect(await export.save())
        contents = try ConnectionExport.decode(try Data(contentsOf: file))
        #expect(contents.secrets[ids.postgres.uuidString] == ["sshPassword": "ssh-secret"])
        #expect(contents.groupCount == 0)
    }

    @Test("A protected file shows nothing readable, asks for its password, refuses a wrong one")
    func protected() async throws {
        let f = fixture()
        _ = try fill(f)
        let file = f.folder.appendingPathComponent("protected.tableglassconnection")
        f.model.chooseExportFile = { _ in file }
        f.model.export(nil)
        let export = try exportModel(f)
        export.includeDatabasePasswords = true
        export.includeServerPasswords = true
        export.password = "file-pass"
        #expect(await export.save())

        let data = try Data(contentsOf: file)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("db.example.test"))
        #expect(!text.contains("db-secret"))
        #expect(try ConnectionExport.isProtected(data))
        #expect(throws: ConnectionExport.Failure.passwordNeeded) { try ConnectionExport.decode(data) }
        #expect(throws: ConnectionExport.Failure.wrongPassword) { try ConnectionExport.decode(data, password: "nope") }

        // Into an empty list, as on another Mac.
        let other = fixture()
        other.model.importFile(at: file)
        guard case .importFile(let ask) = other.model.sheet else {
            Issue.record("the password window is not open")
            return
        }
        ask.password = "wrong"
        #expect(!ask.importNow())
        #expect(ask.error == "The password is not right.")
        #expect(other.store.allConnections.isEmpty)
        ask.password = "file-pass"
        #expect(ask.error == nil)
        #expect(ask.importNow())
        #expect(other.model.sheet == nil)
        #expect(other.model.alert?.message.contains("Passwords from the file were stored too.") == true)
        let orders = try #require(other.store.allConnections.first { $0.name == "Orders" })
        let cache = try #require(other.store.allConnections.first { $0.name == "Cache" })
        #expect(try other.secrets.secret(.password, for: orders.id) == "db-secret")
        #expect(try other.secrets.secret(.sshPassword, for: orders.id) == "ssh-secret")
        #expect(try other.secrets.secret(.password, for: cache.id) == "redis-secret")
        // The custom tag came along with its colour.
        #expect(other.store.tagColor("customer") == "AF52DE")
    }

    @Test("A file that is not an export, a newer one, and a cancelled panel")
    func badFiles() async throws {
        let f = fixture()
        let junk = f.folder.appendingPathComponent("junk.tableglassconnection")
        try Data("hello".utf8).write(to: junk)
        f.model.importFile(at: junk)
        #expect(f.model.alert?.message == "This is not a TableGlass connection file.")

        let newer = f.folder.appendingPathComponent("newer.tableglassconnection")
        try Data(#"{"format":"tableglass-connections","version":2}"#.utf8).write(to: newer)
        f.model.importFile(at: newer)
        #expect(f.model.alert?.message == "This file was made by a newer version of TableGlass.")

        f.model.alert = nil
        f.model.importFile(at: f.folder.appendingPathComponent("missing.tableglassconnection"))
        #expect(f.model.alert != nil)

        // Cancel in the panels: nothing happens, the export window stays.
        f.model.alert = nil
        await f.model.importFromFileNow()
        #expect(f.model.alert == nil)
        f.model.export(nil)
        let export = try exportModel(f)
        #expect(await export.save() == false)
        #expect(export.error == nil)

        // A folder that does not exist: the reason is shown in the window.
        export.chooseFile = { _ in URL(fileURLWithPath: "/nonexistent-folder/x.tableglassconnection") }
        #expect(await export.save() == false)
        #expect(export.error?.hasPrefix("The file could not be written") == true)
    }

    @Test("With an unreadable list file an import is refused with the reason, and nothing is stored")
    func importIntoUnreadableList() async throws {
        let source = fixture()
        _ = try fill(source)
        let file = source.folder.appendingPathComponent("all.tableglassconnection")
        source.model.chooseExportFile = { _ in file }
        source.model.export(nil)
        let export = try exportModel(source)
        export.includeDatabasePasswords = true
        #expect(await export.save())

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tableglass-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let listFile = folder.appendingPathComponent("connections.json")
        try Data("not a list".utf8).write(to: listFile)
        let store = ConnectionStore(fileURL: listFile)
        store.load()
        #expect(store.loadError != nil)
        let secrets = MemorySecretStore()
        let model = WelcomeModel(store: store, secrets: secrets, tester: nil)

        model.importFile(at: file)
        #expect(model.alert?.title == "That did not work")
        #expect(model.alert?.message.contains("cannot be read") == true)
        #expect(store.allConnections.isEmpty)
        #expect(try String(contentsOf: listFile, encoding: .utf8) == "not a list")
        for connection in try ConnectionExport.decode(try Data(contentsOf: file)).connections {
            #expect(try secrets.secret(.password, for: connection.id) == nil)
        }
    }

    @Test("Tag manager: add, refuse empty and double names, colour, default colour, remove")
    func tagManager() throws {
        let f = fixture()
        let ids = try fill(f)
        let manager = TagManagerModel(store: f.store)
        var removed: [String] = []
        manager.onRemove = { removed.append($0) }

        #expect(!manager.add())
        #expect(manager.error == "Type a name for the tag.")
        manager.newName = "LOCAL"
        #expect(!manager.add())
        #expect(manager.error == "There is already a tag named \"LOCAL\".")
        manager.newName = "  archive "
        #expect(manager.error == nil)
        #expect(manager.add())
        #expect(manager.tags.last?.name == "archive")
        #expect(manager.newName.isEmpty)
        #expect(manager.selection == "archive")

        // A default tag: its colour changes and goes back; it cannot be removed.
        let local = try #require(manager.tags.first { $0.name == "local" })
        #expect(!manager.hasOwnColor(local))
        manager.setColor("local", "112233")
        #expect(manager.hasOwnColor(try #require(manager.tags.first { $0.name == "local" })))
        manager.resetColor("local")
        #expect(f.store.tagColor("local") == "34C759")
        manager.selection = "local"
        #expect(!manager.canRemoveSelection)
        manager.removeSelection()
        #expect(f.store.tagColor("local") != nil)

        // A custom tag in use: removing it leaves its connection with no tag.
        manager.selection = "customer"
        #expect(manager.canRemoveSelection)
        #expect(manager.useCount("customer") == 1)
        manager.removeSelection()
        #expect(removed == ["customer"])
        #expect(f.store.tagColor("customer") == nil)
        #expect(f.store.connection(ids.postgres)?.tag == "")
        #expect(f.store.connection(ids.redis)?.tag == "local")
    }

    @Test("The form's tag manager clears the form's tag when that tag is removed")
    func formTagManager() throws {
        let f = fixture()
        let ids = try fill(f)
        f.model.edit(ids.postgres)
        guard case .form(let form) = f.model.sheet else {
            Issue.record("the form is not open")
            return
        }
        form.openTagManager()
        let manager = try #require(form.tagManager)
        manager.selection = "customer"
        manager.removeSelection()
        #expect(form.draft.tag == "")
    }
}
