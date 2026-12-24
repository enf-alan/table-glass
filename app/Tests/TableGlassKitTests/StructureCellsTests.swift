import Foundation
import Testing
@testable import TableGlassKit

private final class Table: StructureEditing, ItemManaging, @unchecked Sendable {
    var movesColumns = true
    var hasColumnComments: Bool { true }
    var dataTypes: [String] { ["int", "bigint", "text"] }
    var applied: [StructureEdit] = []
    func definition(table: String, schema: String?) async throws -> TableDefinition {
        TableDefinition(
            columns: ["a", "b", "c", "d"].map { StructureColumn(name: $0, dataType: "int", isNullable: $0 != "a", isPrimaryKey: $0 == "a") },
            indexes: [StructureIndex(name: "PRIMARY", columns: ["a"], isUnique: true, isPrimary: true), StructureIndex(name: "t_b", columns: ["b"], method: "btree")]
        )
    }
    func previewStructure(table: String, schema: String?, edits: [StructureEdit]) throws -> [String] { edits.map { "\($0)" } }
    func applyStructure(table: String, schema: String?, edits: [StructureEdit]) async throws { applied += edits }
    func previewItemOperations(_ operations: [ItemOperationRequest]) throws -> [String] { [] }
    func applyItemOperations(_ operations: [ItemOperationRequest]) async throws {}
    var itemOptions: ItemOptions { ItemOptions() }
    var renamesViews: Bool { true }
    func quotedName(of item: SidebarItem) -> String { item.name }
}

@MainActor
@Suite("Cells, moves and the form of the structure view")
struct StructureCellsTests {
    private func loaded(_ backend: Table = Table(), reason: String? = nil) async -> StructureModel {
        let model = StructureModel(table: "t", schema: nil, backend: backend, readOnlyReason: reason)
        await model.load()
        return model
    }

    @Test("A cell is copied in every picked row; one value fills them, several go down and right")
    func cells() async {
        let model = await loaded()
        let cell = { (row: Int, field: StructureField) in StructureCell(row: model.columns[row].id, field: field) }
        #expect(model.copyText(cellsFor: cell(1, .type)) == "int")
        model.pick(model.columns[1].id)
        model.pick(model.columns[3].id, extending: true)
        model.currentCell = cell(2, .name)
        #expect(model.isSelected(cell(3, .name)) && !model.isSelected(cell(0, .name)) && !model.isSelected(cell(3, .type)))
        #expect(model.copyText(cellsFor: cell(2, .name)) == "b\nc\nd")
        #expect(model.copyText(cellsFor: cell(2, .name), as: .csvWithHeader) == "column_name\nb\nc\nd")
        model.paste("bigint", into: cell(2, .type))
        #expect(model.columns.map(\.dataType) == ["int", "bigint", "bigint", "bigint"])
        model.paste("x\ttext\tNO\ny\ttext\tYES\n", into: cell(1, .name))
        #expect(model.columns.map(\.name) == ["a", "x", "y", "d"])
        #expect(model.columns.map(\.isNullable) == [false, false, true, true] && model.problem == nil)
        model.paste("maybe", into: cell(0, .nullable))
        #expect(model.problem?.contains("neither YES nor NO") == true)
        model.paste("YES", into: cell(0, .nullable))
        #expect(model.problem == "A column of the primary key is never NULL." && !model.columns[0].isNullable)

        model.discard()
        model.section = .indexes
        #expect(model.currentCell == nil)
        let index = StructureCell(row: model.indexes[1].id, field: .indexColumns)
        model.paste("b,c", into: index)
        #expect(model.copyText(cellsFor: index) == "b,c" && model.changeCount == 1)
        model.paste("x", into: StructureCell(row: model.indexes[0].id, field: .indexName))
        #expect(model.problem?.contains("primary key") == true)
    }

    @Test("A dragged column is moved with one statement, whichever way it goes; Discard puts it back")
    func moves() async {
        let backend = Table()
        let model = await loaded(backend)
        let ids = model.columns.map(\.id)
        model.move(ids[0], to: 3)
        #expect(model.columns.map(\.name) == ["b", "c", "d", "a"] && model.changeCount == 1)
        #expect(model.edits() == [.moveColumn(model.columns[3].current, after: "d")])
        #expect(model.state(of: model.columns[3]) == .changed && model.state(of: model.columns[0]) == .same)
        model.move(ids[0], to: 0)
        #expect(!model.hasChanges)
        model.move(ids[3], to: 0)
        #expect(model.edits() == [.moveColumn(model.columns[0].current, after: nil)])
        // A changed name counts in the place of the next one; a deleted column is no place.
        model.move(ids[2], to: 1)
        model.columns[0].name = "last"
        model.delete(model.columns[2])
        #expect(model.columns.map(\.name) == ["last", "c", "a", "b"])
        let edits = model.edits()
        #expect(edits.contains(.moveColumn(model.columns[1].current, after: "last")) && edits.last == .dropColumn("a"))
        model.discard()
        #expect(model.columns.map(\.name) == ["a", "b", "c", "d"] && !model.hasChanges)

        // A new column goes to its place after it was added.
        model.add()
        model.move(model.columns[4].id, to: 1)
        #expect(model.edits() == [.addColumn(model.columns[1].current), .moveColumn(model.columns[1].current, after: "a")])
        model.discard()

        model.search = "b"
        #expect(!model.canMoveColumns)
        model.search = ""
        backend.movesColumns = false
        #expect(!model.canMoveColumns)
        model.move(ids[0], to: 2)
        #expect(!model.hasChanges)
    }

    @Test("The form shows the picked rows, else the row of the cell used last; the arrow keys pick")
    func form() async {
        let model = await loaded()
        #expect(model.formColumns.isEmpty)
        model.currentCell = StructureCell(row: model.columns[2].id, field: .type)
        #expect(model.formColumns.map(\.name) == ["c"])
        model.pickNext(1)
        #expect(model.formColumns.map(\.name) == ["a"])
        model.pickNext(1)
        #expect(model.formColumns.map(\.name) == ["b"])
        model.pickNext(-1)
        model.pickNext(-1)
        #expect(model.formColumns.map(\.name) == ["a"])
        model.primaryKeyTokens = ["b", "a"]
        #expect(model.edits() == [.changePrimaryKey(oldName: "PRIMARY", columns: ["b", "a"])])
    }

    @Test("Of a view only the name can be changed")
    func views() async {
        let backend = Table()
        let model = await loaded(backend, reason: "A view.")
        #expect(!model.isEditable && model.canRename)
        model.tableName = "u"
        #expect(model.edits() == [.renameTable("u")])
        await model.commit()
        #expect(backend.applied == [.renameTable("u")])
    }

    @Test("The list of types narrows")
    func types() {
        let state = TypeListState()
        state.search = " INT"
        #expect(state.shown(of: ["int", "text", "bigint"]) == ["int", "bigint"])
    }
}
