import Foundation
import Testing
@testable import TableGlassKit

private final class FakeStructure: StructureEditing, @unchecked Sendable {
    var definitionNow = TableDefinition(
        columns: [
            StructureColumn(name: "id", dataType: "integer", isNullable: false, isPrimaryKey: true, isAutoIncrement: true),
            StructureColumn(name: "name", dataType: "text", isNullable: false, defaultValue: ""),
            StructureColumn(name: "note", dataType: "text", comment: ""),
        ],
        indexes: [
            StructureIndex(name: "t_pkey", columns: ["id"], isUnique: true, isPrimary: true),
            StructureIndex(name: "t_name", columns: ["name"]),
        ]
    )
    var applied: [[StructureEdit]] = []
    var failure: String?

    func definition(table: String, schema: String?) async throws -> TableDefinition { definitionNow }

    func previewStructure(table: String, schema: String?, edits: [StructureEdit]) throws -> [String] {
        for case .addColumn(let column) in edits where column.name.isEmpty {
            throw ConnectionFailure("A column needs a name.")
        }
        return edits.map { "\($0);" }
    }

    func applyStructure(table: String, schema: String?, edits: [StructureEdit]) async throws {
        if let failure { throw ConnectionFailure(failure) }
        applied.append(edits)
        appliedTables.append(table)
        if case .createTable(let columns, let indexes, _, _)? = edits.first {
            definitionNow = TableDefinition(columns: columns, indexes: indexes)
        }
    }

    var appliedTables: [String] = []

    var dataTypes: [String] { ["integer", "text"] }
    var hasColumnComments: Bool { true }
}

@MainActor
@Suite("Structure of a table")
struct StructureModelTests {
    private func loaded() async -> (StructureModel, FakeStructure) {
        let backend = FakeStructure()
        let model = StructureModel(table: "t", schema: nil, backend: backend)
        await model.load()
        return (model, backend)
    }

    @Test("A new table: nothing waits at first; name, columns and key are made by one commit")
    func newTable() async {
        let backend = FakeStructure()
        let model = StructureModel(newTableIn: "public", backend: backend)
        var committed: [String?] = []
        model.onCommitted = { committed.append($0) }
        #expect(model.isNew && model.isEditable && !model.hasChanges)
        #expect(model.columns.isEmpty)
        // Reading does nothing: there is no table yet.
        await model.load()
        #expect(model.columns.isEmpty && model.error == nil)

        model.add()
        #expect(model.changeCount == 1)
        model.tableName = " people "
        model.columns[0].name = "id"
        #expect(model.columns[0].isNullable)
        model.columns[0].isPrimaryKey = true
        // A key column is never NULL.
        #expect(!model.columns[0].isNullable)
        model.add()
        model.columns[1].name = "name"
        model.section = .indexes
        model.add()
        #expect(model.indexes[0].name == "people_index")
        model.indexes[0].columnsText = "name"
        #expect(model.changeCount == 4)

        guard case .createTable(let columns, let indexes, _, _)? = model.edits().first else {
            Issue.record("no create")
            return
        }
        #expect(model.edits().count == 1)
        #expect(columns.map(\.name) == ["id", "name"])
        #expect(columns.map(\.isPrimaryKey) == [true, false])
        #expect(indexes.map(\.columns) == [["name"]])

        await model.commit()
        #expect(backend.appliedTables == ["people"])
        #expect(committed == ["people"])
        #expect(!model.isNew && !model.hasChanges)
        #expect(model.table == "people" && model.tableName == "people")
        #expect(model.columns.count == 2)
    }

    @Test("A new table that the database refuses keeps what was typed; Discard empties it")
    func newTableRefused() async {
        let backend = FakeStructure()
        backend.failure = "already exists"
        let model = StructureModel(newTableIn: nil, backend: backend)
        model.tableName = "t"
        model.add()
        await model.commit()
        #expect(model.problem == "already exists")
        #expect(model.isNew && model.columns.count == 1)
        model.discard()
        #expect(model.columns.isEmpty && model.tableName.isEmpty && !model.hasChanges)
    }

    @Test("A fresh structure has no changes")
    func fresh() async {
        let (model, _) = await loaded()
        #expect(model.columns.count == 3)
        #expect(model.indexes.count == 2)
        #expect(!model.hasChanges)
        #expect(model.edits().isEmpty)
        // An empty default and an empty comment from the database are not changes.
        #expect(model.columns[1].state == .same)
        #expect(model.columns[2].state == .same)
    }

