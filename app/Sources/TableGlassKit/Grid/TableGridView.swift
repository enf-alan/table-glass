import AppKit
import SwiftUI

/// The grid itself: an AppKit table, one column per field, one row per record.
struct TableGridView: NSViewRepresentable {
    let model: TableGridModel
    let style: AppStyle
    /// Read by the parent view, so that this view is updated when they change.
    let revision: Int
    let editRevision: Int
    let columnRequestRevision: Int
    let sorts: [GridSort]
    /// Runs a model action and reloads; the parent owns the task.
    let run: (@escaping @MainActor (TableGridModel) async -> Void) -> Void
    let copy: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> GridWithNumbers {
        let table = GridTableView()
        table.coordinator = context.coordinator
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.headerView = GridHeaderView()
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
        let rowMenu = NSMenu()
        rowMenu.delegate = context.coordinator
        rowMenu.identifier = Coordinator.rowMenuID
        table.menu = rowMenu
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.editClickedCell(_:))
        let headerMenu = NSMenu()
        headerMenu.delegate = context.coordinator
        table.headerView?.menu = headerMenu

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.drawsBackground = false
        context.coordinator.table = table
        let coordinator = context.coordinator
        table.peek = CellPeek(table: table) { [weak coordinator] row, place in coordinator?.peek(row: row, place: place) }
        return GridWithNumbers(scroll: scroll, table: table)
    }

    func updateNSView(_ view: GridWithNumbers, context: Context) {
        let scroll = view.scroll
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let table = coordinator.table else { return }
        table.gridColor = style.ns(.gridSeparator)
        let settings = GridSettings.shared
        let fonts = FontSettings.shared
        let look = Coordinator.Look(style: style, font: fonts.table, rowHeight: fonts.rowHeight)
        if coordinator.look != look {
            let isFirst = coordinator.look == nil, newFont = coordinator.look?.font != look.font
            coordinator.look = look
            if let header = table.headerView as? GridHeaderView {
                header.fill = style.ns(.headerBackground)
                header.ink = style.ns(.headerText)
            }
            table.rowHeight = look.rowHeight
            if !isFirst {
                if newFont { coordinator.fitColumnsAgain() }
                table.reloadData()
            }
        }
        scroll.autohidesScrollers = settings.hidesScrollers
        scroll.scrollerStyle = settings.hidesScrollers ? NSScroller.preferredScrollerStyle : .legacy
        view.showNumbers(
            model.isQueryResult ? settings.numbersResultRows : settings.numbersTableRows, from: model.offset + 1, rows: model.displayRowCount,
            ink: style.ns(.rowNumbers)
        )
        if coordinator.shadesRows != settings.shadesRows {
            coordinator.shadesRows = settings.shadesRows
            table.enumerateAvailableRowViews { view, row in (view as? GridRowView)?.isShaded = settings.shadesRows && row % 2 == 1 }
        }
        if coordinator.shownRevision != revision {
            coordinator.shownRevision = revision
            coordinator.rebuildColumns()
            coordinator.shownEditRevision = editRevision
            table.reloadData()
            table.scrollRowToVisible(0)
        } else if coordinator.shownEditRevision != editRevision {
            // A cell changed, or a row was added or marked: redraw where the user is.
            let grew = table.numberOfRows < model.displayRowCount
            coordinator.shownEditRevision = editRevision
            table.reloadData()
            if grew { table.scrollRowToVisible(model.displayRowCount - 1) }
        }
        if coordinator.shownColumnRequest != columnRequestRevision {
            coordinator.shownColumnRequest = columnRequestRevision
            if let request = model.columnRequest { coordinator.perform(request) }
        }
        coordinator.showSortIndicators()
        if table.selectedRowIndexes != model.selectedRows {
            coordinator.isSyncingSelection = true
            table.selectRowIndexes(model.selectedRows, byExtendingSelection: false)
            coordinator.isSyncingSelection = false
        }
        coordinator.placeBlock()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
        var parent: TableGridView
        weak var table: NSTableView?
        var shownRevision = -1
        var shownEditRevision = -1
        var shownColumnRequest = 0
        static let rowMenuID = NSUserInterfaceItemIdentifier("grid.rowMenu")
        /// The text the cell being edited started with.
        private var editStart: String?
        var isSyncingSelection = false
        var shadesRows = false
        /// What the rows are drawn with; when it changes they are drawn again.
        struct Look: Equatable {
            let style: AppStyle
            let font: NSFont
            let rowHeight: CGFloat
        }
        var look: Look?
        /// True while the columns are put in place, so that this is not taken for the user moving them.
        private var isArranging = false
        /// The width chosen for each column, to tell it from a width the user set.
        private var automaticWidths: [String: CGFloat] = [:]

        init(_ parent: TableGridView) {
            self.parent = parent
        }

        private var model: TableGridModel { parent.model }

        // MARK: Columns

        func rebuildColumns() {
            guard let table else { return }
            isArranging = true
            defer { isArranging = false }
            let layout = model.columnLayout
            let wanted = layout.sorted(model.visibleColumns) { $0.column.name }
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
                if let kept = layout.widths[column.name] {
                    tableColumn.width = kept
                } else {
                    tableColumn.width = widths[id] ?? Self.width(for: column, index: index, rows: model.rows)
                    automaticWidths[id] = tableColumn.width
                }
                tableColumn.headerCell = GridHeaderCell(textCell: column.name)
                table.addTableColumn(tableColumn)
            }
        }

        /// With another font the columns whose width the user did not set fit their text again.
        func fitColumnsAgain() {
            guard let table else { return }
            isArranging = true
            defer { isArranging = false }
            for tableColumn in table.tableColumns where automaticWidths[tableColumn.identifier.rawValue] == tableColumn.width {
                guard let index = columnIndex(tableColumn), index < model.columns.count else { continue }
                tableColumn.width = Self.width(for: model.columns[index], index: index, rows: model.rows)
                automaticWidths[tableColumn.identifier.rawValue] = tableColumn.width
            }
        }

        /// What a cell's text is, for its colour.
        private func ink(row: Int, column: Int, value: GridValue?, isLink: Bool) -> ThemeColor {
            if value?.isPlaceholder ?? true { return .placeholderText }
            if let table, let window = table.window, !window.isKeyWindow, table.selectedRowIndexes.contains(row) { return .inactiveSelectionText }
            if isLink { return .foreignKeyText }
            if case .binary = value { return .iconCellText }
            if model.valueChoices(column: column) != nil { return .dropdownText }
            let type = model.columns[column].typeName.lowercased()
            return type.hasPrefix("date") || type.hasPrefix("time") || type == "year" ? .dateText : .cellText
        }

        /// What the header menu and the Columns button ask for.
        func perform(_ request: TableGridModel.ColumnRequest) {
            guard let table else { return }
            isArranging = true
            defer { isArranging = false }
            switch request {
            case .fitToContent:
                // Every column as wide as its widest value on this page, also past the usual 320 points.
                var layout = model.columnLayout
                for tableColumn in table.tableColumns {
                    guard let index = columnIndex(tableColumn) else { continue }
                    let fitted = Self.width(for: model.columns[index], index: index, rows: model.rows, most: 900, sample: 300)
                    tableColumn.width = fitted
                    // Asked for by the user, so it is remembered like a width they dragged.
                    automaticWidths[tableColumn.identifier.rawValue] = nil
                    layout.widths[tableColumn.title] = Double(tableColumn.width)
                }
                model.columnLayout = layout
            case .resetPositions:
                // Back to the order of the table.
                model.columnLayout.order = []
                let wanted = model.visibleColumns.map { "c\($0.index)|\($0.column.name)" }
                for (position, id) in wanted.enumerated() {
                    let current = table.column(withIdentifier: NSUserInterfaceItemIdentifier(id))
                    if current >= 0, current != position { table.moveColumn(current, toColumn: position) }
                }
            case .row(let row):
                guard row >= 0, row < table.numberOfRows else { return }
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                table.scrollRowToVisible(row)
            case .cell(let row, let name):
                guard row >= 0, row < table.numberOfRows else { return }
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                table.scrollRowToVisible(row)
                if let position = table.tableColumns.firstIndex(where: { $0.title == name }) { table.scrollColumnToVisible(position) }
                refreshFocus()
            case .jump(let name):
                guard let position = table.tableColumns.firstIndex(where: { $0.title == name }) else { return }
                table.scrollColumnToVisible(position)
                // The header blinks so the eye finds the column.
                table.headerView?.setNeedsDisplay(table.headerView?.headerRect(ofColumn: position) ?? .zero)
                table.highlightedTableColumn = table.tableColumns[position]
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak table] in table?.highlightedTableColumn = nil }
            }
        }

        func tableViewColumnDidMove(_ notification: Notification) {
            defer { placeBlock() }
            guard !isArranging, let table else { return }
            // Hidden columns are not in the table; they go after the shown ones, in their own order.
            let shown = table.tableColumns.map(\.title)
            model.columnLayout.order = shown + model.columns.map(\.name).filter { !shown.contains($0) }
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            placeBlock()
            guard !isArranging, let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn else { return }
            model.columnLayout.widths[column.title] = Double(column.width)
        }

        /// A width that fits the header and the first rows, between 60 and 320 points.
        private static func width(for column: GridColumn, index: Int, rows: [[GridValue]], most: CGFloat = 320, sample: Int = 60) -> CGFloat {
            let font = FontSettings.shared.table
            func measure(_ text: String, _ font: NSFont) -> CGFloat {
                (String(text.prefix(sample)) as NSString).size(withAttributes: [.font: font]).width
            }
            // The header also holds the order arrow.
            var widest = measure(column.name, .systemFont(ofSize: 12, weight: .medium)) + 26
            for row in rows.prefix(100) where index < row.count {
                widest = max(widest, measure(row[index].display, font) + 14)
            }
            return min(max(widest.rounded(.up), 60), most)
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

        func numberOfRows(in tableView: NSTableView) -> Int { model.displayRowCount }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let index = columnIndex(tableColumn), row < model.displayRowCount, index < model.columns.count else { return nil }
            let id = NSUserInterfaceItemIdentifier("cell")
            let cell: GridCellView
            if let reused = tableView.makeView(withIdentifier: id, owner: nil) as? GridCellView {
                cell = reused
            } else {
                cell = GridCellView()
                cell.identifier = id
                let label = NSTextField(labelWithString: "")
                label.lineBreakMode = .byTruncatingTail
                label.maximumNumberOfLines = 1
                label.cell?.usesSingleLineMode = true
                label.translatesAutoresizingMaskIntoConstraints = false
                label.delegate = self
                label.focusRingType = .none
                cell.wantsLayer = true
                cell.addSubview(label)
                cell.textField = label
                // The arrow of a foreign key cell: a click opens the row it points at.
                let follow = NSButton(image: NSImage(systemSymbolName: "arrow.right.circle.fill", accessibilityDescription: "Open the referenced row") ?? NSImage(), target: self, action: #selector(followClicked(_:)))
                follow.isBordered = false
                follow.imageScaling = .scaleProportionallyDown
                follow.toolTip = "Open the referenced row"
                follow.translatesAutoresizingMaskIntoConstraints = false
                follow.setAccessibilityIdentifier("grid.follow")
                cell.addSubview(follow)
                cell.follow = follow
                cell.textTrailing = label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2)
                NSLayoutConstraint.activate([
                    label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    cell.textTrailing!,
                    label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    follow.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -1),
                    follow.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    follow.widthAnchor.constraint(equalToConstant: 15),
                    follow.heightAnchor.constraint(equalToConstant: 15),
                ])
            }
            let pointsSomewhere = model.reference(row: row, column: index) != nil
            cell.follow?.isHidden = !pointsSomewhere
            // Quiet, so that a column of arrows does not shout over the values.
            cell.follow?.contentTintColor = parent.style.ns(.cellArrows)
            cell.textTrailing?.constant = pointsSomewhere ? -19 : -2
            let value = model.displayValue(row: row, column: index)
            // One line in the cell; the whole value is in the row detail panel.
            let text = (model.geometryText(row: row, column: index) ?? value?.display ?? "DEFAULT").prefix(300).replacingOccurrences(of: "\n", with: " ")
            let font = look?.font ?? FontSettings.shared.table
            cell.textField?.font = font
            cell.textField?.stringValue = text
            let foreground = parent.style.ns(ink(row: row, column: index, value: value, isLink: pointsSomewhere))
            let state = model.rowState(row)
            cell.textField?.textColor = foreground
            // Editing starts with a double-click (or Return), not with a slow second click.
            cell.textField?.isEditable = false
            cell.textField?.isSelectable = false
            cell.textField?.attributedStringValue = state == .deleted
                ? NSAttributedString(string: text, attributes: [.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: foreground.withAlphaComponent(0.6 * foreground.alphaComponent), .font: font])
                : NSAttributedString(string: text, attributes: [.foregroundColor: foreground, .font: font])
            // A changed cell is tinted until Commit or Discard.
            cell.layer?.backgroundColor = model.isChanged(row: row, column: index) ? parent.style.ns(.modifiedCell).cgColor
                : model.find.isShown && model.find.matchedCells.contains(GridSearch.Match(row: row, column: index)) ? NSColor.systemOrange.withAlphaComponent(0.25).cgColor : nil
            frame(cell, current: framesCells && tableView.selectedRowIndexes.contains(row) && model.selectedColumns.contains(index))
            return cell
        }

        // MARK: The current cell

        /// The current cell of each selected row has a thin frame in the accent colour.
        private func frame(_ cell: GridCellView, current: Bool) {
            cell.layer?.borderWidth = current ? 1.5 : 0
            cell.layer?.borderColor = current ? parent.style.ns(.cellBorder).cgColor : nil
            cell.layer?.cornerRadius = current ? 3 : 0
        }

        /// The frame around the selected cells, while their rows follow each other.
        let blockView = CellBlockView()
        /// Rows picked here and there with ⌘ have a frame on each cell instead.
        private var framesCells: Bool { (table?.selectedRowIndexes.rangeView.count ?? 0) > 1 }

        /// Puts the frame where the selected cells are now.
        func placeBlock() {
            guard let table else { return }
            let columns = model.selectedColumns
            let places = table.tableColumns.indices.filter { columnIndex(table.tableColumns[$0]).map(columns.contains) ?? false }
            guard !framesCells, let first = table.selectedRowIndexes.first, let last = table.selectedRowIndexes.last, last < table.numberOfRows,
                  let left = places.first, let right = places.last
            else {
                blockView.isHidden = true
                return
            }
            if blockView.superview !== table { table.addSubview(blockView) }
            let from = table.frameOfCell(atColumn: left, row: first), to = table.frameOfCell(atColumn: right, row: last)
            blockView.show(from.union(to), colour: parent.style.ns(.cellBorder), handles: model.blockSize != nil)
        }

        /// Dragging over cells, or a corner of the block: the block follows the pointer until the button is up.
        func dragBlock(from start: (row: Int, column: Int), with event: NSEvent) {
            guard let table, let window = table.window else { return }
            NSEvent.startPeriodicEvents(afterDelay: 0.2, withPeriod: 0.05)
            defer { NSEvent.stopPeriodicEvents() }
            var latest = event
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]) {
                if next.type == .leftMouseUp { break }
                if next.type == .leftMouseDragged { latest = next }
                table.autoscroll(with: latest)
                let point = table.convert(latest.locationInWindow, from: nil)
                let last = table.rect(ofRow: table.numberOfRows - 1).maxY
                let row = table.row(at: NSPoint(x: table.bounds.minX + 1, y: min(max(point.y, 0), last - 1)))
                let right = table.rect(ofColumn: table.numberOfColumns - 1).maxX
                let place = table.column(at: NSPoint(x: min(max(point.x, 0), right - 1), y: 1))
                guard row >= 0, place >= 0, let column = columnIndex(table.tableColumns[place]) else { continue }
                pick(from: start, to: (row, column))
            }
        }

        /// Selects a block and shows it at once: SwiftUI's update comes after the mouse button is up.
        func pick(from start: (row: Int, column: Int), to end: (row: Int, column: Int)) {
            guard let table else { return }
            anchorRow = start.row
            let before = (model.selectedColumns, table.selectedRowIndexes)
            model.selectBlock(from: start, to: end)
            guard before != (model.selectedColumns, model.selectedRows) else { return }
            isSyncingSelection = true
            table.selectRowIndexes(model.selectedRows, byExtendingSelection: false)
            isSyncingSelection = false
            refreshFocus()
        }

        /// The row a block started from; ⇧↑ and ⇧↓ move the other end.
        private var anchorRow: Int?

        func stretchRows(by step: Int) {
            guard let table, let first = table.selectedRowIndexes.first, let last = table.selectedRowIndexes.last, !framesCells else { return }
            let anchor = anchorRow == last ? last : first
            let end = min(max((anchor == last ? first : last) + step, 0), table.numberOfRows - 1)
            anchorRow = anchor
            model.selectedRows = IndexSet(integersIn: min(anchor, end)...max(anchor, end))
            isSyncingSelection = true
            table.selectRowIndexes(model.selectedRows, byExtendingSelection: false)
            isSyncingSelection = false
            refreshFocus()
            table.scrollRowToVisible(end)
        }

        /// The corner of the block opposite to the one that is dragged.
        func fixedCorner(_ dragged: CellBlockView.Corner) -> (row: Int, column: Int)? {
            guard let table, let first = table.selectedRowIndexes.first, let last = table.selectedRowIndexes.last,
                  let left = model.selectedColumns.first, let right = model.selectedColumns.last
            else { return nil }
            return dragged == .last ? (first, left) : (last, right)
        }

        func column(at place: Int) -> Int? {
            guard let table, table.tableColumns.indices.contains(place) else { return nil }
            return columnIndex(table.tableColumns[place])
        }

        /// ⇧← and ⇧→ make the block wider or narrower at the side away from the current cell.
        func stretchBlock(by step: Int) {
            guard let table, let current = model.currentColumn else { return moveFocus(by: step) }
            let end = model.blockEnd ?? current
            guard let place = table.tableColumns.firstIndex(where: { columnIndex($0) == end }) else { return }
            let next = min(max(place + step, 0), table.numberOfColumns - 1)
            guard let column = column(at: next) else { return }
            model.extendBlock(to: column)
            refreshFocus()
            table.scrollColumnToVisible(next)
        }

        /// Draws the frames again after the selection or the current column changed.
        func refreshFocus() {
            guard let table else { return }
            placeBlock()
            let current = framesCells ? model.selectedColumns : []
            table.enumerateAvailableRowViews { rowView, row in
                let selected = table.selectedRowIndexes.contains(row)
                for tableColumn in 0..<table.numberOfColumns {
                    guard let cell = rowView.view(atColumn: tableColumn) as? GridCellView else { continue }
                    self.frame(cell, current: selected && (self.columnIndex(table.tableColumns[tableColumn]).map(current.contains) ?? false))
                }
            }
        }

        /// Makes the cell's column the current one.
        func focus(tableColumn: Int) {
            guard let table, tableColumn >= 0, tableColumn < table.numberOfColumns else { return }
            model.focusedColumn = columnIndex(table.tableColumns[tableColumn])
            refreshFocus()
        }

        /// The current column's place in the table, if it is shown.
        var focusedTableColumn: Int? {
            guard let table, let current = model.currentColumn else { return nil }
            return table.tableColumns.firstIndex { columnIndex($0) == current }
        }

        /// ← and → move the current cell along the row.
        func moveFocus(by step: Int) {
            guard let table, table.numberOfColumns > 0 else { return }
            let next = min(max((focusedTableColumn ?? (step > 0 ? -1 : table.numberOfColumns)) + step, 0), table.numberOfColumns - 1)
            focus(tableColumn: next)
            table.scrollColumnToVisible(next)
        }

        // MARK: Quick Look

        private var quickPopover: NSPopover?

        /// What the pointer finds on a cell: its JSON, beautified.
        func peek(row: Int, place: Int) -> NSViewController? {
            guard let table, let index = columnIndex(table.tableColumns[place]), quickPopover?.isShown != true, row < model.displayRowCount,
                  let value = model.displayValue(row: row, column: index), !value.isPlaceholder, let text = PrettyJSON.text(value.copyText)
            else { return nil }
            return NSHostingController(rootView: JSONPeek(text: text, style: parent.style, width: 480))
        }

        /// Opens the Quick Look Editor under a cell: the whole value, in a view that suits it.
        /// "Add a file...": asks for a file and puts its content in the cell.
        func addFile(row: Int, column: Int) {
            #if DEBUG
            if let url = DebugDriver.panelURL() {
                model.setFile(url, row: row, column: column)
                return
            }
            #endif
            let panel = NSOpenPanel()
            panel.title = "Add a file"
            panel.prompt = "Add"
            panel.message = "The file's content becomes the value of \(model.columns[column].name)."
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            guard panel.runModal() == .OK, let url = panel.url else { return }
            model.setFile(url, row: row, column: column)
        }

        func quickLook(row: Int, tableColumn: Int) {
            guard let table, row >= 0, row < table.numberOfRows, tableColumn >= 0, tableColumn < table.numberOfColumns,
                  let index = columnIndex(table.tableColumns[tableColumn])
            else { return }
            quickPopover?.close()
            if !table.selectedRowIndexes.contains(row) {
                table.selectRowIndexes([row], byExtendingSelection: false)
                model.selectedRows = table.selectedRowIndexes
            }
            focus(tableColumn: tableColumn)
            let column = model.columns[index]
            let lock = model.readOnlyReason ?? (model.rowState(row) == .deleted ? "The row is marked for deletion." : nil)
            let look = QuickLookModel(
                column: column.name, typeName: column.typeName, rowNumber: row + 1,
                value: model.displayValue(row: row, column: index), lockReason: lock
            ) { [weak model] text in
                model?.setText(text, row: row, column: index)
            }
            let popover = NSPopover()
            popover.behavior = .semitransient
            popover.contentViewController = NSHostingController(rootView: QuickLookView(
                model: look, inWindow: false,
                openInWindow: { [weak popover] in
                    popover?.close()
                    QuickLookWindows.show(look)
                },
                close: { [weak popover] in popover?.close() }
            ))
            table.scrollRowToVisible(row)
            table.scrollColumnToVisible(tableColumn)
            open(popover, under: tableColumn, row: row)
            quickPopover = popover
            model.closePopover = { [weak popover] in
                guard let popover, popover.isShown else { return false }
                popover.close()
                return true
            }
        }

        // MARK: Clipboard

        func copySelectedCells(as format: GridCopyFormat = .plainText) {
            do {
                if let text = try model.selectedCellsText(as: format) {
                    parent.copy(text)
                } else {
                    model.editProblem = "Click a cell first, or drag over several: these cells are what gets copied."
                }
            } catch {
                model.editProblem = error.localizedDescription
            }
        }

        private var clipboard: String? { NSPasteboard.general.string(forType: .string) }

        func pasteRows() {
            guard let text = clipboard, !text.isEmpty else {
                model.editProblem = "The clipboard holds no text to paste."
                return
            }
            model.pasteRows(text)
            if let table, let last = model.selectedRows.last, last < table.numberOfRows { table.scrollRowToVisible(last) }
        }

        func pasteToSelectedCells() {
            guard let text = clipboard, !text.isEmpty else {
                model.editProblem = "The clipboard holds no text to paste."
                return
            }
            model.pasteToSelectedCells(text)
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let id = NSUserInterfaceItemIdentifier("row")
            let view = tableView.makeView(withIdentifier: id, owner: nil) as? GridRowView ?? GridRowView()
            view.identifier = id
            view.style = parent.style
            view.state = model.rowState(row)
            view.isShaded = shadesRows && row % 2 == 1
            return view
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncingSelection, let table else { return }
            model.selectedRows = table.selectedRowIndexes
            refreshFocus()
        }

        func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
            guard let name = columnName(tableColumn) else { return }
            parent.run { await $0.cycleSort(name) }
        }

        @objc func followClicked(_ sender: NSButton) {
            guard let table else { return }
            let row = table.row(for: sender), tableColumn = table.column(for: sender)
            guard row >= 0, tableColumn >= 0, let index = columnIndex(table.tableColumns[tableColumn]) else { return }
            model.follow(row: row, column: index)
        }

        // MARK: Editing

        /// A double-click on a cell (or Return on a row) edits it in place.
        @objc func editClickedCell(_ sender: Any?) {
            guard let table, table.clickedRow >= 0, table.clickedColumn >= 0 else { return }
            beginEdit(row: table.clickedRow, tableColumn: table.clickedColumn)
        }

        func beginEdit(row: Int, tableColumn: Int) {
            if let reason = model.readOnlyReason {
                model.editProblem = reason
                return
            }
            guard let table, row < table.numberOfRows, tableColumn < table.numberOfColumns,
                  let index = columnIndex(table.tableColumns[tableColumn]), !model.refusedAsFixed(index), model.canEdit(row: row, column: index),
                  let cell = table.view(atColumn: tableColumn, row: row, makeIfNecessary: true) as? NSTableCellView,
                  let field = cell.textField
            else { return }
            if !table.selectedRowIndexes.contains(row) {
                table.selectRowIndexes([row], byExtendingSelection: false)
            }
            let start = model.editText(row: row, column: index)
            editStart = start
            field.isEditable = true
            field.stringValue = start
            field.textColor = NSColor(parent.style.foreground.color)
            table.window?.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let table, let field = notification.object as? NSTextField else { return }
            field.isEditable = false
            let row = table.row(for: field), tableColumn = table.column(for: field)
            let start = editStart
            editStart = nil
            let movement = notification.userInfo?["NSTextMovement"] as? Int
            let cancelled = movement == NSTextMovement.cancel.rawValue
            if row >= 0, tableColumn >= 0, let index = columnIndex(table.tableColumns[tableColumn]), !cancelled, field.stringValue != start {
                model.setText(field.stringValue, row: row, column: index)
            } else if row >= 0, tableColumn >= 0 {
                // Nothing changed: put the cell back as it was drawn.
                table.reloadData(forRowIndexes: [row], columnIndexes: [tableColumn])
            }
            table.window?.makeFirstResponder(table)
            // Tab goes on to the next cell of the row, ⇧Tab to the one before.
            let step = movement == NSTextMovement.tab.rawValue ? 1 : movement == NSTextMovement.backtab.rawValue ? -1 : 0
            guard step != 0, row >= 0, tableColumn >= 0 else { return }
            // The changed cell is drawn here, so that the update after this one does not draw over the new edit.
            shownEditRevision = model.editRevision
            table.reloadData(forRowIndexes: [row], columnIndexes: IndexSet(0..<table.numberOfColumns))
            var next = tableColumn + step
            while next >= 0, next < table.numberOfColumns {
                if let index = columnIndex(table.tableColumns[next]), model.canEdit(row: row, column: index) {
                    let target = next
                    DispatchQueue.main.async { [weak self, weak table] in
                        guard let self, let table, row < table.numberOfRows, target < table.numberOfColumns else { return }
                        self.focus(tableColumn: target)
                        table.scrollColumnToVisible(target)
                        self.beginEdit(row: row, tableColumn: target)
                    }
                    return
                }
                next += step
            }
        }

        /// Esc in a cell leaves it unchanged.
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                control.abortEditing()
                if let table, let field = control as? NSTextField {
                    field.isEditable = false
                    editStart = nil
                    let row = table.row(for: field), column = table.column(for: field)
                    if row >= 0, column >= 0 { table.reloadData(forRowIndexes: [row], columnIndexes: [column]) }
                    table.window?.makeFirstResponder(table)
                }
                return true
            }
            return false
        }

        /// The clicked row joins the action when it is outside the selection.
        private func selectClickedRow() {
            guard let table, table.clickedRow >= 0, !table.selectedRowIndexes.contains(table.clickedRow) else { return }
            table.selectRowIndexes([table.clickedRow], byExtendingSelection: false)
            model.selectedRows = table.selectedRowIndexes
        }

        // MARK: Menus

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

        /// "Set Value" of a cell.
        private func valueMenu(row: Int, column index: Int) -> NSMenu {
            let values = NSMenu()
            values.autoenablesItems = false
            func add(_ title: String, enabled: Bool, _ action: @escaping @MainActor () -> Void) {
                let item = ClosureMenuItem(title: title, run: action)
                item.isEnabled = enabled
                values.addItem(item)
            }
            let canSet = model.canEdit(row: row, column: index)
            add("EMPTY", enabled: canSet) { self.model.setValue(.text(""), row: row, column: index) }
            values.addItem(.separator())
            add("NULL", enabled: canSet) { self.model.setValue(.null, row: row, column: index) }
            add("DEFAULT", enabled: canSet && model.rowState(row) == .inserted) { self.model.setValue(nil, row: row, column: index) }
            if let now = model.now(column: index) {
                add("NOW()", enabled: canSet) { self.model.setValue(now, row: row, column: index) }
            }
            if let choices = model.valueChoices(column: index) {
                values.addItem(.separator())
                for choice in choices { add(choice.display, enabled: canSet) { self.model.setValue(choice, row: row, column: index) } }
            }
            if let parts = DateText.parts(ofType: model.columns[index].typeName) {
                values.addItem(.separator())
                add("Date Picker...", enabled: canSet) { self.pickDate(row: row, column: index, parts: parts) }
            }
            values.addItem(.separator())
            add("Add a file...", enabled: model.canSetFile(row: row, column: index)) { self.addFile(row: row, column: index) }
            if case .binary(let data)? = model.displayValue(row: row, column: index), !data.isEmpty {
                add("Save as...", enabled: true) {
                    do {
                        try BinaryKind.save(data, name: self.model.columns[index].name)
                    } catch {
                        self.model.editProblem = "The file could not be saved: \(error.localizedDescription)"
                    }
                }
            }
            if model.canSetFile(row: row, column: index), model.holdsBytes(column: index) {
                add("Edit hex...", enabled: true) { self.editHex(row: row, column: index) }
            }
            return values
        }

        /// "Set Value > Date Picker...": a calendar under the cell.
        func pickDate(row: Int, column index: Int, parts: DateText.Parts) {
            let column = model.columns[index]
            let value = model.displayValue(row: row, column: index)
            let zoned = DateText.hasZone(type: column.typeName)
            show(DatePickerForm(name: column.name, zoned: zoned, start: DateText(value?.isPlaceholder ?? true ? "" : value!.copyText, parts: parts, zoned: zoned)) { [weak self] text in
                self?.quickPopover?.close()
                if let text { self?.model.setText(text, row: row, column: index) }
            }, row: row, column: index)
        }

        /// "Set Value > Edit hex...": the bytes of a binary cell as text to type in.
        func editHex(row: Int, column index: Int) {
            var data = Data()
            if case .binary(let bytes)? = model.displayValue(row: row, column: index) { data = bytes }
            guard data.count <= HexEditForm.limit else {
                model.editProblem = "The value has \(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)); as hex up to \(HexEditForm.limit / 1024) KB can be edited. \"Save as...\" and \"Add a file...\" take any size."
                return
            }
            show(HexEditForm(model: HexEditModel(name: model.columns[index].name, data: data)) { [weak self] new in
                self?.quickPopover?.close()
                if let new { self?.model.setValue(.binary(new), row: row, column: index) }
            }, row: row, column: index)
        }

        /// The size is set first: a popover that only learns it once it is open stands away from the cell.
        private func open(_ popover: NSPopover, under place: Int, row: Int) {
            guard let table, let cell = table.view(atColumn: place, row: row, makeIfNecessary: true) else { return }
            if let form = popover.contentViewController?.view { popover.contentSize = form.fittingSize }
            popover.show(relativeTo: cell.bounds, of: cell, preferredEdge: cell.isFlipped ? .maxY : .minY)
        }

        private func show(_ form: some View, row: Int, column index: Int) {
            guard let table, let place = table.tableColumns.firstIndex(where: { columnIndex($0) == index }), row < table.numberOfRows else { return }
            quickPopover?.close()
            let popover = NSPopover()
            popover.behavior = .semitransient
            popover.contentViewController = NSHostingController(rootView: form)
            table.scrollRowToVisible(row)
            table.scrollColumnToVisible(place)
            open(popover, under: place, row: row)
            quickPopover = popover
        }

        /// ⌥Return and ⌥-click: the "Set Value" menu under the cell.
        func popUpValueMenu(row: Int, tableColumn: Int) {
            guard let table, row >= 0, row < table.numberOfRows, tableColumn >= 0, tableColumn < table.numberOfColumns,
                  let index = columnIndex(table.tableColumns[tableColumn])
            else { return }
            if let reason = model.readOnlyReason {
                model.editProblem = reason
                return
            }
            let frame = table.frameOfCell(atColumn: tableColumn, row: row)
            valueMenu(row: row, column: index).popUp(positioning: nil, at: NSPoint(x: frame.minX, y: frame.maxY), in: table)
        }

        /// The menu of a cell, built for the cell under the pointer.
        private func buildRowMenu(_ menu: NSMenu) {
            guard let table else { return }
            let row = table.clickedRow
            let index = table.clickedColumn >= 0 ? columnIndex(table.tableColumns[table.clickedColumn]) : nil
            func add(_ title: String, to target: NSMenu = menu, enabled: Bool = true, _ action: @escaping @MainActor () -> Void) {
                let item = ClosureMenuItem(title: title, run: action)
                item.isEnabled = enabled
                target.addItem(item)
            }
            menu.autoenablesItems = false
            /// A function TablePlus has here that is not built yet: in its place, greyed out.
            func later(_ title: String, to target: NSMenu = menu, key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) {
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: key)
                item.keyEquivalentModifierMask = modifiers
                item.isEnabled = false
                target.addItem(item)
            }
            func shortcut(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command) {
                menu.items.last?.keyEquivalent = key
                menu.items.last?.keyEquivalentModifierMask = modifiers
            }
            func submenu(_ title: String, _ items: NSMenu, enabled: Bool = true) {
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.submenu = items
                item.isEnabled = enabled
                menu.addItem(item)
            }
            let onCell = row >= 0 && index != nil
            // The cell under the pointer becomes the current one, as with a click; inside the block the block stays.
            if onCell, let index, !(table.selectedRowIndexes.contains(row) && model.selectedColumns.contains(index)) { focus(tableColumn: table.clickedColumn) }
            let hasRows = row >= 0 || !table.selectedRowIndexes.isEmpty
            let editable = model.isEditable
            add("Quick Look Editor", enabled: onCell) { self.quickLook(row: row, tableColumn: table.clickedColumn) }
            shortcut("\r")
            let values = onCell ? index.map { valueMenu(row: row, column: $0) } ?? NSMenu() : NSMenu()
            submenu("Set Value", values, enabled: onCell)
            menu.addItem(.separator())
            add("Refresh") { self.parent.run { await $0.reload() } }
            shortcut("r", [.command, .option])
            menu.addItem(.separator())
            add("Paste", enabled: editable) { self.pasteRows() }
            shortcut("v")
            add("Paste to Selected Cells", enabled: editable && onCell) {
                self.selectClickedRow()
                self.pasteToSelectedCells()
            }
            shortcut("v", [.command, .shift])
            add("Add Row", enabled: editable) { self.model.addRow() }
            shortcut("i")
            add("Duplicate", enabled: editable && hasRows) {
                self.selectClickedRow()
                self.model.duplicateSelectedRows()
            }
            shortcut("d")
            menu.addItem(.separator())
            add("Copy Rows", enabled: hasRows) {
                self.selectClickedRow()
                self.copyRows(nil)
            }
            shortcut("c")
            /// The formats, grouped as TablePlus groups them.
            func formats(_ run: ((GridCopyFormat) -> Void)?) -> NSMenu {
                let forms = NSMenu()
                forms.autoenablesItems = false
                for format in GridCopyFormat.allCases {
                    if [.json, .markdown, .csv, .insert].contains(format) { forms.addItem(.separator()) }
                    if let run {
                        add(format.rawValue, to: forms, enabled: hasRows) { run(format) }
                    } else {
                        later(format.rawValue, to: forms)
                    }
                }
                return forms
            }
            submenu("Copy Rows As", formats { format in
                self.selectClickedRow()
                do {
                    if let text = try self.model.copyText(as: format) { self.parent.copy(text) }
                } catch {
                    self.model.editProblem = error.localizedDescription
                }
            }, enabled: hasRows)
            add("Copy Selected Cells", enabled: onCell) {
                self.selectClickedRow()
                self.copySelectedCells()
            }
            shortcut("c", [.command, .shift])
            submenu("Copy Selected Cells As", formats { format in
                self.selectClickedRow()
                self.copySelectedCells(as: format)
            }, enabled: onCell)
            if let index {
                let name = model.columns[index].name
                add("Copy All Column Values") {
                    if let text = self.model.columnValuesText(name) { self.parent.copy(text) }
                }
            } else {
                later("Copy All Column Values")
            }
            menu.addItem(.separator())
            let quick = NSMenu()
            quick.autoenablesItems = false
            if onCell, let index, !model.isQueryResult {
                let name = model.columns[index].name
                let groups = QuickFilter.choices(column: name, value: model.displayValue(row: row, column: index) ?? nil)
                for (at, group) in groups.enumerated() {
                    if at > 0 { quick.addItem(.separator()) }
                    for choice in group {
                        add(choice.title, to: quick) { self.parent.run { await $0.quickFilter(column: name, choice.op, value: choice.value) } }
                    }
                }
            }
            submenu("Quick Filter", quick, enabled: quick.numberOfItems > 0)
            menu.addItem(.separator())
            let imports = NSMenu()
            imports.autoenablesItems = false
            for kind in [ImportKind.csv, .json] {
                add(kind.rawValue, to: imports, enabled: model.onImport != nil) { self.model.onImport?(kind) }
            }
            imports.addItem(.separator())
            add(ImportKind.sqlDump.rawValue, to: imports, enabled: model.onImport != nil) { self.model.onImport?(.sqlDump) }
            submenu("Import", imports, enabled: model.onImport != nil)
            add("Export current page...", enabled: table.numberOfRows > 0) { self.model.startExport(.page) }
            menu.addItem(.separator())
            for action in model.rowActions {
                add(action.title, enabled: hasRows) {
                    self.selectClickedRow()
                    action.run()
                }
            }
            add("Delete", enabled: editable && hasRows) {
                self.selectClickedRow()
                self.model.deleteSelectedRows()
            }
            shortcut("\u{8}", [])
        }

        /// The header's menu, built for the column under the pointer.
        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            if menu.identifier == Self.rowMenuID {
                buildRowMenu(menu)
                return
            }
            guard let table, let header = table.headerView, let event = NSApp.currentEvent ?? nil else { return }
            let point = header.convert(event.locationInWindow, from: nil)
            let at = header.column(at: point)
            guard at >= 0, let name = columnName(table.tableColumns[at]) else { return }
            func add(_ title: String, to target: NSMenu = menu, _ action: @escaping @MainActor () -> Void) {
                let item = ClosureMenuItem(title: title, run: action)
                target.addItem(item)
            }
            func add(_ title: String, to target: NSMenu = menu, enabled: Bool, _ action: @escaping @MainActor () -> Void) {
                let item = ClosureMenuItem(title: title, run: action)
                item.isEnabled = enabled
                target.addItem(item)
            }
            menu.autoenablesItems = false
            add("Copy name") { self.parent.copy(name) }
            menu.addItem(.separator())
            add("Filter with column", enabled: !model.isQueryResult) { self.model.startFilter(on: name) }
            add("Hide this column", enabled: model.visibleColumns.count > 1) { self.model.hideColumn(name) }
            menu.addItem(.separator())
            add("Expand columns to fit the content") { self.model.fitColumnsToContent() }
            add("Reset column positions") { self.model.resetColumnPositions() }
            add("Show all columns", enabled: !model.hiddenColumns.isEmpty) { self.model.showAllColumns() }
            menu.addItem(.separator())
            add("Sort Ascending") { self.parent.run { await $0.setSort(name, descending: false) } }
            add("Sort Descending") { self.parent.run { await $0.setSort(name, descending: true) } }
            let multi = NSMenu()
            add("Ascending", to: multi) { self.parent.run { await $0.setSort(name, descending: false, adding: true) } }
            add("Descending", to: multi) { self.parent.run { await $0.setSort(name, descending: true, adding: true) } }
            let multiItem = NSMenuItem(title: "Sort multiple Columns", action: nil, keyEquivalent: "")
            multiItem.submenu = multi
            menu.addItem(multiItem)
            menu.addItem(.separator())
            add("Remove sort", enabled: model.sort(of: name) != nil) { self.parent.run { await $0.removeSort(name) } }
        }
    }
}

