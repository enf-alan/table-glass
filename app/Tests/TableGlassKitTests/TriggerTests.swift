import Foundation
import Testing
@testable import TableGlassKit

private final class FakeTriggers: TriggerEditing, @unchecked Sendable {
    var texts = ["touch": "CREATE TRIGGER touch BEFORE UPDATE ON orders SET a = 1"]
    var refusal: String?
    var dropped: [String] = []
    var saves: [(old: String?, text: String)] = []

    func triggers(table: String, schema: String?) async throws -> [TableTrigger] {
        texts.keys.sorted().map { TableTrigger(name: $0, timing: "BEFORE", event: "UPDATE") }
    }
    func triggerText(table: String, schema: String?, name: String) async throws -> String {
        guard let text = texts[name] else { throw ConnectionFailure("no such trigger") }
        return text
    }
    func previewTrigger(table: String, schema: String?, oldName: String?, text: String) throws -> [String] {
        guard text.uppercased().hasPrefix("CREATE TRIGGER") else { throw ConnectionFailure("A trigger starts with CREATE TRIGGER.") }
        return (oldName.map { ["DROP TRIGGER \($0);"] } ?? []) + [text + ";"]
    }
    func saveTrigger(table: String, schema: String?, oldName: String?, text: String) async throws {
        if let refusal { throw ConnectionFailure(refusal) }
        saves.append((oldName, text))
        if let oldName { texts[oldName] = nil }
        let words = text.components(separatedBy: " ")
        // A trigger "ON elsewhere" belongs to another table and is not in this list.
        if !text.contains("ON elsewhere") { texts[words[2]] = text }
    }
    func previewTriggerDrop(table: String, schema: String?, name: String) -> String { "DROP TRIGGER \(name);" }
    func dropTrigger(table: String, schema: String?, name: String) async throws {
        if let refusal { throw ConnectionFailure(refusal) }
        dropped.append(name)
        texts[name] = nil
    }
    func triggerTemplate(table: String) -> String { "CREATE TRIGGER new_trigger BEFORE INSERT ON \(table)" }
}

@MainActor
@Suite("Triggers of a table")
struct TriggerTests {
    private func loaded() async -> (TriggersModel, FakeTriggers) {
        let backend = FakeTriggers()
        let model = TriggersModel(table: "orders", schema: nil) { backend }
        await model.load()
        return (model, backend)
    }

    @Test("The list is read and the first trigger's text is shown")
    func loads() async {
        let (model, backend) = await loaded()
        #expect(model.triggers.map(\.name) == ["touch"] && model.selected == "touch" && model.countText == "1 trigger")
        #expect(model.text == backend.texts["touch"] && !model.hasChanges && !model.canSave && model.canDelete)
        backend.texts = [:]
        await model.load()
        #expect(model.triggers.isEmpty && model.selected == nil && !model.showsEditor && model.countText == "0 triggers")
    }

    @Test("A change waits: picking, adding and discarding keep or drop it as asked")
    func changes() async {
        let (model, backend) = await loaded()
        backend.texts["second"] = "CREATE TRIGGER second BEFORE UPDATE ON orders SET a = 2"
        await model.load()
        model.text = "CREATE TRIGGER touch BEFORE UPDATE ON orders SET a = 5"
        #expect(model.hasChanges && model.canSave)
        await model.pick("second")
        #expect(model.selected == "touch" && model.problem != nil && model.hasChanges)
        model.add()
        #expect(!model.isNew && model.problem != nil)
        // A reload keeps the text that waits.
        await model.load()
        #expect(model.text == "CREATE TRIGGER touch BEFORE UPDATE ON orders SET a = 5")
        await model.discard()
        #expect(!model.hasChanges && model.problem == nil && model.text == backend.texts["touch"])
        await model.pick("second")
        #expect(model.selected == "second" && model.text == backend.texts["second"])
    }

    @Test("Save replaces the trigger; a refusal keeps the change; wrong text is named before anything runs")
    func saves() async {
        let (model, backend) = await loaded()
        model.text = "DROP TABLE orders"
        await model.save()
        #expect(model.problem == "A trigger starts with CREATE TRIGGER." && backend.saves.isEmpty)
        model.text = "CREATE TRIGGER touch BEFORE UPDATE ON orders SET a = 2"
        #expect(model.problem == nil)
        backend.refusal = "not allowed"
        await model.save()
        #expect(model.problem == "not allowed" && model.hasChanges && backend.saves.isEmpty)
        backend.refusal = nil
        await model.save()
        #expect(backend.saves.count == 1 && backend.saves[0].old == "touch")
        #expect(!model.hasChanges && model.problem == nil && model.selected == "touch")
        #expect(model.text == "CREATE TRIGGER touch BEFORE UPDATE ON orders SET a = 2")
    }

    @Test("+ Trigger shows a template; Save makes it and picks it; Discard takes an unsaved one away")
    func adds() async {
        let (model, backend) = await loaded()
        model.add()
        #expect(model.isNew && model.selected == nil && model.canSave && !model.canDelete && !model.hasChanges)
        #expect(model.text == "CREATE TRIGGER new_trigger BEFORE INSERT ON orders")
        await model.discard()
        #expect(!model.isNew && model.selected == "touch" && model.text == backend.texts["touch"])
        model.add()
        model.text = "CREATE TRIGGER fresh BEFORE INSERT ON orders SET a = 1"
        await model.save()
        #expect(backend.saves.last?.old == nil)
        #expect(!model.isNew && model.selected == "fresh" && model.triggers.map(\.name) == ["fresh", "touch"] && !model.hasChanges)
    }

    @Test("A save under another name follows it; a trigger of another table is said to be elsewhere")
    func otherNames() async {
        let (model, _) = await loaded()
        model.text = "CREATE TRIGGER renamed BEFORE UPDATE ON orders SET a = 1"
        await model.save()
        #expect(model.selected == "renamed" && model.triggers.map(\.name) == ["renamed"])
        model.text = "CREATE TRIGGER gone BEFORE UPDATE ON elsewhere SET a = 1"
        await model.save()
        #expect(model.triggers.isEmpty && model.selected == nil && model.note?.contains("orders") == true)
    }

    @Test("Delete asks safe mode first; No keeps the trigger")
    func deletes() async {
        let (model, backend) = await loaded()
        var asked: [[String]] = []
        var answer = false
        model.confirm = { statements in
            asked.append(statements)
            return answer
        }
        await model.delete()
        #expect(asked == [["DROP TRIGGER touch;"]] && backend.dropped.isEmpty && model.selected == "touch")
        answer = true
        backend.refusal = "locked"
        await model.delete()
        #expect(model.problem == "locked" && model.triggers.count == 1)
        backend.refusal = nil
        await model.delete()
        #expect(backend.dropped == ["touch"] && model.triggers.isEmpty && model.selected == nil && model.problem == nil)
    }
}
