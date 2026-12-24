import AppKit
import SwiftUI

/// Something done to a whole table or view from the item list.
public enum ItemAction: Equatable, Sendable {
    case delete(cascade: Bool, ignoreForeignKeys: Bool)
    case truncate(cascade: Bool, restartIdentity: Bool)
    case clone(name: String, withRows: Bool)
    /// The value the next new row gets in the column the server counts up.
    case resetCounter(column: String, next: UInt64)
}

public struct ItemOperationRequest: Equatable, Sendable {
    public let item: SidebarItem
    public let action: ItemAction

    public init(item: SidebarItem, action: ItemAction) {
        self.item = item
        self.action = action
    }
}

/// The tick boxes this kind of database has in the Delete and Truncate windows.
public struct ItemOptions: Equatable, Sendable {
    public var cascade = false
    public var restartIdentity = false
    public var ignoreForeignKeys = false
    /// Only some tables have a counter for their numbers (SQLite).
    public var countsOnRequest = false

    public init(cascade: Bool = false, restartIdentity: Bool = false, ignoreForeignKeys: Bool = false, countsOnRequest: Bool = false) {
        self.cascade = cascade
        self.restartIdentity = restartIdentity
        self.ignoreForeignKeys = ignoreForeignKeys
        self.countsOnRequest = countsOnRequest
    }
}

public enum ItemScript: Sendable { case drop, truncate, selectTop100 }

/// What the item list needs from a database to drop, empty and copy tables.
public protocol ItemManaging: Sendable {
    /// The statements the operations turn into, as text.
    func previewItemOperations(_ operations: [ItemOperationRequest]) throws -> [String]
    func applyItemOperations(_ operations: [ItemOperationRequest]) async throws
    var itemOptions: ItemOptions { get }
    /// A name written the way this database quotes names.
    func quotedName(of item: SidebarItem) -> String
    /// A statement that reads the first 100 rows.
    func selectStatement(for item: SidebarItem) -> String
}

extension ItemManaging {
    public func selectStatement(for item: SidebarItem) -> String { "SELECT * FROM \(quotedName(of: item)) LIMIT 100;" }
}

/// The window that asks before a table is deleted, emptied or copied.
public struct ItemDialog: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case delete, truncate, clone, resetCounter }
    public let kind: Kind
    public let items: [SidebarItem]
    public var item: SidebarItem { items[0] }
}

extension WorkspaceModel {
    /// Whether this kind of database lets tables be dropped, emptied and copied from the list.
    public var managesItems: Bool { itemManager != nil }
    public var itemOptions: ItemOptions { itemManager?.itemOptions ?? ItemOptions() }
    public var hasPendingItemOperations: Bool { !pendingItemOperations.isEmpty }

    /// What waits for Commit for this item, if anything.
    public func pendingAction(for item: SidebarItem) -> ItemAction? {
        pendingItemOperations.first { $0.item.id == item.id }?.action
    }

    public var selectedItem: SidebarItem? {
        sections.flatMap(\.items).first { $0.id == selectedItemID }
    }

    /// Whether "Delete..." works on this item: everything but keys and databases.
    public func canDelete(_ item: SidebarItem) -> Bool {
        managesItems && item.kind != .key && item.kind != .database
    }

    /// The items a menu opened on this one is about: all that are selected, when it is one of them.
    public func items(for item: SidebarItem) -> [SidebarItem] {
        guard selectedItemIDs.count > 1, selectedItemIDs.contains(item.id) else { return [item] }
        return sections.flatMap(\.items).filter { selectedItemIDs.contains($0.id) }
    }

    /// The item behind a row's tag; a row inside a group has the group in front.
    static func itemID(ofTag tag: String) -> String {
        tag.hasPrefix("group:") ? String(tag[tag.index(after: tag.firstIndex(of: "/") ?? tag.startIndex)...]) : tag
    }

    /// The Delete key, ⌘⌫ and ⌥⌫ on what is selected in the list.
    public func askSelected(_ kind: ItemDialog.Kind) {
        ask(kind, for: sections.flatMap(\.items).filter { selectedItemIDs.contains($0.id) })
    }

    public func ask(_ kind: ItemDialog.Kind, for item: SidebarItem) { ask(kind, for: [item]) }

    /// Opens the window for those of the items it can work on: only tables are emptied or copied.
    public func ask(_ kind: ItemDialog.Kind, for asked: [SidebarItem]) {
        let items = asked.filter { canDelete($0) && (kind == .delete || $0.kind == .table) }
        guard let item = items.first else { return }
        dialogCascade = false
        dialogRestartIdentity = false
        dialogIgnoreForeignKeys = false
        cloneWithRows = true
        cloneName = item.name + "_copy"
        nextCounter = "1"
        itemDialogProblem = nil
        itemDialog = ItemDialog(kind: kind, items: items)
    }