/// A cell of the grid: its text, and the arrow of a foreign key.
final class GridCellView: NSTableCellView {
    var follow: NSButton?
    var textTrailing: NSLayoutConstraint?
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
    var peek: CellPeek?
    private var pointerArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if pointerArea == nil {
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
            addTrackingArea(area)
            pointerArea = area
        }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        peek?.moved(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        peek?.left()
    }

    override func scrollWheel(with event: NSEvent) {
        peek?.close()
        super.scrollWheel(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        peek?.close()
        super.rightMouseDown(with: event)
    }

    override func reloadData() {
        peek?.close()
        super.reloadData()
    }

    @objc func copy(_ sender: Any?) {
        coordinator?.copyRows(sender)
    }

    /// Edit > Copy Selected Cells (⇧⌘C)
    @objc func copySelectedCells(_ sender: Any?) {
        coordinator?.copySelectedCells()
    }

    /// Edit > Paste (⌘V): the clipboard's lines as new rows.
    @objc func paste(_ sender: Any?) {
        coordinator?.pasteRows()
    }

    /// Edit > Paste to Selected Cells (⇧⌘V)
    @objc func pasteToSelectedCells(_ sender: Any?) {
        coordinator?.pasteToSelectedCells()
    }

    @objc func undo(_ sender: Any?) { coordinator?.parent.model.undo() }
    @objc func redo(_ sender: Any?) { coordinator?.parent.model.redo() }

    /// ⌘↩ while the grid has the keyboard: the Quick Look Editor of the current cell.
    /// Asked before the menus, where ⌘↩ is "Run Current Query" for the editor.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.type == .keyDown, modifiers == .command, event.keyCode == 36, window?.firstResponder === self,
           let coordinator, let row = selectedRowIndexes.first {
            coordinator.quickLook(row: row, tableColumn: coordinator.focusedTableColumn ?? 0)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// A click with the middle button opens the cell's Quick Look Editor.
    override func otherMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point), tableColumn = column(at: point)
        guard event.buttonNumber == 2, row >= 0, tableColumn >= 0, let coordinator else {
            super.otherMouseDown(with: event)
            return
        }
        coordinator.quickLook(row: row, tableColumn: tableColumn)
    }

