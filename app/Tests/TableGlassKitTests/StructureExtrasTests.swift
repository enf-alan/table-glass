import Foundation
import Testing
@testable import TableGlassKit

private final class FakeTable: StructureEditing, TableScripting, @unchecked Sendable {
    var now = TableDefinition(
        columns: [
            StructureColumn(name: "id", dataType: "integer", isNullable: false, isPrimaryKey: true),
            StructureColumn(name: "shop", dataType: "text", isNullable: false),
            StructureColumn(name: "price", dataType: "numeric", defaultValue: "0", comment: "in euro"),
        ],
        indexes: [StructureIndex(name: "t_pkey", columns: ["id"], isUnique: true, isPrimary: true), StructureIndex(name: "t_shop", columns: ["shop", "id"], method: "btree")],
        checks: [StructureCheck(name: "t_price", expression: "price >= 0"), StructureCheck(name: "old", expression: "id > 0", options: "NOT VALID")]
    )
    var changesChecks = true
    var hasSequences = true
    var applied: [StructureEdit] = []
    var scriptFailure: String?

    func definition(table: String, schema: String?) async throws -> TableDefinition { now }
    func previewStructure(table: String, schema: String?, edits: [StructureEdit]) throws -> [String] { edits.map { "\($0)" } }
    func applyStructure(table: String, schema: String?, edits: [StructureEdit]) async throws { applied += edits }
    var dataTypes: [String] { ["integer", "text"] }
    var hasColumnComments: Bool { true }

    func tableScript(table: String, schema: String?) async throws -> String {
        if let scriptFailure { throw ConnectionFailure(scriptFailure) }
        return "CREATE TABLE \(table) ();"
    }
    func tableSummary(table: String, schema: String?) async throws -> TableSummary {
        TableSummary(rows: 1, rowsAreEstimated: false, bytes: nil, created: "2026-12-24 10:00:00")
    }
}

@MainActor
@Suite("Checks, keys, defaults and row copies of the structure view")
struct StructureExtrasTests {
    private func loaded() async -> (StructureModel, FakeTable) {
        let backend = FakeTable()
        let model = StructureModel(table: "t", schema: "public", backend: backend)
        await model.load()
        return (model, backend)
    }