    /// The column of a table whose values the server counts up, or why there is none.
    private func counter(of item: SidebarItem) async throws -> String {
        let columns = try await (backend as? StructureEditing)?.definition(table: item.name, schema: item.schema).columns ?? []
        guard let column = columns.first(where: \.isAutoIncrement) else {
            throw ConnectionFailure("No column of \(item.name) counts up by itself.")
        }
        // SQLite keeps a counter only for a table that asks for it.
        if itemManager?.itemOptions.countsOnRequest == true,
           let script = try await (backend as? TableScripting)?.tableScript(table: item.name, schema: item.schema),
           !script.uppercased().contains("AUTOINCREMENT") {
            throw ConnectionFailure("\(item.name) keeps no counter: it was made without AUTOINCREMENT, so SQLite takes the highest number plus one.")
        }
        return column.name
    }

    private func resetCounter(_ dialog: ItemDialog, _ manager: ItemManaging) async {
        do {
            guard let next = UInt64(nextCounter.trimmingCharacters(in: .whitespaces)), next > 0, next <= UInt64(Int64.max) else {
                throw ConnectionFailure("Type a whole number from 1 up.")
            }
            let request = ItemOperationRequest(item: dialog.item, action: .resetCounter(column: try await counter(of: dialog.item), next: next))
            let statements = try manager.previewItemOperations([request])
            itemDialog = nil
            guard await confirmSending(statements) else { return }
            try await manager.applyItemOperations([request])
            log("-- The next row of \(dialog.item.name) gets number \(next)")
        } catch {
            itemDialog = dialog
            itemDialogProblem = error.localizedDescription
        }
    }

    /// OK in the window. Delete and Truncate wait for Commit; a copy is made at once.
    public func confirmItemDialog() async {
        guard let dialog = itemDialog, let manager = itemManager else { return }
        switch dialog.kind {
        case .delete:
            for item in dialog.items { mark(item, .delete(cascade: dialogCascade, ignoreForeignKeys: dialogIgnoreForeignKeys)) }
            itemDialog = nil
        case .truncate:
            for item in dialog.items { mark(item, .truncate(cascade: dialogCascade, restartIdentity: dialogRestartIdentity)) }
            itemDialog = nil
        case .resetCounter:
            await resetCounter(dialog, manager)
        case .clone:
            let name = cloneName.trimmingCharacters(in: .whitespaces)
            let request = ItemOperationRequest(item: dialog.item, action: .clone(name: name, withRows: cloneWithRows))
            do {
                let statements = try manager.previewItemOperations([request])
                itemDialog = nil
                guard await confirmSending(statements) else { return }
                try await manager.applyItemOperations([request])
            } catch {
                itemDialog = dialog
                itemDialogProblem = error.localizedDescription
                return
            }
            log("-- Copied \(dialog.item.name) to \(name)")
            itemDialog = nil
            await reloadItems()
            selectedItemID = sections.flatMap(\.items).first { $0.name == name && $0.kind == .table }?.id ?? selectedItemID
        }
    }

    private func mark(_ item: SidebarItem, _ action: ItemAction) {
        pendingItemOperations.removeAll { $0.item.id == item.id }
        pendingItemOperations.append(ItemOperationRequest(item: item, action: action))
    }

    public func discardItemOperations() {
        pendingItemOperations = []
    }

    public func previewItemOperations() {
        guard let manager = itemManager, hasPendingItemOperations else { return }
        do {
            itemPreview = try manager.previewItemOperations(pendingItemOperations)
        } catch {
            itemProblem = error.localizedDescription
        }
    }

    /// Runs what waits. Tabs of deleted items close; emptied tables are read again.
    public func commitItemOperations() async {
        guard let manager = itemManager, hasPendingItemOperations, !isCommittingItems else { return }
        let operations = pendingItemOperations
        isCommittingItems = true
        defer { isCommittingItems = false }
        if let statements = try? manager.previewItemOperations(operations), !(await confirmSending(statements)) { return }
        do {
            try await manager.applyItemOperations(operations)
        } catch {
            itemProblem = error.localizedDescription
            // On MySQL some statements may have run: the list shows what is there now.
            await reloadItems()
            pendingItemOperations.removeAll { request in !sections.flatMap(\.items).contains { $0.id == request.item.id } }
            return
        }
        pendingItemOperations = []
        for operation in operations {
            switch operation.action {
            case .delete:
                log("-- Deleted \(operation.item.name)")
                for tab in tabs where shows(tab, operation.item) {
                    closeTab(tab.id, discardingChanges: true)
                }
            case .truncate:
                log("-- Truncated \(operation.item.name)")
                for tab in tabs where shows(tab, operation.item) {
                    if let grid = grids[tab.id] { Task { await grid.reloadAfterStructureChange() } }
                }
            case .clone, .resetCounter:
                break
            }
        }
        await reloadItems()
    }

    /// Puts a statement for the item on the clipboard.
    public func copyScript(_ script: ItemScript, for item: SidebarItem) { copyScript(script, for: [item]) }

    public func copyScript(_ script: ItemScript, for items: [SidebarItem]) {
        guard let manager = itemManager else { return }
        let text: String
        switch script {
        case .selectTop100:
            text = items.filter(\.hasRows).map(manager.selectStatement).joined(separator: "\n")
        case .drop:
            text = ((try? manager.previewItemOperations(items.map { ItemOperationRequest(item: $0, action: .delete(cascade: false, ignoreForeignKeys: false)) })) ?? []).joined(separator: "\n")
        case .truncate:
            text = ((try? manager.previewItemOperations(items.filter { $0.kind == .table }.map { ItemOperationRequest(item: $0, action: .truncate(cascade: false, restartIdentity: false)) })) ?? []).joined(separator: "\n")
        }
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedScript = text
    }
}

