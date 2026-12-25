import Foundation
import Testing
@testable import TableGlassKit

@MainActor
@Suite("Saved connections")
struct ConnectionStoreTests {
    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("tableglass-tests-\(UUID().uuidString)")
            .appendingPathComponent("connections.json")
    }

    private func connection(_ name: String, _ driver: Driver = .postgres, tag: String = "") -> SavedConnection {
        var c = SavedConnection(driver: driver)
        c.name = name
        c.host = "127.0.0.1"
        c.tag = tag
        return c
    }

    @Test("A new install has an empty list and the five default tags")
    func empty() {
        let store = ConnectionStore(fileURL: temporaryFile())
        #expect(store.items.isEmpty)
        #expect(store.rows().isEmpty)
        #expect(store.loadError == nil)
        #expect(store.tags.map(\.name) == ["local", "testing", "development", "staging", "production"])
    }

    @Test("What is saved is there after a restart, and only the user can read the file")
    func persists() throws {
        let file = temporaryFile()
        let store = ConnectionStore(fileURL: file)
        var c = connection("Shop")
        c.ssh.isEnabled = true
        c.ssh.host = "bastion"
        c.options = [SavedConnection.Option.loadSystemSchemas]
        c.look = ConnectionLook(lightStyle: "latte", darkStyle: "nord", opacity: 0.8, blur: 20)
        let group = try store.addGroup(name: "Work", icon: "briefcase")
        try store.add(c, to: group.id)
        try store.add(connection("Local", .sqlite))

        let again = ConnectionStore(fileURL: file)
        #expect(again.items == store.items)
        #expect(again.connection(c.id) == c)
        #expect(again.group(group.id)?.icon == "briefcase")
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
    }

    @Test("A file that cannot be read is reported and never overwritten")
    func unreadable() throws {
        let file = temporaryFile()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ this is not json".utf8).write(to: file)

        let store = ConnectionStore(fileURL: file)
        #expect(store.loadError != nil)
        #expect(store.items.isEmpty)

        // A change is refused out loud, and leaves the file and the list as they were.
        #expect(throws: ConnectionStore.Unreadable.self) { try store.add(connection("Shop")) }
        #expect(store.items.isEmpty)
        #expect(try String(contentsOf: file, encoding: .utf8) == "{ this is not json")

        try store.reset()
        #expect(store.loadError == nil)
        #expect(store.items.isEmpty)
        let folder = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        #expect(folder.contains { $0.hasPrefix("connections-unreadable-") })
        try store.add(connection("Shop"))
        #expect(ConnectionStore(fileURL: file).allConnections.map(\.name) == ["Shop"])
    }

    @Test("A file from an older build without newer fields still loads")
    func olderFile() throws {
        let file = temporaryFile()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let id = UUID()
        let json = """
        {"version":1,"items":[{"connection":{"_0":{"id":"\(id.uuidString)","driver":"mysql","name":"Old"}}}],"tags":[]}
        """
        try Data(json.utf8).write(to: file)
        let store = ConnectionStore(fileURL: file)
        #expect(store.loadError == nil)
        #expect(store.connection(id)?.name == "Old")
        #expect(store.connection(id)?.passwordMode == .keychain)
        #expect(store.tags.count == 5)
    }

    @Test("Edit, duplicate and delete a connection")
    func editDuplicateDelete() throws {
        let store = ConnectionStore(fileURL: temporaryFile())
        var a = connection("A")
        try store.add(a)
        try store.add(connection("B"))

        a.host = "db.example.test"
        try store.save(a)
        #expect(store.connection(a.id)?.host == "db.example.test")
        #expect(store.items.count == 2)

        let copy = try #require(try store.duplicate(a.id))
        #expect(copy.id != a.id)
        #expect(copy.name == "A copy")
        #expect(copy.host == "db.example.test")
        #expect(store.items.map(\.name) == ["A", "A copy", "B"])

        #expect(try store.delete(a.id) == [a.id])
        #expect(store.items.map(\.name) == ["A copy", "B"])
        #expect(try store.delete(UUID()).isEmpty)
        #expect(try store.duplicate(UUID()) == nil)
    }

    @Test("Saving a connection that is not in the list adds it")
    func saveAdds() throws {
        let store = ConnectionStore(fileURL: temporaryFile())
        let group = try store.addGroup(name: "G")
        let c = connection("New")
        try store.save(c, in: group.id)
        #expect(store.parent(of: c.id) == group.id)
    }

    @Test("Groups: nest, rename, close, move and delete with everything inside")
    func groups() throws {
        let store = ConnectionStore(fileURL: temporaryFile())
        let outer = try store.addGroup(name: "Outer")
        let inner = try store.addGroup(name: "Inner", in: outer.id)
        let a = connection("A")
        let b = connection("B")
        try store.add(a, to: inner.id)
        try store.add(b)

        #expect(store.rows().map(\.depth) == [0, 1, 2, 0])
        #expect(store.rows().map(\.item.name) == ["Outer", "Inner", "A", "B"])

        try store.updateGroup(inner.id, name: "Renamed", icon: "star")
        #expect(store.group(inner.id)?.name == "Renamed")

        try store.setExpanded(outer.id, false)
        #expect(store.rows().map(\.item.name) == ["Outer", "B"])
        try store.setExpanded(outer.id, true)

        try store.move(b.id, to: inner.id)
        #expect(store.parent(of: b.id) == inner.id)
        try store.move(b.id, to: nil)
        #expect(store.parent(of: b.id) == nil)
        #expect(store.items.map(\.name) == ["Outer", "B"])

        // A group cannot go into itself or into a group inside it.
        try store.move(outer.id, to: inner.id)
        try store.move(outer.id, to: outer.id)
        #expect(store.parent(of: outer.id) == nil)
        #expect(store.parent(of: inner.id) == outer.id)

        #expect(try store.delete(outer.id) == [a.id])
        #expect(store.items.map(\.name) == ["B"])
    }

    @Test("Search shows matching connections with their groups, also closed ones")
    func search() throws {
        let store = ConnectionStore(fileURL: temporaryFile())
        let group = try store.addGroup(name: "Shop servers")
        try store.add(connection("Shop live"), to: group.id)
        try store.add(connection("Blog"), to: group.id)
        try store.add(connection("shop test"))
        let empty = try store.addGroup(name: "Shop archive")
        try store.setExpanded(group.id, false)

        #expect(store.rows(search: "SHOP").map(\.item.name) == ["Shop servers", "Shop live", "shop test"])
        #expect(store.rows(search: "  blog ").map(\.item.name) == ["Shop servers", "Blog"])
        #expect(store.rows(search: "nothing like this").isEmpty)
        #expect(store.group(empty.id) != nil)
    }

    @Test("Sort by name, driver and tag; groups first; the same result from any order")
    func sort() throws {
        let store = ConnectionStore(fileURL: temporaryFile())
        try store.add(connection("beta 10", .redis, tag: "production"))
        try store.add(connection("Alpha", .mysql))
        try store.add(connection("beta 2", .postgres, tag: "local"))
        let group = try store.addGroup(name: "Zoo")
        try store.add(connection("b", .sqlite), to: group.id)
        try store.add(connection("a", .sqlite), to: group.id)

        try store.sort(by: .name)
        #expect(store.items.map(\.name) == ["Zoo", "Alpha", "beta 2", "beta 10"])
        #expect(store.group(group.id)?.items.map(\.name) == ["a", "b"])

        try store.sort(by: .driver)
        #expect(store.items.map(\.name) == ["Zoo", "beta 2", "Alpha", "beta 10"])

        try store.sort(by: .tag)
        #expect(store.items.map(\.name) == ["Zoo", "beta 2", "beta 10", "Alpha"])
    }

    @Test("Tags: add, recolour, reset, remove; default tags stay")
    func tags() throws {
        let file = temporaryFile()
        let store = ConnectionStore(fileURL: file)
        try store.addTag(name: " demo ", color: "AABBCC")
        try store.addTag(name: "DEMO", color: "000000")
        try store.addTag(name: "", color: "000000")
        #expect(store.tags.count == 6)
        #expect(store.tagColor("demo") == "AABBCC")

        try store.setTagColor("production", color: "123456")
        #expect(ConnectionStore(fileURL: file).tagColor("production") == "123456")
        try store.resetTagColor("production")
        #expect(store.tagColor("production") == "FF3B30")

        try store.removeTag("production")
        try store.removeTag("demo")
        #expect(store.tags.map(\.name) == ["local", "testing", "development", "staging", "production"])
    }

    @Test("The title and second line of a row")
    func titles() {
        var c = SavedConnection(driver: .postgres)
        #expect(c.title == "127.0.0.1")
        c.host = "db.example.test"
        c.database = "shop"
        #expect(c.subtitle == "db.example.test : shop")
        c.ssh.isEnabled = true
        c.ssh.host = "bastion"
        #expect(c.subtitle == "bastion → db.example.test : shop")
        c.name = "  Shop  "
        #expect(c.title == "Shop")

        var file = SavedConnection(driver: .sqlite)
        #expect(file.title == "Untitled")
        file.filePath = "/tmp/a.db"
        #expect(file.title == "/tmp/a.db")
    }
}