    @Test("Checks are added, changed, copied and deleted; Discard brings them back")
    func checks() async {
        let (model, backend) = await loaded()
        #expect(model.checks.map(\.name) == ["t_price", "old"] && !model.hasChanges)
        model.addCheck()
        #expect(model.checks[2].name == "t_check")
        model.checks[2].expression = " price < 1000 "
        model.checks[0].expression = "price > 0"
        model.checks[1].name = "older"
        model.duplicate(model.checks[0])
        #expect(model.checks[1].name == "t_price_copy")
        model.delete(model.checks[1])
        #expect(model.checks.count == 3)
        #expect(model.edits() == [
            .changeCheck(from: StructureCheck(name: "t_price", expression: "price >= 0"), to: StructureCheck(name: "t_price", expression: "price > 0")),
            .changeCheck(from: StructureCheck(name: "old", expression: "id > 0", options: "NOT VALID"), to: StructureCheck(name: "older", expression: "id > 0", options: "NOT VALID")),
            .addCheck(StructureCheck(name: "t_check", expression: "price < 1000")),
        ])
        model.checkSearch = "OLD"
        #expect(model.visibleChecks.map(\.name) == ["older"])
        model.discard()
        #expect(model.checks.map(\.name) == ["t_price", "old"] && !model.hasChanges)
        model.delete(model.checks[1])
        #expect(model.changeCount == 1 && model.checks.count == 2)
        await model.commit()
        #expect(backend.applied == [.dropCheck("old")])
    }

    @Test("The primary key of a table that exists is changed by naming its columns")
    func primaryKey() async {
        let (model, backend) = await loaded()
        #expect(model.primaryKeyText == "id")
        model.primaryKeyText = "shop, id"
        #expect(model.edits() == [.changePrimaryKey(oldName: "t_pkey", columns: ["shop", "id"])])
        model.primaryKeyText = "shp"
        await model.commit()
        #expect(model.problem == "The table has no column \"shp\" for its primary key." && backend.applied.isEmpty)
        model.primaryKeyText = "id "
        #expect(!model.hasChanges)
        model.primaryKeyText = ""
        #expect(model.edits() == [.changePrimaryKey(oldName: "t_pkey", columns: [])])
        model.discard()
        #expect(model.primaryKeyText == "id" && !model.hasChanges)
        // Renaming a column of the key is no change of the key.
        model.columns[0].name = "number"
        #expect(model.primaryKeyText == "number" && model.edits().count == 1)
    }

    @Test("While a table is made, the Primary field marks its lines")
    func primaryKeyOfNewTable() {
        let model = StructureModel(newTableIn: "public", backend: FakeTable())
        model.add()
        model.columns[0].name = "code"
        model.primaryKeyText = "code"
        #expect(model.columns[0].isPrimaryKey && !model.columns[0].isNullable)
    }

    @Test("A default from the window: a text, an expression or a sequence that is made first")
    func defaults() async {
        let (model, _) = await loaded()
        let column = model.columns[1]
        model.openDefault(of: column)
        #expect(model.defaultDraft.kind == .string && model.defaultColumn == column.id)
        model.defaultDraft.text = "it's"
        model.acceptDefault()
        #expect(column.defaultText == "'it''s'" && model.defaultColumn == nil)
        model.openDefault(of: column)
        #expect(model.defaultDraft.text == "it's")
        model.defaultDraft.kind = .expression
        model.defaultDraft.text = "lower('X')"
        model.acceptDefault()
        model.openDefault(of: column)
        #expect(model.defaultDraft.kind == .expression && model.defaultDraft.text == "lower('X')")
        model.defaultDraft.kind = .sequence
        model.defaultDraft.text = "t_shop_seq"
        model.acceptDefault()
        #expect(column.defaultText == "nextval('\"public\".\"t_shop_seq\"'::regclass)")
        #expect(model.edits().first == .createSequence("t_shop_seq"))
        // Typing another default leaves no sequence behind.
        column.defaultText = "'x'"
        #expect(model.edits().count == 1)
    }

    @Test("Texts and sequences are recognised in what the server wrote")
    func reading() {
        #expect(StructureModel.plainText("'a''b'::character varying") == "a'b")
        #expect(StructureModel.plainText("''") == "")
        #expect(StructureModel.plainText("'a' || 'b'") == nil)
        #expect(StructureModel.plainText("now()") == nil)
        #expect(StructureModel.sequenceName(in: "nextval('t_id_seq'::regclass)") == "t_id_seq")
        #expect(StructureModel.sequenceName(in: "nextval('\"tg S\".\"Odd.one\"'::regclass)") == "Odd.one")
        #expect(StructureModel.sequenceName(in: "nextval") == nil)
    }

    @Test("Rows are picked by number, copied in every form and pasted as new lines")
    func rows() async {
        let (model, _) = await loaded()
        let ids = model.columns.map(\.id)
        model.pick(ids[1])
        model.pick(ids[2], extending: true)
        #expect(model.copyText(rowsFor: ids[2]) == "shop\ttext\tNO\tNULL\tNULL\tNULL\nprice\tnumeric\tYES\t0\tNULL\tin euro")
        // A row that is not picked is taken alone.
        #expect(model.copyText(rowsFor: ids[0], as: .csvWithHeader).hasPrefix("column_name,data_type,is_nullable,column_default,foreign_key,comment\nid,integer,NO,"))
        #expect(model.pasteRows(model.copyText(rowsFor: ids[1])))
        #expect(model.columns.suffix(2).map(\.name) == ["shop_2", "price_2"])
        #expect(model.columns.last?.current.defaultValue == "0" && model.columns.last?.comment == "in euro")
        #expect(!model.pasteRows("just a word"))
        #expect(model.problem?.contains("no column rows") == true)
        model.delete(rowsFor: ids[1])
        #expect(model.columns.filter(\.isDeleted).map(\.name) == ["shop", "price"] && model.pickedRows.isEmpty)
        model.discard()

        model.section = .indexes
        let index = model.indexes[1].id
        #expect(model.copyText(rowsFor: index) == "t_shop\tBTREE\tFALSE\tshop,id")
        #expect(model.pasteRows(model.copyText(rowsFor: index)))
        #expect(model.edits() == [.addIndex(StructureIndex(name: "t_shop_2", columns: ["shop", "id"]))])
    }

    @Test("The DDL popover shows the statement and the size, or why it cannot")
    func script() async {
        let (model, backend) = await loaded()
        await model.script?.load()
        #expect(model.script?.text == "CREATE TABLE t ();")
        #expect(model.script?.summary == "1 row · made 2026-12-24 10:00:00")
        backend.scriptFailure = "no such table"
        await model.script?.load()
        #expect(model.script?.error == "no such table")
        #expect(StructureModel(table: "v", schema: nil, backend: backend, readOnlyReason: "a view").script == nil)
        #expect(TableSummary(rows: nil, rowsAreEstimated: true, bytes: 2_000_000, created: nil).text.hasPrefix("Rows not counted yet · 2"))
    }
}
