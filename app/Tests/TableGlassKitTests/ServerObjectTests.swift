import Foundation
import Testing
@testable import TableGlassKit

private final class ObjectBackend: WorkspaceBackend, ItemManaging, ObjectEditing, @unchecked Sendable {
    var type: TypeFields = {
        var fields = TypeFields()
        fields.name = "mood"
        fields.entries = [.init(name: "sad", original: "sad"), .init(name: "happy", original: "happy")]
        return fields
    }()
    var names = ["mood"]
    var saves: [(from: ObjectFields?, to: ObjectFields)] = []
    var failure: String?
    var applied: [ItemOperationRequest] = []

    func serverVersion() async throws -> String { "Fake 1.0" }
    func loadItems() async throws -> [SidebarSection] {
        SidebarLayout.sections(
            [
                SidebarItem(name: "twice", kind: .function, group: "Functions", arguments: "a integer"),
                SidebarItem(name: "twice", kind: .function, group: "Functions", arguments: "a text"),
                SidebarItem(name: "once", kind: .function, group: "Functions", arguments: ""),
                SidebarItem(name: "orders", kind: .table, group: "Tables"),
                SidebarItem(name: "customers", kind: .table, group: "Tables"),
                SidebarItem(name: "mood", kind: .table, group: "Tables"),
                SidebarItem(name: "ids", kind: .sequence, group: "Sequences"),
            ] + names.map { SidebarItem(name: $0, kind: .type, group: "Types") }
        )
    }
    func disconnect() async {}

    var objectGroups: [String] { ["Sequences", "Types"] }
    func loadObject(_ item: SidebarItem) async throws -> ObjectFields {
        if let failure { throw ConnectionFailure(failure) }
        return .type(type)
    }
    func previewObject(schema: String?, from: ObjectFields?, to: ObjectFields) throws -> [String] { ["SAVE \(to.name);"] }
    func saveObject(schema: String?, from: ObjectFields?, to: ObjectFields) async throws {
        if let failure { throw ConnectionFailure(failure) }
        saves.append((from, to))
        if case .type(let fields) = to {
            type = fields
            type.entries = fields.entries.map { .init(name: $0.name, detail: $0.detail, original: $0.name) }
            names = [fields.name]
        }
    }

    func previewItemOperations(_ operations: [ItemOperationRequest]) throws -> [String] { operations.map { "\($0.item.name);" } }
    func applyItemOperations(_ operations: [ItemOperationRequest]) async throws { applied += operations }
    var itemOptions: ItemOptions { ItemOptions() }
    func quotedName(of item: SidebarItem) -> String { "\"\(item.name)\"" }
}

private struct ObjectConnector: WorkspaceConnector {
    let backend: ObjectBackend
    func open(_ connection: SavedConnection) async throws -> WorkspaceBackend { backend }
}

@MainActor
@Suite("Sequences, types and several items at once")
struct ServerObjectTests {
    private func connected() async -> (WorkspaceModel, ObjectBackend) {
        let backend = ObjectBackend()
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: ObjectConnector(backend: backend))
        await model.connect()
        return (model, backend)
    }

    @Test("Functions, sequences, types and tables have sections; equal function names are told apart")
    func sections() async {
        let (model, _) = await connected()
        #expect(model.sections.map(\.title) == ["Functions", "Sequences", "User Defined Types", "Tables"])
        let functions = model.sections[0].items
        #expect(functions.map(\.isOverloaded) == [false, true, true])
        #expect(Set(functions.map(\.id)).count == 3)
        // A pin of a function whose name stands alone keeps its old id.
        #expect(functions[0].id == "Functions/once")
    }

    @Test("Which sections show is remembered")
    func settings() {
        let defaults = UserDefaults(suiteName: testSuite("tg-sidebar-\(UUID())"))!
        let settings = SidebarSettings(defaults: defaults)
        #expect(settings.shows("Functions") && !settings.shows("Sequences") && settings.shows("Tables"))
        settings.showsSequences = true
        settings.showsFunctions = false
        let again = SidebarSettings(defaults: defaults)
        #expect(!again.shows("Functions") && again.shows("Sequences"))
    }

    @Test("A type opens beside a table of the same name, is changed, committed and followed by its tab")
    func typeTab() async throws {
        let (model, backend) = await connected()
        let items = model.sections.flatMap(\.items)
        model.openItem(items.first { $0.name == "mood" && $0.kind == .table }!)
        model.openItem(items.first { $0.name == "mood" && $0.kind == .type }!, inNewTab: true)
        #expect(model.tabs.count == 2)
        let object = try #require(model.currentObject)
        await object.load()
        #expect(!object.hasChanges)
        object.addEntry()
        object.addEntry()
        #expect(object.type.entries.map(\.name) == ["sad", "happy", "new_value", "new_value_2"])
        #expect(model.selectedTab?.hasPendingChanges == true)
        object.deleteEntries(object.type.entries[3])
        // A value the database has stays, and the reason is given.
        object.deleteEntries(object.type.entries[0])
        #expect(object.type.entries.count == 3)
        #expect(object.problem?.contains("cannot remove") == true)
        object.type.name = "feeling"
        object.showPreview()
        #expect(object.preview == ["SAVE feeling;"])
        await object.commit()
        #expect(backend.saves.count == 1)
        #expect(model.selectedTab?.title == "feeling")
        #expect(model.selectedTab?.hasPendingChanges == false)
        #expect(model.selectedItemID == "Types/feeling")
        #expect(object.type.entries.allSatisfy { $0.original != nil })
    }

    @Test("Discard goes back; a refusal keeps what was typed")
    func refusal() async throws {
        let (model, backend) = await connected()
        model.newObject(group: "Types")
        let object = try #require(model.currentObject)
        #expect(object.canSave && !object.hasChanges)
        object.type.kind = .composite
        object.addEntry()
        backend.failure = "no right"
        await object.commit()
        #expect(object.problem == "no right" && object.isNew)
        #expect(object.type.entries.count == 1)
        #expect(object.copyText(object.type.entries[0], as: .csvWithHeader) == "attribute,type\nnew_attribute,text")
        object.discard()
        #expect(object.type.kind == .enumeration && !object.hasChanges)
    }

    @Test("Several selected items are deleted or emptied in one window")
    func several() async {
        let (model, backend) = await connected()
        let items = model.sections.flatMap(\.items)
        let orders = items.first { $0.name == "orders" }!
        let customers = items.first { $0.name == "customers" }!
        let text = items.first { $0.arguments == "a text" }!
        model.selectedItemIDs = [orders.id, customers.id, text.id]
        #expect(model.selectedItemID == nil)
        #expect(model.items(for: orders).count == 3)
        #expect(model.items(for: items.first { $0.name == "ids" }!).map(\.name) == ["ids"])
        // Only tables are emptied.
        model.askSelected(.truncate)
        #expect(model.itemDialog?.items.map(\.name) == ["customers", "orders"])
        model.askSelected(.delete)
        await model.confirmItemDialog()
        #expect(model.pendingItemOperations.count == 3)
        await model.commitItemOperations()
        #expect(backend.applied.map(\.item.arguments) == ["a text", nil, nil])
    }
}