/// The Delete, Truncate and Clone windows.
struct ItemDialogView: View {
    @Bindable var model: WorkspaceModel
    let dialog: ItemDialog

    var body: some View {
        let options = model.itemOptions
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
                .uiID("itemDialog.title", text: title)
            if isSeveral {
                Text(names)
                    .textSelection(.enabled)
                    .uiID("itemDialog.names", text: names)
            } else if let arguments = dialog.item.arguments, !arguments.isEmpty {
                Text("Takes: \(arguments)")
                    .lineLimit(3)
                    .uiID("itemDialog.arguments", text: arguments)
            }
            Text(explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            switch dialog.kind {
            case .delete:
                if options.cascade {
                    Toggle("Cascade", isOn: $model.dialogCascade)
                        .help("Also delete what depends on it")
                        .uiID("itemDialog.cascade")
                }
                if options.ignoreForeignKeys {
                    Toggle("Ignore foreign key checks", isOn: $model.dialogIgnoreForeignKeys)
                        .uiID("itemDialog.ignoreKeys")
                }
            case .truncate:
                if options.cascade {
                    Toggle("Cascade", isOn: $model.dialogCascade)
                        .help("Also empty the tables that point at this one")
                        .uiID("itemDialog.cascade")
                }
                if options.restartIdentity {
                    Toggle("Restart identity", isOn: $model.dialogRestartIdentity)
                        .help("Start the table's counters from the beginning again")
                        .uiID("itemDialog.restart")
                }
            case .resetCounter:
                HStack {
                    Text("Next value")
                    TextField("Next value", text: $model.nextCounter)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await model.confirmItemDialog() } }
                        .uiID("itemDialog.next")
                }
            case .clone:
                HStack {
                    Text("Clone name")
                    TextField("Clone name", text: $model.cloneName)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await model.confirmItemDialog() } }
                        .uiID("itemDialog.name")
                }
                Toggle(model.tableWord == "Table" ? "Duplicate table content" : "Duplicate the documents", isOn: $model.cloneWithRows)
                    .uiID("itemDialog.withRows")
            }
            if let problem = model.itemDialogProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .uiID("itemDialog.problem", text: problem)
            }
            HStack {
                Spacer()
                Button("Cancel") { model.itemDialog = nil }
                    .keyboardShortcut(.cancelAction)
                    .uiID("itemDialog.cancel")
                Button(dialog.kind == .clone ? "Clone" : dialog.kind == .resetCounter ? "Reset" : "OK") { Task { await model.confirmItemDialog() } }
                    .keyboardShortcut(.defaultAction)
                    .uiID("itemDialog.ok")
            }
        }
        .toggleStyle(.checkbox)
        .padding(18)
        .frame(width: 400)
    }

    private var what: String {
        switch dialog.item.kind {
        case .view: "view"
        case .function: dialog.item.group == "Procedures" ? "procedure" : "function"
        case .sequence: "sequence"
        case .type: "type"
        default: model.tableWord.lowercased()
        }
    }

    private var isSeveral: Bool { dialog.items.count > 1 }

    /// The first few names, one under the other, and how many more there are.
    private var names: String {
        let shown = dialog.items.prefix(8).map { item in
            item.kind == .table ? item.name : "\(item.name) (\(item.group == "Materialized Views" ? "materialized view" : String(item.group.dropLast()).lowercased()))"
        }
        return (shown + (dialog.items.count > 8 ? ["and \(dialog.items.count - 8) more"] : [])).joined(separator: "\n")
    }

    private var word: String { model.tableWord.lowercased() }

    private var title: String {
        switch dialog.kind {
        case .delete where isSeveral: "Delete \(dialog.items.count) items?"
        case .truncate where isSeveral: "Truncate \(dialog.items.count) \(word)s?"
        case .delete: "Delete the \(what) \"\(dialog.item.name)\"?"
        case .truncate: "Truncate the \(word) \"\(dialog.item.name)\"?"
        case .clone: "Clone the \(word) \"\(dialog.item.name)\""
        case .resetCounter: "Reset auto increment of \"\(dialog.item.name)\""
        }
    }

    private var explanation: String {
        switch dialog.kind {
        case .delete: "\(isSeveral ? "They are" : "It is") marked in the list and deleted when you commit (⌘S). Discard (⇧⌘⌫) keeps \(isSeveral ? "them" : "it")."
        case .truncate: "All \(isSeveral ? "their" : "its") \(word == "table" ? "rows" : "documents") are removed when you commit (⌘S). Discard (⇧⌘⌫) keeps them."
        case .resetCounter: "The next new row gets this number. It is set at once. MySQL and MariaDB never go below the highest number in the table."
        case .clone: word == "table" ? "A new table with the same columns is made at once." : "A new collection with the same indexes is made at once."
        }
    }
}
