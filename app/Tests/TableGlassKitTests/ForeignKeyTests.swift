import Foundation
import Testing
@testable import TableGlassKit

private final class FakeKeys: StructureEditing, @unchecked Sendable {
    var tables: [String: TableDefinition] = [
        "orders": TableDefinition(
            columns: [
                StructureColumn(name: "id", dataType: "integer", isNullable: false, isPrimaryKey: true),
                StructureColumn(name: "customer_id", dataType: "integer"),
                StructureColumn(name: "shop_id", dataType: "integer"),
            ],
            indexes: [],
            foreignKeys: [
                StructureForeignKey(
                    name: "orders_customer_fk", columns: ["customer_id"], referencedSchema: "public", referencedTable: "customers",
                    referencedColumns: ["id"], onUpdate: "NO ACTION", onDelete: "CASCADE"
                )
            ]
        ),
        "customers": TableDefinition(
            columns: [StructureColumn(name: "id", dataType: "integer", isNullable: false, isPrimaryKey: true), StructureColumn(name: "email", dataType: "text")],
            indexes: []
        ),
        "shops": TableDefinition(columns: [StructureColumn(name: "code", dataType: "text")], indexes: []),
    ]
    var applied: [[StructureEdit]] = []
    var changesKeys = true

    func definition(table: String, schema: String?) async throws -> TableDefinition {
        guard let found = tables[table] else { throw ConnectionFailure("no table \(table)") }
        return found
    }

    func previewStructure(table: String, schema: String?, edits: [StructureEdit]) throws -> [String] { edits.map { "\($0);" } }

    func applyStructure(table: String, schema: String?, edits: [StructureEdit]) async throws {
        applied.append(edits)
        var now = tables[table] ?? TableDefinition(columns: [], indexes: [])
        for edit in edits {
            switch edit {
            case .dropForeignKey(let name): now.foreignKeys.removeAll { $0.name == name }
            case .addForeignKey(let key): now.foreignKeys.append(key)
            case .createTable(let columns, let indexes, let keys, _): now = TableDefinition(columns: columns, indexes: indexes, foreignKeys: keys)
            default: break
            }
        }
        tables[table] = now
    }

    var dataTypes: [String] { ["integer", "text"] }
    var hasColumnComments: Bool { false }
    var changesForeignKeys: Bool { changesKeys }
}

@MainActor
@Suite("Foreign keys of a table")
struct ForeignKeyTests {
    private func loaded(_ backend: FakeKeys = FakeKeys()) async -> (StructureModel, FakeKeys) {
        let model = StructureModel(table: "orders", schema: "public", backend: backend)
        model.tableNames = { ["customers", "orders", "shops"] }
        await model.load()
        return (model, backend)
    }

    /// Lets the task that reads the referenced table's columns finish.
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    @Test("Each column shows the key it points with; the popover opens with that key")
    func shown() async {
        let (model, _) = await loaded()
        #expect(model.referenceText(of: model.columns[0]) == "")
        #expect(model.referenceText(of: model.columns[1]) == "public.customers(id)")
        #expect(!model.hasChanges)
        model.openForeignKey(for: model.columns[1])
        #expect(model.keyColumn == model.columns[1].id)
        #expect(model.openedForeignKey?.value.name == "orders_customer_fk")
        #expect(model.keyDraft.columnsText == "customer_id")
        #expect(model.keyDraft.referencedTable == "customers")
        #expect(model.keyDraft.onDelete == "CASCADE")
        #expect(model.referencedTableChoices == ["customers", "orders", "shops"])
        await settle()
        #expect(model.referencedColumnChoices == ["id", "email"])
        // OK with nothing changed leaves nothing waiting.
        model.acceptForeignKey()
        #expect(model.keyColumn == nil && !model.hasChanges)
    }

    @Test("A new key: the table's primary key is filled in, wrong input is named, Commit adds it")
    func added() async {
        let (model, backend) = await loaded()
        model.openForeignKey(for: model.columns[2])
        #expect(model.openedForeignKey == nil)
        #expect(model.keyDraft.name == "orders_shop_id_fkey")
        #expect(model.keyDraft.columnsText == "shop_id")
        model.acceptForeignKey()
        #expect(model.keyProblem == "Choose the table the key points at.")
        // Typing in a field takes the complaint away.
        model.keyDraft.name = "orders_shop_id_fkey"
        #expect(model.keyProblem != nil)
        model.keyDraft.name = "orders_shop_fk"
        #expect(model.keyProblem == nil)
        model.keyDraft.name = "orders_shop_id_fkey"
        await model.chooseReferencedTable("customers")
        #expect(model.keyDraft.referencedColumnsText == "id")
        // A table with no primary key leaves the field as it was, and offers its columns.
        await model.chooseReferencedTable("shops")
        #expect(model.keyDraft.referencedColumnsText == "id")
        #expect(model.referencedColumnChoices == ["code"])
        model.chooseReferencedColumn("code")
        #expect(model.keyDraft.referencedColumnsText == "code")
        model.keyDraft.columnsText = "shop_id, nope"
        model.acceptForeignKey()
        #expect(model.keyProblem == "This table has no column \"nope\".")
        model.keyDraft.columnsText = "shop_id, customer_id"
        model.acceptForeignKey()
        #expect(model.keyProblem?.hasPrefix("2 of this table's columns cannot point at 1 of shops") == true)
        model.chooseReferencedColumn("other")
        #expect(model.keyDraft.referencedColumnsText == "code, other")
        model.keyDraft.columnsText = "shop_id"
        model.keyDraft.referencedColumnsText = ""
        model.acceptForeignKey()
        #expect(model.keyProblem == "Name the column of shops the key points at.")
        model.keyDraft.columnsText = " "
        model.acceptForeignKey()
        #expect(model.keyProblem == "Name at least one column of this table.")
        model.keyDraft.columnsText = "shop_id"
        model.keyDraft.referencedColumnsText = "code"
        model.keyDraft.onDelete = "SET NULL"
        model.acceptForeignKey()
        #expect(model.keyColumn == nil && model.keyProblem == nil)
        #expect(model.changeCount == 1)
        #expect(model.foreignKey(of: model.columns[2])?.state == .new)
        #expect(model.referenceText(of: model.columns[2]) == "shops(code)")
        let wanted = StructureForeignKey(name: "orders_shop_id_fkey", columns: ["shop_id"], referencedTable: "shops", referencedColumns: ["code"], onDelete: "SET NULL")
        #expect(model.edits() == [.addForeignKey(wanted)])
        await model.commit()
        #expect(backend.applied == [[.addForeignKey(wanted)]])
        #expect(!model.hasChanges)
        #expect(model.foreignKey(of: model.columns[2])?.state == .same)
    }