@Suite("Password storage")
struct SecretStoreTests {
    @Test("Set, read, replace, remove, copy")
    func memory() throws {
        let store = MemorySecretStore()
        let (a, b) = (UUID(), UUID())
        #expect(try store.secret(.password, for: a) == nil)
        try store.setSecret("one", .password, for: a)
        try store.setSecret("ssh", .sshPassword, for: a)
        try store.setSecret("two", .password, for: a)
        #expect(try store.secret(.password, for: a) == "two")
        #expect(try store.secret(.password, for: b) == nil)

        try store.copyAll(from: a, to: b)
        #expect(try store.secret(.sshPassword, for: b) == "ssh")

        try store.setSecret("", .password, for: a)
        #expect(try store.secret(.password, for: a) == nil)
        try store.removeAll(for: a)
        try store.removeAll(for: b)
        #expect(store.count == 0)
    }
}

@MainActor
@Suite("Styles")
struct AppStyleTests {
    @Test("Five light and five dark styles, each with its own id")
    func counts() {
        #expect(AppStyle.light.count == 5)
        #expect(AppStyle.dark.count == 5)
        #expect(AppStyle.light.filter(\.isDark).isEmpty)
        #expect(AppStyle.dark.filter(\.isDark).count == 5)
        #expect(Set(AppStyle.all.map(\.id)).count == 10)
    }

