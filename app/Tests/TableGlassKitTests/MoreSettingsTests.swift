import Foundation
import Testing
import TableGlassCore
@testable import TableGlassKit

private func scratch() throws -> (URL, UserDefaults) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tg-more-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return (folder, UserDefaults(suiteName: testSuite("tg-more-\(UUID().uuidString)"))!)
}

@MainActor
@Suite struct MoreSettingsTests {
    @Test func aChosenFolderGetsTheFilesAndReplacesNothing() throws {
        let (base, defaults) = try scratch()
        defer { try? FileManager.default.removeItem(at: base) }
        let list = base.appendingPathComponent("connections.json")
        try Data("old".utf8).write(to: list)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("themes"), withIntermediateDirectories: true)
        defaults.set(list.path, forKey: "connections.file")
        let folders = DataFolders(defaults: defaults)
        #expect(folders.connectionsFile == list)
        #expect(folders.folder(.queries).lastPathComponent == "library")

        let new = base.appendingPathComponent("new", isDirectory: true)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try folders.choose(new, for: .connections)
        try folders.choose(new, for: .others)
        let copied = new.appendingPathComponent("connections.json")
        #expect(folders.connectionsFile == copied)
        #expect(try String(contentsOf: copied, encoding: .utf8) == "old")
        #expect(FileManager.default.fileExists(atPath: new.appendingPathComponent("themes").path))
        #expect(FileManager.default.fileExists(atPath: list.path))

        // A folder that is in use on another Mac keeps its files.
        try Data("newer".utf8).write(to: copied)
        try folders.choose(nil, for: .connections)
        #expect(folders.connectionsFile == list)
        try folders.choose(new, for: .connections)
        #expect(try String(contentsOf: copied, encoding: .utf8) == "newer")
    }

    @Test func aListOnAMissingDiskIsNotAnEmptyList() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("tg-none-\(UUID().uuidString)/connections.json")
        #expect(ConnectionStore(fileURL: missing).loadError == nil)
        let store = ConnectionStore(fileURL: missing, needsFolder: true)
        #expect(store.loadError?.contains("not available") == true)
        #expect(throws: ConnectionStore.Unreadable.self) { try store.add(SavedConnection(driver: .postgres)) }
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    @Test func remembersTheOpenWorkspacesPerWindow() throws {
        let (base, defaults) = try scratch()
        defer { try? FileManager.default.removeItem(at: base) }
        let one = UUID(), two = UUID()
        OpenWorkspaces.keep([[(one, nil), (two, "shop")], [], [(one, "other")]], in: defaults)
        let kept = OpenWorkspaces.kept(in: defaults)
        #expect(kept.count == 2)
        #expect(kept[0].map(\.0) == [one, two])
        #expect(kept[0].map(\.1) == [nil, "shop"])
        #expect(kept[1].map(\.1) == ["other"])
        OpenWorkspaces.keep([], in: defaults)
        #expect(OpenWorkspaces.kept(in: defaults).isEmpty)
    }

    @Test func theLogIsWrittenOnlyWhenOn() async throws {
        let (base, defaults) = try scratch()
        defer { try? FileManager.default.removeItem(at: base) }
        let log = SetupLog(file: base.appendingPathComponent("logs/setup.log"), defaults: defaults)
        var connection = SavedConnection(driver: .postgres)
        connection.name = "Shop"
        connection.bootstrapScript = "echo ready\necho careful >&2"
        try await CoreConnector.runBootstrapScript(connection, log: log)
        #expect(!log.exists)
        log.isOn = true
        try await CoreConnector.runBootstrapScript(connection, log: log)
        let text = try String(contentsOf: log.file, encoding: .utf8)
        #expect(text.contains("[Shop] Bash script: started (2 lines)"))
        #expect(text.contains("status 0"))
        #expect(text.contains("    output: ready"))
        #expect(text.contains("    errors: careful"))
        let rights = try FileManager.default.attributesOfItem(atPath: log.file.path)[.posixPermissions] as? Int
        #expect(rights == 0o600)
    }

    @Test func aLongLogLosesItsOldHalf() throws {
        let (base, defaults) = try scratch()
        defer { try? FileManager.default.removeItem(at: base) }
        let log = SetupLog(file: base.appendingPathComponent("setup.log"), defaults: defaults)
        log.isOn = true
        try Data((String(repeating: "a line of text\n", count: 150_000)).utf8).write(to: log.file)
        log.write("Shop", "the newest")
        let text = try String(contentsOf: log.file, encoding: .utf8)
        #expect(text.utf8.count < SetupLog.largest)
        #expect(text.hasPrefix("a line of text\n"))
        #expect(text.hasSuffix("the newest\n"))
    }

    @Test func theEncodingsStandForNamesOfTheServer() {
        #expect(EncodingList.name(of: "utf8mb4 - UTF8 Full Unicode", for: .mysql) == nil)
        #expect(EncodingList.name(of: "latin1 - ISO Latin 1", for: .mysql) == "latin1")
        #expect(EncodingList.name(of: "Default", for: .postgres) == nil)
        #expect(EncodingList.name(of: "WIN1251 - Cyrillic", for: .postgres) == "WIN1251")
        // Every one can be read, but for the one no library here knows.
        for driver in [Driver.mysql, .postgres] {
            let unreadable = EncodingList.groups(for: driver).joined().filter { !EncodingList.isReadable($0, for: driver) }
            #expect(unreadable == (driver == .postgres ? ["EUC_TW - Traditional Chinese, Taiwanese"] : []))
        }
    }

    @Test func theChosenEncodingStaysOverAReconnect() async throws {
        let backend = EncodingBackend()
        let model = WorkspaceModel(connection: SavedConnection(driver: .mysql), connector: EncodingConnector(backend: backend))
        await model.connect()
        #expect(model.viewsEncodings)
        await model.view(using: "latin1")
        #expect(model.viewEncoding == "latin1")
        await model.connect()
        #expect(backend.asked == ["latin1", "latin1"])
        await model.view(using: nil)
        #expect(backend.asked == ["latin1", "latin1", nil])
    }

    @Test func acknowledgementsHaveATextForEach() throws {
        let json = #"{"libraries":[{"name":"a","version":"1.0","licence":"MIT","url":"https://a","text":0},{"name":"b","version":"2","licence":"MIT","url":"","text":1}],"texts":["Copyright A",""]}"#
        let list = try JSONDecoder().decode(Acknowledgements.self, from: Data(json.utf8))
        #expect(list.text(of: list.libraries[0]) == "Copyright A")
        #expect(list.text(of: list.libraries[1]).contains("MIT"))
    }
}

private final class EncodingBackend: WorkspaceBackend, EncodingViewing, @unchecked Sendable {
    var asked: [String?] = []
    var browser: TableBrowsing? { nil }
    var runner: QueryRunning? { nil }
    var statementLog: StatementLog? { nil }
    func serverVersion() async throws -> String { "" }
    func loadItems() async throws -> [SidebarSection] { [] }
    func disconnect() async {}
    func cipher() async -> String { "" }
    func viewUsing(encoding: String?) async throws { asked.append(encoding) }
}

private struct EncodingConnector: WorkspaceConnector {
    let backend: EncodingBackend
    func open(_ connection: SavedConnection) async throws -> WorkspaceBackend { backend }
}