    @Test("Changes are collected in the order they are made in")
    func order() async {
        let (model, _) = await loaded()
        var pending: [Bool] = []
        model.onPendingChanged = { pending.append($0) }
        model.columns[1].name = "title"
        model.add()
        model.columns[3].name = "extra"
        model.delete(model.columns[2])
        model.delete(model.indexes[1])
        model.section = .indexes
        model.add()
        model.indexes[2].name = "t_title"
        model.indexes[2].columnsText = "title , extra"
        model.tableName = "t2"
        #expect(model.changeCount == 6)
        #expect(pending == [true])
        var renamed = model.columns[1].original!
        renamed.name = "title"
        #expect(model.edits() == [
            .dropIndex("t_name"),
            .changeColumn(from: model.columns[1].original!, to: renamed),
            .addColumn(StructureColumn(name: "extra", dataType: "integer")),
            .dropColumn("note"),
            .addIndex(StructureIndex(name: "t_title", columns: ["title", "extra"])),
            .renameTable("t2"),
        ])
        model.discard()
        #expect(!model.hasChanges)
        #expect(model.columns.count == 3)
        #expect(model.tableName == "t")
        #expect(pending == [true, false])
    }

    @Test("A default: empty is none, typed text is kept")
    func defaults() async {
        let (model, _) = await loaded()
        model.columns[2].defaultText = "n/a"
        #expect(model.columns[2].current.defaultValue == "n/a")
        model.columns[2].defaultText = ""
        #expect(model.columns[2].current.defaultValue == nil)
        #expect(model.columns[2].state == .same)
        // The empty-text default of the database stays until it is changed.
        #expect(model.columns[1].current.defaultValue == "")
    }

    @Test("New lines go at once, lines of the database are marked; the key's index stays")
    func deleting() async {
        let (model, _) = await loaded()
        model.add()
        model.delete(model.columns[3])
        #expect(model.columns.count == 3)
        model.delete(model.columns[0])
        #expect(model.columns[0].state == .deleted)
        model.restore(model.columns[0])
        #expect(!model.hasChanges)
        model.delete(model.indexes[0])
        #expect(model.indexes[0].state == .same)
        #expect(model.problem == "The index of the primary key cannot be deleted here.")
    }

    @Test("Duplicate makes an ordinary new column under the first")
    func duplicate() async {
        let (model, _) = await loaded()
        model.duplicate(model.columns[0])
        #expect(model.columns.map(\.name) == ["id", "id_copy", "name", "note"])
        #expect(model.columns[1].state == .new)
        #expect(model.columns[1].current.isPrimaryKey == false)
        #expect(model.columns[1].current.isAutoIncrement == false)
    }

    @Test("Commit runs the changes, reads again and tells the new name")
    func commit() async {
        let (model, backend) = await loaded()
        var told: [String?] = []
        model.onCommitted = { told.append($0) }
        model.columns[2].isNullable = false
        model.tableName = " t2 "
        backend.definitionNow.columns[2].isNullable = false
        await model.commit()
        #expect(backend.applied.count == 1)
        #expect(told == ["t2"])
        #expect(model.table == "t2")
        #expect(!model.hasChanges)
        #expect(model.problem == nil)
    }

    @Test("A failed commit keeps the changes and says why")
    func failedCommit() async {
        let (model, backend) = await loaded()
        backend.failure = "type \"nope\" does not exist"
        model.columns[2].dataType = "nope"
        await model.commit()
        #expect(model.problem == "type \"nope\" does not exist")
        #expect(model.changeCount == 1)
        // Wrong input is named before anything runs.
        backend.failure = nil
        model.add()
        model.columns[3].name = " "
        await model.commit()
        #expect(model.problem == "A column needs a name.")
        #expect(backend.applied.isEmpty)
    }

    @Test("Reading again is refused while changes wait; search narrows the list; a view is read only")
    func rest() async {
        let (model, backend) = await loaded()
        model.columns[2].comment = "x"
        await model.reload()
        #expect(model.problem?.contains("Commit or discard") == true)
        model.search = "NO"
        #expect(model.visibleColumns.map(\.name) == ["note"])
        let view = StructureModel(table: "v", schema: nil, backend: backend, readOnlyReason: "no")
        await view.load()
        view.add()
        #expect(view.columns.count == 3)
        #expect(!view.isEditable)
    }
}

@Suite("PostgreSQL type names")
struct PostgresTypeNameTests {
    @Test("Long type names are shown as the server's short ones")
    func short() {
        let pairs = [
            ("integer", "int4"), ("bigint", "int8"), ("smallint", "int2"), ("boolean", "bool"), ("real", "float4"),
            ("double precision", "float8"), ("character varying(255)", "varchar(255)"), ("character varying", "varchar"),
            ("character(2)", "bpchar(2)"), ("timestamp with time zone", "timestamptz"), ("timestamp without time zone", "timestamp"),
            ("timestamp(3) with time zone", "timestamptz(3)"), ("time with time zone", "timetz"), ("time without time zone", "time"),
            ("bit varying(8)", "varbit(8)"), ("integer[]", "_int4"), ("character varying(20)[]", "_varchar(20)"), ("numeric(12,2)", "numeric(12,2)"), ("text", "text"),
            ("order_status", "order_status"), ("text[]", "_text"), ("bit(8)", "bit(8)"),
        ]
        for (long, short) in pairs {
            #expect(PostgresTypeName.short(long) == short)
        }
    }
}
