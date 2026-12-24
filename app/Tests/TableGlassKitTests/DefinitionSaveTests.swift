import Foundation
import Testing
@testable import TableGlassKit

private final class SavingBackend: WorkspaceBackend, DefinitionReading, @unchecked Sendable {
    var views = ["recent": "CREATE VIEW recent AS SELECT 1;"]
    var refusal: String?
    var saved: [(name: String, text: String, isNew: Bool)] = []
    /// Where a save puts the text: under the name after "VIEW ".
    var keepsOldOnNewName = false

    func serverVersion() async throws -> String { "Fake 1.0" }
    func loadItems() async throws -> [SidebarSection] {
        [
            SidebarSection(title: "Tables", items: [SidebarItem(name: "orders", kind: .table, group: "Tables")]),
            SidebarSection(title: "Views", items: views.keys.sorted().map { SidebarItem(name: $0, kind: .view, group: "Views") }),
        ]
    }
    func disconnect() async {}

    func hasDefinition(_ item: SidebarItem) -> Bool { item.kind != .table }
    func definition(of item: SidebarItem) async throws -> String {
        guard let text = views[item.name] else { throw ConnectionFailure("no such view") }
        return text
    }
    func previewDefinition(of item: SidebarItem, text: String, isNew: Bool) throws -> [String] {
        guard text.uppercased().hasPrefix("CREATE") else { throw ConnectionFailure("A definition starts with CREATE.") }
        return [text]
    }
    func saveDefinition(of item: SidebarItem, text: String, isNew: Bool) async throws {
        if let refusal { throw ConnectionFailure(refusal) }
        saved.append((item.name, text, isNew))
        let name = text.components(separatedBy: " ")[2]
        if !isNew, name != item.name, !keepsOldOnNewName { views[item.name] = nil }
        views[name] = text + ";"
    }
    var newItemGroups: [String] { ["Views"] }
    func newItemTemplate(_ group: String) -> String? { group == "Views" ? "CREATE VIEW new_view AS SELECT 1" : nil }
}

private struct SavingConnector: WorkspaceConnector {
    let backend: SavingBackend
    func open(_ connection: SavedConnection) async throws -> WorkspaceBackend { backend }
}

@MainActor
@Suite("Making and changing views from their definition")
struct DefinitionSaveTests {
    private func connected() async -> (WorkspaceModel, SavingBackend) {
        let backend = SavingBackend()
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: SavingConnector(backend: backend))
        await model.connect()
        return (model, backend)
    }

    private func recent(_ model: WorkspaceModel) async -> DefinitionModel {
        model.openDefinition(of: model.sections.flatMap(\.items).first { $0.name == "recent" }!)
        let definition = model.currentDefinition!
        await definition.load()
        return definition
    }

    @Test("A view's definition opens in a tab of its own; a second ask goes to that tab")
    func opens() async {
        let (model, _) = await connected()
        let definition = await recent(model)
        #expect(model.selectedTab?.kind == .definition(title: "recent"))
        #expect(definition.text == "CREATE VIEW recent AS SELECT 1;" && !definition.hasChanges && !definition.canSave)
        let tabs = model.tabs.count
        model.openDefinition(of: definition.item)
        #expect(model.tabs.count == tabs && model.currentDefinition === definition)
    }

    @Test("A change waits with a dot on the tab; discard puts the text back")
    func changeAndDiscard() async {
        let (model, backend) = await connected()
        let definition = await recent(model)
        definition.text = "CREATE VIEW recent AS SELECT 2"
        #expect(definition.hasChanges && definition.canSave && model.selectedTab?.hasPendingChanges == true)
        await definition.reload()
        #expect(definition.problem != nil && definition.text == "CREATE VIEW recent AS SELECT 2")
        definition.discard()
        #expect(!definition.hasChanges && definition.problem == nil && model.selectedTab?.hasPendingChanges == false)
        #expect(definition.text == "CREATE VIEW recent AS SELECT 1;" && backend.saved.isEmpty)
    }

    @Test("Save sends the text and shows the database's wording; a refusal keeps the change")
    func save() async {
        let (model, backend) = await connected()
        let definition = await recent(model)
        definition.text = "DROP VIEW recent"
        await definition.save()
        #expect(definition.problem == "A definition starts with CREATE." && backend.saved.isEmpty)
        definition.text = "CREATE VIEW recent AS SELECT 2"
        #expect(definition.problem == nil)
        backend.refusal = "not allowed"
        await definition.save()
        #expect(definition.problem == "not allowed" && definition.hasChanges && model.selectedTab?.hasPendingChanges == true)
        backend.refusal = nil
        await definition.save()
        #expect(backend.saved.count == 1 && backend.saved.first?.isNew == false)
        #expect(definition.text == "CREATE VIEW recent AS SELECT 2;" && !definition.hasChanges && definition.problem == nil)
        #expect(model.selectedTab?.hasPendingChanges == false)
    }

    @Test("Safe mode is asked before a save; No sends nothing")
    func asksFirst() async {
        let (model, backend) = await connected()
        let definition = await recent(model)
        var asked: [[String]] = []
        var answer = false
        definition.confirm = { statements in
            asked.append(statements)
            return answer
        }
        definition.text = "CREATE VIEW recent AS SELECT 3"
        await definition.save()
        #expect(asked == [["CREATE VIEW recent AS SELECT 3"]] && backend.saved.isEmpty && definition.hasChanges)
        answer = true
        await definition.save()
        #expect(backend.saved.count == 1 && !definition.hasChanges)
    }

    @Test("New > View opens a template; Save makes the view and the tab becomes its tab")
    func newView() async {
        let (model, backend) = await connected()
        #expect(model.newItemGroups == ["Views"])
        model.newItem(group: "Views")
        guard let definition = model.currentDefinition else {
            Issue.record("no definition tab")
            return
        }
        #expect(model.selectedTab?.kind == .definition(title: "New View"))
        #expect(definition.isNew && definition.canSave && !definition.hasChanges && definition.text == "CREATE VIEW new_view AS SELECT 1")
        definition.text = "CREATE VIEW fresh AS SELECT 1"
        #expect(model.selectedTab?.hasPendingChanges == true)
        await definition.save()
        #expect(backend.saved.first?.isNew == true)
        #expect(!definition.isNew && definition.item.name == "fresh" && definition.text == "CREATE VIEW fresh AS SELECT 1;")
        #expect(model.selectedTab?.kind == .definition(title: "fresh") && model.selectedTab?.hasPendingChanges == false)
        #expect(model.sections.flatMap(\.items).contains { $0.name == "fresh" })
        // From here on it is saved as a change of that view.
        definition.text = "CREATE VIEW fresh AS SELECT 2"
        await definition.save()
        #expect(backend.saved.last?.isNew == false && backend.saved.last?.name == "fresh")
    }

    @Test("A save under another name: the tab follows a rename, and says so when the old item stays")
    func otherName() async {
        let (model, backend) = await connected()
        let definition = await recent(model)
        definition.text = "CREATE VIEW renamed AS SELECT 1"
        await definition.save()
        #expect(definition.item.name == "renamed" && model.selectedTab?.kind == .definition(title: "renamed") && definition.note == nil)
        backend.keepsOldOnNewName = true
        definition.text = "CREATE VIEW second AS SELECT 1"
        await definition.save()
        #expect(definition.item.name == "renamed" && definition.note?.contains("second") == true)
        #expect(definition.text == "CREATE VIEW renamed AS SELECT 1;" && !definition.hasChanges)
        definition.text = "CREATE VIEW renamed AS SELECT 5"
        #expect(definition.note == nil)
    }
}