    /// A click on a cell makes it the current one.
    override func mouseDown(with event: NSEvent) {
        peek?.close()
        let point = convert(event.locationInWindow, from: nil)
        let tableColumn = column(at: point)
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.clickCount == 1, modifiers.isEmpty, let coordinator, let corner = coordinator.blockView.corner(at: point), let fixed = coordinator.fixedCorner(corner) {
            coordinator.dragBlock(from: fixed, with: event)
            return
        }
        if event.clickCount == 1, let coordinator, case let row = row(at: point), row >= 0, let column = coordinator.column(at: tableColumn),
           modifiers.isEmpty || modifiers == .shift {
            window?.makeFirstResponder(self)
            var start = (row: row, column: column)
            // ⇧-click: the block from the cell that was current to this one.
            if modifiers == .shift, let first = selectedRowIndexes.first, let last = selectedRowIndexes.last {
                start = (row < first ? last : first, coordinator.parent.model.currentColumn ?? column)
            }
            coordinator.pick(from: start, to: (row, column))
            coordinator.dragBlock(from: start, with: event)
            return
        }
        if row(at: point) >= 0, tableColumn >= 0 {
            coordinator?.focus(tableColumn: tableColumn)
            if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .option {
                coordinator?.popUpValueMenu(row: row(at: point), tableColumn: tableColumn)
                return
            }
        } else if event.clickCount == 2, point.y > (numberOfRows > 0 ? rect(ofRow: numberOfRows - 1).maxY : 0), let model = coordinator?.parent.model, model.isEditable {
            // A double-click in the empty space under the rows adds one.
            model.addRow()
            return
        }
        super.mouseDown(with: event)
        coordinator?.refreshFocus()
    }