    @Test("A changed key is dropped and added again; discard puts it back")
    func changed() async {
        let (model, backend) = await loaded()
        model.openForeignKey(for: model.columns[1])
        model.keyDraft.onDelete = "RESTRICT"
        model.acceptForeignKey()
        let key = model.foreignKey(of: model.columns[1])
        #expect(key?.state == .changed)
        var wanted = backend.tables["orders"]!.foreignKeys[0]
        wanted.onDelete = "RESTRICT"
        // The schema the database gave stays with a key that still points at the same table.
        #expect(wanted.referencedSchema == "public")
        #expect(model.edits() == [.dropForeignKey("orders_customer_fk"), .addForeignKey(wanted)])
        model.discard()
        #expect(!model.hasChanges)
        #expect(model.foreignKey(of: model.columns[1])?.value.onDelete == "CASCADE")
        // Pointing at another table forgets the old schema.
        model.openForeignKey(for: model.columns[1])
        await model.chooseReferencedTable("shops")
        model.keyDraft.referencedColumnsText = "code"
        model.acceptForeignKey()
        #expect(model.foreignKey(of: model.columns[1])?.value.referencedSchema == nil)
    }

    @Test("Delete marks a key of the database and removes a new one; Restore takes the mark off")
    func deleted() async {
        let (model, backend) = await loaded()
        model.openForeignKey(for: model.columns[1])
        model.deleteForeignKey()
        #expect(model.foreignKey(of: model.columns[1])?.state == .deleted)
        #expect(model.edits() == [.dropForeignKey("orders_customer_fk")])
        model.openForeignKey(for: model.columns[1])
        model.restoreForeignKey()
        #expect(!model.hasChanges)
        // A new key that is deleted is gone at once.
        model.openForeignKey(for: model.columns[2])
        model.keyDraft.referencedTable = "customers"
        model.keyDraft.referencedColumnsText = "id"
        model.acceptForeignKey()
        #expect(model.changeCount == 1)
        model.openForeignKey(for: model.columns[2])
        model.deleteForeignKey()
        #expect(!model.hasChanges && model.foreignKeys.count == 1)
        // Deleted for real by Commit.
        model.openForeignKey(for: model.columns[1])
        model.deleteForeignKey()
        await model.commit()
        #expect(backend.applied.last == [.dropForeignKey("orders_customer_fk")])
        #expect(model.foreignKeys.isEmpty)
        #expect(model.referenceText(of: model.columns[1]) == "")
    }

    @Test("Cancel keeps the key as it was")
    func cancelled() async {
        let (model, _) = await loaded()
        model.openForeignKey(for: model.columns[1])
        model.keyDraft.name = "other"
        model.keyDraft.onDelete = "SET NULL"
        model.closeForeignKey()
        #expect(model.keyColumn == nil && !model.hasChanges)
        #expect(model.foreignKey(of: model.columns[1])?.value.name == "orders_customer_fk")
    }

    @Test("Where keys cannot change (SQLite), a table that exists keeps its keys; a new table takes them")
    func fixedKeys() async {
        let backend = FakeKeys()
        backend.changesKeys = false
        let (model, _) = await loaded(backend)
        #expect(!model.canChangeForeignKeys)
        model.openForeignKey(for: model.columns[1])
        model.keyDraft.onDelete = "SET NULL"
        model.acceptForeignKey()
        #expect(model.keyColumn == nil && !model.hasChanges)
        model.openForeignKey(for: model.columns[1])
        model.deleteForeignKey()
        #expect(!model.hasChanges)

        let fresh = StructureModel(newTableIn: nil, backend: backend)
        fresh.tableNames = { ["customers"] }
        #expect(fresh.canChangeForeignKeys)
        fresh.tableName = "visits"
        fresh.add()
        fresh.columns[0].name = "customer_id"
        fresh.openForeignKey(for: fresh.columns[0])
        #expect(fresh.keyDraft.name == "visits_customer_id_fkey")
        await fresh.chooseReferencedTable("customers")
        fresh.acceptForeignKey()
        #expect(fresh.changeCount == 3)
        let key = StructureForeignKey(name: "visits_customer_id_fkey", columns: ["customer_id"], referencedTable: "customers", referencedColumns: ["id"])
        #expect(fresh.edits() == [.createTable(columns: [fresh.columns[0].current], indexes: [], foreignKeys: [key])])
        await fresh.commit()
        #expect(backend.tables["visits"]?.foreignKeys == [key])
        #expect(!fresh.isNew && !fresh.hasChanges)
        #expect(fresh.referenceText(of: fresh.columns[0]) == "customers(id)")
    }
}
