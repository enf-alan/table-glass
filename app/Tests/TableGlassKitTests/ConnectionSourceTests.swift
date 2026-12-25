import Foundation
import Testing
@testable import TableGlassKit

@MainActor
@Suite(.serialized) final class ConnectionSourceTests {
    let base: URL
    let team: URL
    let defaults: UserDefaults

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("tg-src-\(UUID().uuidString)").resolvingSymlinksInPath()
        team = base.appendingPathComponent("Team")
        try FileManager.default.createDirectory(at: team, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: testSuite("tg-src-\(UUID().uuidString)"))!
    }

    deinit {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: team.path)
        try? FileManager.default.removeItem(at: base)
    }

    private func store(_ name: String = "mine") -> ConnectionStore {
        ConnectionStore(fileURL: base.appendingPathComponent("\(name)/connections.json"), sourceDefaults: name == "mine" ? defaults : nil)
    }

    private func connection(_ name: String, tag: String = "") -> SavedConnection {
        var made = SavedConnection(driver: .postgres)
        made.name = name
        made.tag = tag
        return made
    }

    @Test func aSourceIsShownLikeAGroupAndKept() throws {
        let mine = store()
        try mine.add(connection("local one"))
        try mine.addSource(team)
        let source = try #require(mine.sources.first)
        #expect(source.state == .ready)
        try mine.add(connection("shared one"), to: source.id)
        let group = try mine.addGroup(name: "Shop", in: source.id)
        try mine.add(connection("shop db"), to: group.id)
        #expect(mine.rows().map(\.item.name) == ["local one", "Team", "shared one", "Shop", "shop db"])
        #expect(mine.rows().map(\.depth) == [0, 0, 1, 1, 2])
        #expect(mine.rows().map(\.isSource) == [false, true, false, false, false])
        #expect(mine.allConnections.count == 3)
        #expect(mine.rows(search: "shop").map(\.item.name) == ["Team", "Shop", "shop db"])
        #expect(throws: (any Error).self) { try mine.addSource(team) }
        #expect(throws: (any Error).self) { try mine.addSource(base.appendingPathComponent("mine")) }

        // The next start, and closed groups stay a matter of this Mac.
        try mine.setExpanded(source.id, false)
        let again = store()
        #expect(again.rows().map(\.item.name) == ["local one", "Team"])
        try again.setExpanded(source.id, true)
        try again.setExpanded(group.id, false)
        #expect(again.rows().count == 4)
        again.reloadSources()
        #expect(again.rows().count == 4)
        #expect(ConnectionStore(fileURL: team.appendingPathComponent("connections.json")).rows().count == 3)
        again.removeSource(source.id)
        #expect(store().sources.isEmpty)
        #expect(FileManager.default.fileExists(atPath: team.appendingPathComponent("connections.json").path))
    }

    @Test func changesOfOthersAreKept() throws {
        let mine = store(), theirs = store("theirs")
        try mine.addSource(team)
        try theirs.addSource(team)
        let id = try #require(mine.sources.first).id
        #expect(theirs.sources.first?.id == id)
        let one = connection("one")
        try mine.add(one, to: id)
        // The other Mac has not read the file since.
        try theirs.add(connection("two"), to: id)
        #expect(theirs.allConnections.map(\.name) == ["one", "two"])
        try mine.add(connection("three"), to: id)
        #expect(mine.allConnections.map(\.name) == ["one", "two", "three"])
        #expect(try mine.delete(one.id) == [one.id])
        theirs.reloadSources()
        #expect(theirs.allConnections.map(\.name) == ["two", "three"])
    }

    @Test func movingKeepsTheConnectionAndItsTag() throws {
        let mine = store()
        try mine.addTag(name: "shop", color: "112233")
        let one = connection("one", tag: "shop")
        try mine.add(one)
        try mine.addSource(team)
        let source = try #require(mine.sources.first)
        try mine.move(one.id, to: source.id)
        #expect(mine.items.isEmpty)
        #expect(source.store.connection(one.id) == one)
        #expect(source.store.tagColor("shop") == "112233")
        #expect(mine.parent(of: one.id) == source.id)
        try mine.move(one.id, to: nil)
        #expect(mine.connection(one.id) == one)
        #expect(source.store.items.isEmpty)
        #expect(mine.items.count == 1)
    }

    @Test func aCopyOfMyListGetsItsOwnIDs() throws {
        let mine = store()
        let one = connection("one")
        try mine.add(one)
        try FileManager.default.copyItem(at: mine.fileURL, to: team.appendingPathComponent("connections.json"))
        try mine.addSource(team)
        let source = try #require(mine.sources.first)
        let shared = try #require(source.store.allConnections.first)
        #expect(shared.id != one.id)
        #expect(Set(mine.rows().map(\.id)).count == 3)
        // The same id at the next start, and a change goes to the right one, under the id others know.
        #expect(store().sources.first?.store.allConnections.first?.id == shared.id)
        var changed = shared
        changed.name = "shared"
        try mine.save(changed)
        #expect(mine.connection(one.id)?.name == "one")
        let file = ConnectionStore(fileURL: team.appendingPathComponent("connections.json"))
        #expect(file.connection(one.id)?.name == "shared")
    }

    @Test func readOnlyAndMissingFolders() throws {
        let mine = store()
        try mine.addSource(team)
        let source = try #require(mine.sources.first)
        let one = connection("one")
        try mine.add(one, to: source.id)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: team.path)
        #expect(source.state == .readOnly)
        // Saving it unchanged is fine: the form then saves the password.
        try mine.save(one)
        var changed = one
        changed.name = "other"
        #expect(throws: (any Error).self) { try mine.save(changed) }
        #expect(throws: (any Error).self) { try mine.move(one.id, to: nil) }
        #expect(mine.items.isEmpty)
        #expect(mine.connection(one.id) == one)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: team.path)
        try FileManager.default.removeItem(at: team)
        mine.reloadSources()
        guard case .unavailable = source.state else { Issue.record("still there"); return }
        #expect(throws: (any Error).self) { try mine.add(connection("two"), to: source.id) }
        #expect(!FileManager.default.fileExists(atPath: team.path))
        #expect(mine.rows().count == 1)
    }

    @Test func aChangedServerIsNoticed() {
        let targets = KnownTargets(defaults: defaults)
        var one = connection("one")
        one.host = "db.example.com"
        #expect(targets.changed(one) == nil)
        targets.remember(one)
        one.name = "renamed"
        one.database = "other"
        #expect(targets.changed(one) == nil)
        one.host = "elsewhere.example.com"
        #expect(targets.changed(one)?.hasPrefix("db.example.com") == true)
        var mongo = SavedConnection(driver: .mongodb)
        mongo.url = "mongodb://me@one:27017,two:27017/shop?x=1"
        #expect(KnownTargets.target(of: mongo) == "one:27017,two:27017")
    }
}