    @Test("Every colour is a real colour and light or dark as its style says", arguments: AppStyle.all)
    func colours(style: AppStyle) {
        let all = [
            style.background, style.foreground, style.muted, style.selection, style.accent,
            style.keyword, style.string, style.number, style.function, style.error,
        ]
        #expect(all.filter(\.isValid).count == all.count)
        #expect((style.background.luminance < 0.5) == style.isDark)
    }

    @Test("Text can be read on the background", arguments: AppStyle.all)
    func contrast(style: AppStyle) {
        // 4.5 is the WCAG AA level for normal text. Solarized's own body colour is just under it.
        #expect(style.foreground.contrast(with: style.background) >= 4.4)
        #expect(style.foreground.contrast(with: style.selection) >= 3.5)
        #expect(style.accent.contrast(with: style.background) >= 3)
    }

    @Test("Hex colours")
    func hex() {
        #expect(HexColor("#ff3b30").hex == "FF3B30")
        #expect(HexColor("FFFFFF").luminance == 1)
        #expect(HexColor("000000").contrast(with: HexColor("FFFFFF")) == 21)
        #expect(HexColor("nope").isValid == false)
        #expect(HexColor(HexColor("1A1B26").nsColor).hex == "1A1B26")
    }

    @Test("A connection's own look wins over the defaults; a wrong style falls back")
    func look() throws {
        let suite = "tableglass-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: testSuite(suite)))
        defer { defaults.removePersistentDomain(forName: testSuite(suite)) }
        let store = AppearanceStore(defaults: defaults)

        #expect(store.style(for: nil, dark: true) == AppStyle.standardDark)
        #expect(store.style(for: nil, dark: false) == AppStyle.standardLight)
        #expect(store.windowAppearance(for: nil) == WindowAppearance.standard)

        let look = ConnectionLook(lightStyle: "latte", darkStyle: "nord", opacity: 0.9, blur: nil)
        #expect(store.style(for: look, dark: true) == AppStyle.nord)
        #expect(store.style(for: look, dark: false) == AppStyle.latte)
        #expect(store.windowAppearance(for: look) == WindowAppearance(opacity: 0.9, blur: 10))

        // A dark style saved as the light one, or an unknown name, is not used.
        let wrong = ConnectionLook(lightStyle: "nord", darkStyle: "no-such-style")
        #expect(store.style(for: wrong, dark: false) == AppStyle.standardLight)
        #expect(store.style(for: wrong, dark: true) == AppStyle.standardDark)

        store.darkStyle = AppStyle.dracula
        store.lightStyle = AppStyle.roseDawn
        let again = AppearanceStore(defaults: defaults)
        #expect(again.darkStyle == AppStyle.dracula)
        #expect(again.lightStyle == AppStyle.roseDawn)
    }
}