    override func cancelOperation(_ sender: Any?) {
        deselectAll(sender)
    }

    /// ⌘→ and ⌘← turn the page; ⌘↑ and ⌘↓ go to the first and last row.
    /// A closed tab takes the grid off the window; the keyboard must not stay with it,
    /// or the window stops reacting to clicks elsewhere.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        peek?.close()
        if newWindow == nil, let window, let responder = window.firstResponder as? NSView, responder === self || responder.isDescendant(of: self) {
            window.makeFirstResponder(nil)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    /// Off the window the grid takes no keyboard: a closing sheet would otherwise hand it back
    /// to the grid of a tab that is already closed.
    override var acceptsFirstResponder: Bool { window != nil }

    override func keyDown(with event: NSEvent) {
        peek?.close()
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers.isEmpty, event.keyCode == 49 {
            // Space: the row detail sidebar.
            NSApp.sendAction(#selector(AppCommands.toggleRightSidebar(_:)), to: nil, from: self)
            return
        }
        if modifiers == .option, event.keyCode == 36, let coordinator, let row = selectedRowIndexes.first {
            coordinator.popUpValueMenu(row: row, tableColumn: coordinator.focusedTableColumn ?? 0)
            return
        }
        if modifiers.isEmpty, let coordinator, !selectedRowIndexes.isEmpty {
            // Delete marks the selected rows; Return edits the first visible cell of the row.
            if event.keyCode == 51 || event.keyCode == 117 {
                coordinator.parent.model.deleteSelectedRows()
                return
            }
            if event.keyCode == 36, let row = selectedRowIndexes.first, numberOfColumns > 0 {
                coordinator.beginEdit(row: row, tableColumn: coordinator.focusedTableColumn ?? 0)
                return
            }
            if event.keyCode == 123 || event.keyCode == 124 {
                coordinator.moveFocus(by: event.keyCode == 124 ? 1 : -1)
                return
            }
        }
        if modifiers == .shift, event.keyCode == 123 || event.keyCode == 124, let coordinator, !selectedRowIndexes.isEmpty {
            coordinator.stretchBlock(by: event.keyCode == 124 ? 1 : -1)
            return
        }
        if modifiers == .shift, event.keyCode == 125 || event.keyCode == 126, let coordinator, selectedRowIndexes.rangeView.count == 1 {
            coordinator.stretchRows(by: event.keyCode == 125 ? 1 : -1)
            return
        }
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
        if let model = coordinator?.parent.model {
            switch item.action {
            case #selector(undo(_:)): return model.canUndo
            case #selector(redo(_:)): return model.canRedo
            case #selector(copySelectedCells(_:)):
                return !selectedRowIndexes.isEmpty && model.currentColumn != nil
            case #selector(paste(_:)):
                return model.isEditable
            case #selector(pasteToSelectedCells(_:)):
                return model.isEditable && !selectedRowIndexes.isEmpty && model.currentColumn != nil
            default:
                break
            }
        }
        return super.validateUserInterfaceItem(item)
    }
}

/// A row whose selection is a soft tint of the style's accent colour, the same as in the sidebar.
final class GridRowView: NSTableRowView {
    var style = AppStyle.standardDark {
        didSet { if style != oldValue { needsDisplay = true } }
    }

    /// A row to be deleted is red, a new row green, until Commit or Discard.
    var state = TableGridModel.RowState.normal {
        didSet { if state != oldValue { needsDisplay = true } }
    }

    /// Every second row, when Preferences > Table says so.
    var isShaded = false {
        didSet { if isShaded != oldValue { needsDisplay = true } }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        style.ns(isShaded ? .evenRow : .oddRow).setFill()
        bounds.fill(using: .sourceOver)
        let colour: NSColor? = switch state {
        case .normal: nil
        case .deleted: style.ns(.deletedRow)
        case .inserted: style.ns(.insertedRow)
        }
        if let colour {
            colour.setFill()
            bounds.fill(using: .sourceOver)
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        style.ns(isInFront ? .cellSelection : .selectedInactive).setFill()
        bounds.fill(using: .sourceOver)
    }

    /// Whether the window is the one in use; the selection is quieter in the others.
    private var isInFront: Bool { window?.isKeyWindow ?? true }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.removeObserver(self, name: name, object: nil)
            if let newWindow { center.addObserver(self, selector: #selector(windowChanged), name: name, object: newWindow) }
        }
    }

    @objc private func windowChanged(_ notification: Notification) {
        guard isSelected else { return }
        needsDisplay = true
        // Its text has a colour of its own while the window is not the one in use. A cell being edited is left alone.
        guard let table = superview as? NSTableView, !(window?.firstResponder is NSTextView) else { return }
        let row = table.row(for: self)
        if row >= 0 { table.reloadData(forRowIndexes: [row], columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns)) }
    }

    // Keeps the text in the style's own colour on a selected row.
    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// The column headers in the theme's colours.
final class GridHeaderView: NSTableHeaderView {
    var fill = NSColor.clear { didSet { needsDisplay = true } }
    var ink = NSColor.headerTextColor { didSet { needsDisplay = true } }
}

final class GridHeaderCell: NSTableHeaderCell {
    override func draw(withFrame frame: NSRect, in view: NSView) {
        if let header = view as? GridHeaderView, header.fill.alphaComponent > 0 {
            header.fill.setFill()
            frame.fill(using: .sourceOver)
        }
        super.draw(withFrame: frame, in: view)
    }

    override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        guard let header = view as? GridHeaderView else { return super.drawInterior(withFrame: frame, in: view) }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let look: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: header.ink, .paragraphStyle: style]
        let text = stringValue as NSString
        let height = text.size(withAttributes: look).height
        text.draw(in: NSRect(x: frame.minX + 6, y: frame.midY - height / 2, width: max(0, frame.width - 22), height: height), withAttributes: look)
    }
}

/// The scrolling grid, with room for the line numbers at its left.
final class GridWithNumbers: NSView {
    let scroll: NSScrollView
    private let numbers: RowNumbers

