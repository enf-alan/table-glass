import AppKit
import SwiftUI

/// The grid itself: an AppKit table, one column per field, one row per record.
struct TableGridView: NSViewRepresentable {
    let model: TableGridModel
    let style: AppStyle
    /// Read by the parent view, so that this view is updated when they change.
    let revision: Int
    let sorts: [GridSort]
    /// Runs a model action and reloads; the parent owns the task.
    let run: (@escaping @MainActor (TableGridModel) async -> Void) -> Void
    let copy: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = GridTableView()
        table.coordinator = context.coordinator
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.headerView = NSTableHeaderView()
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = .clear
        table.gridStyleMask = [.solidVerticalGridLineMask, .solidHorizontalGridLineMask]
        table.rowHeight = 22
        table.intercellSpacing = NSSize(width: 8, height: 0)
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.allowsColumnResizing = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.style = .plain
        table.setAccessibilityIdentifier("grid.table")
        table.menu = context.coordinator.rowMenu()
        let headerMenu = NSMenu()
        headerMenu.delegate = context.coordinator
        table.headerView?.menu = headerMenu

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        context.coordinator.table = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let table = coordinator.table else { return }
        table.gridColor = NSColor(style.foreground.color).withAlphaComponent(0.12)
        if coordinator.shownRevision != revision {
            coordinator.shownRevision = revision
            coordinator.rebuildColumns()
            table.reloadData()
            table.scrollRowToVisible(0)
        }
        coordinator.showSortIndicators()
        if table.selectedRowIndexes != model.selectedRows {
            coordinator.isSyncingSelection = true
            table.selectRowIndexes(model.selectedRows, byExtendingSelection: false)
            coordinator.isSyncingSelection = false
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        var parent: TableGridView
        weak var table: NSTableView?
        var shownRevision = -1
        var isSyncingSelection = false
        /// The width chosen for each column, to tell it from a width the user set.
        private var automaticWidths: [String: CGFloat] = [:]

        init(_ parent: TableGridView) {
            self.parent = parent
        }

        private var model: TableGridModel { parent.model }

        // MARK: Columns

        func rebuildColumns() {
            guard let table else { return }
            let wanted = model.visibleColumns
            let existing = table.tableColumns.map(\.identifier.rawValue)
            if existing == wanted.map({ "c\($0.index)|\($0.column.name)" }) {
                // Columns still at the width chosen for them grow to fit the new rows; a width the user set stays.
                for (tableColumn, (index, column)) in zip(table.tableColumns, wanted)
                where automaticWidths[tableColumn.identifier.rawValue] == tableColumn.width {
                    let fitted = Self.width(for: column, index: index, rows: model.rows)
                    if fitted > tableColumn.width {
                        tableColumn.width = fitted
                        automaticWidths[tableColumn.identifier.rawValue] = fitted
                    }
                }
                return
            }
            let widths = Dictionary(table.tableColumns.map { ($0.identifier.rawValue, $0.width) }, uniquingKeysWith: { a, _ in a })
            for column in table.tableColumns { table.removeTableColumn(column) }
            for (index, column) in wanted {
                let id = "c\(index)|\(column.name)"
                let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
                tableColumn.title = column.name
                tableColumn.headerToolTip = column.typeName.isEmpty ? column.name : "\(column.name) · \(column.typeName)"
                tableColumn.minWidth = 40
                tableColumn.maxWidth = 2000
                tableColumn.width = widths[id] ?? Self.width(for: column, index: index, rows: model.rows)
                automaticWidths[id] = tableColumn.width
                table.addTableColumn(tableColumn)
            }
        }

        /// A width that fits the header and the first rows, between 60 and 320 points.
        private static func width(for column: GridColumn, index: Int, rows: [[GridValue]]) -> CGFloat {
            let font = NSFont.systemFont(ofSize: 12)
            func measure(_ text: String, _ font: NSFont) -> CGFloat {
                (String(text.prefix(60)) as NSString).size(withAttributes: [.font: font]).width
            }
            // The header also holds the order arrow.
            var widest = measure(column.name, .systemFont(ofSize: 12, weight: .medium)) + 26
            for row in rows.prefix(100) where index < row.count {
                widest = max(widest, measure(row[index].display, font) + 14)
            }
            return min(max(widest.rounded(.up), 60), 320)
        }

        private func columnIndex(_ tableColumn: NSTableColumn?) -> Int? {
            guard let raw = tableColumn?.identifier.rawValue, raw.hasPrefix("c"),
                  let bar = raw.firstIndex(of: "|")
            else { return nil }
            return Int(raw[raw.index(after: raw.startIndex)..<bar])
        }

        private func columnName(_ tableColumn: NSTableColumn?) -> String? {
            columnIndex(tableColumn).flatMap { $0 < model.columns.count ? model.columns[$0].name : nil }
        }

        func showSortIndicators() {
            guard let table else { return }
            for tableColumn in table.tableColumns {
                let sort = columnName(tableColumn).flatMap { model.sort(of: $0) }
                let image = sort.map { NSImage(named: $0.descending ? "NSDescendingSortIndicator" : "NSAscendingSortIndicator") } ?? nil
                table.setIndicatorImage(image, in: tableColumn)
            }
        }

        // MARK: Rows

        func numberOfRows(in tableView: NSTableView) -> Int { model.rows.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let index = columnIndex(tableColumn), row < model.rows.count, index < model.rows[row].count else { return nil }
            let id = NSUserInterfaceItemIdentifier("cell")
            let cell: NSTableCellView
            if let reused = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView {
                cell = reused
            } else {
                cell = NSTableCellView()
                cell.identifier = id
                let label = NSTextField(labelWithString: "")
                label.lineBreakMode = .byTruncatingTail
                label.maximumNumberOfLines = 1
                label.cell?.usesSingleLineMode = true
                label.font = .systemFont(ofSize: 12)
                label.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(label)
                cell.textField = label
                NSLayoutConstraint.activate([
                    label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                    label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
            }
            let value = model.rows[row][index]
            // One line in the cell; the whole value is in the row detail panel.
            let text = value.display.prefix(300).replacingOccurrences(of: "\n", with: " ")
            cell.textField?.stringValue = text
            let foreground = NSColor(parent.style.foreground.color)
            cell.textField?.textColor = value.isPlaceholder ? foreground.withAlphaComponent(0.42) : foreground
            return cell
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let id = NSUserInterfaceItemIdentifier("row")
            let view = tableView.makeView(withIdentifier: id, owner: nil) as? GridRowView ?? GridRowView()
            view.identifier = id
            view.tint = NSColor(parent.style.accent.color)
            return view
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncingSelection, let table else { return }
            model.selectedRows = table.selectedRowIndexes
        }

        func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
            guard let name = columnName(tableColumn) else { return }
            parent.run { await $0.cycleSort(name) }
        }

        // MARK: Menus

        func rowMenu() -> NSMenu {
            let menu = NSMenu()
            menu.addItem(withTitle: "Refresh", action: #selector(refresh(_:)), keyEquivalent: "").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Copy Rows", action: #selector(copyRows(_:)), keyEquivalent: "").target = self
            return menu
        }

        @objc func refresh(_ sender: Any?) {
            parent.run { await $0.reload() }
        }

        @objc func copyRows(_ sender: Any?) {
            guard let table else { return }
            // A right-click on a row outside the selection acts on that row.
            if table.clickedRow >= 0, !table.selectedRowIndexes.contains(table.clickedRow) {
                table.selectRowIndexes([table.clickedRow], byExtendingSelection: false)
            }
            if let text = model.copyText() {
                parent.copy(text)
            }
        }

        /// The header's menu, built for the column under the pointer.
        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let table, let header = table.headerView, let event = NSApp.currentEvent ?? nil else { return }
            let point = header.convert(event.locationInWindow, from: nil)
            let at = header.column(at: point)
            guard at >= 0, let name = columnName(table.tableColumns[at]) else { return }
            func add(_ title: String, to target: NSMenu = menu, _ action: @escaping @MainActor () -> Void) {
                let item = ClosureMenuItem(title: title, run: action)
                target.addItem(item)
            }
            add("Sort Ascending") { self.parent.run { await $0.setSort(name, descending: false) } }
            add("Sort Descending") { self.parent.run { await $0.setSort(name, descending: true) } }
            let multi = NSMenu()
            add("Ascending", to: multi) { self.parent.run { await $0.setSort(name, descending: false, adding: true) } }
            add("Descending", to: multi) { self.parent.run { await $0.setSort(name, descending: true, adding: true) } }
            let multiItem = NSMenuItem(title: "Sort multiple Columns", action: nil, keyEquivalent: "")
            multiItem.submenu = multi
            menu.addItem(multiItem)
            if model.sort(of: name) != nil {
                add("Remove sort") { self.parent.run { await $0.removeSort(name) } }
            }
            menu.addItem(.separator())
            add("Filter with column") { self.model.startFilter(on: name) }
            menu.addItem(.separator())
            if model.visibleColumns.count > 1 {
                add("Hide this column") { self.model.hideColumn(name) }
            }
            if !model.hiddenColumns.isEmpty {
                add("Show all columns") { self.model.showAllColumns() }
            }
            menu.addItem(.separator())
            add("Copy column name") { self.parent.copy(name) }
        }
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(title: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire(_:)), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @MainActor @objc private func fire(_ sender: Any?) {
        run()
    }
}

/// The table with the grid's own keys: ⌘C copies the selected rows, Esc clears the selection.
final class GridTableView: NSTableView {
    weak var coordinator: TableGridView.Coordinator?

    @objc func copy(_ sender: Any?) {
        coordinator?.copyRows(sender)
    }

    override func cancelOperation(_ sender: Any?) {
        deselectAll(sender)
    }

    /// ⌘→ and ⌘← turn the page; ⌘↑ and ⌘↓ go to the first and last row.
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers == .command, let coordinator else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 124: coordinator.parent.run { await $0.nextPage() }
        case 123: coordinator.parent.run { await $0.previousPage() }
        case 126 where numberOfRows > 0:
            selectRowIndexes([0], byExtendingSelection: false)
            scrollRowToVisible(0)
        case 125 where numberOfRows > 0:
            selectRowIndexes([numberOfRows - 1], byExtendingSelection: false)
            scrollRowToVisible(numberOfRows - 1)
        default: super.keyDown(with: event)
        }
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) {
            return !selectedRowIndexes.isEmpty
        }
        return super.validateUserInterfaceItem(item)
    }
}

/// A row whose selection is a soft tint of the style's accent colour, the same as in the sidebar.
final class GridRowView: NSTableRowView {
    var tint = NSColor.controlAccentColor {
        didSet { if tint != oldValue { needsDisplay = true } }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        tint.withAlphaComponent(0.26).setFill()
        bounds.fill()
    }

    // Keeps the text in the style's own colour on a selected row.
    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}