    init(scroll: NSScrollView, table: NSTableView) {
        self.scroll = scroll
        numbers = RowNumbers(table: table)
        super.init(frame: .zero)
        numbers.isHidden = true
        addSubview(numbers)
        addSubview(scroll)
        // The numbers move with the rows.
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func scrolled(_ notification: Notification) { if !numbers.isHidden { numbers.needsDisplay = true } }

    func showNumbers(_ shown: Bool, from first: Int, rows: Int, ink: NSColor) {
        numbers.first = first
        numbers.ink = ink
        numbers.isHidden = !shown
        numbers.needsDisplay = true
        let wanted = shown ? RowNumbers.width(for: first + max(rows, 1) - 1) : 0
        if wanted != numbers.frame.width {
            numbers.frame.size.width = wanted
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        let width = numbers.isHidden ? 0 : numbers.frame.width
        numbers.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        scroll.frame = NSRect(x: width, y: 0, width: max(0, bounds.width - width), height: bounds.height)
    }
}

/// The line numbers at the left of the rows. They count on from page to page.
private final class RowNumbers: NSView {
    var first = 1
    var ink = NSColor.secondaryLabelColor
    private weak var table: NSTableView?
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)

    init(table: NSTableView) {
        self.table = table
        super.init(frame: .zero)
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    static func width(for last: Int) -> CGFloat {
        ((String(last) as NSString).size(withAttributes: [.font: font]).width + 14).rounded(.up)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let table, let clip = table.enclosingScrollView?.contentView else { return }
        // Not beside the header, which the rows scroll under.
        let top = table.headerView.map { convert($0.bounds, from: $0).maxY } ?? 0
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top)).clip()
        let rows = table.rows(in: clip.documentVisibleRect)
        for row in rows.location..<(rows.location + rows.length) {
            let text = String(first + row) as NSString
            let look: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: ink]
            let size = text.size(withAttributes: look)
            let frame = convert(table.rect(ofRow: row), from: table)
            text.draw(at: NSPoint(x: bounds.width - size.width - 6, y: frame.midY - size.height / 2), withAttributes: look)
        }
    }
}
