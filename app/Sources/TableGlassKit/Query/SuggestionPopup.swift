import AppKit

/// The list of suggestions under the caret. It never takes the keyboard: the editor keeps it and tells the list what to do.
@MainActor
final class SuggestionPopup: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private var panel: NSPanel?
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private(set) var items: [String] = []
    /// A click on a row.
    var onPick: ((String) -> Void)?

    static let rowHeight: CGFloat = 22
    static let visibleRows = 10

    var isVisible: Bool { panel?.isVisible == true }

    var selected: String? {
        items.indices.contains(table.selectedRow) ? items[table.selectedRow] : nil
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        let back = NSVisualEffectView()
        back.material = .menu
        back.state = .active
        back.wantsLayer = true
        back.layer?.cornerRadius = 8
        back.layer?.masksToBounds = true
        panel.contentView = back

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.backgroundColor = .clear
        table.style = .plain
        table.allowsEmptySelection = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.refusesFirstResponder = true
        table.setAccessibilityIdentifier("query.suggestions")

        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.frame = back.bounds.insetBy(dx: 0, dy: 4)
        scroll.autoresizingMask = [.width, .height]
        back.addSubview(scroll)
        return panel
    }

    /// Shows the list under `anchor` (a rectangle on the screen: the word being typed), or above it when there is no room below.
    func show(_ items: [String], under anchor: NSRect, in window: NSWindow, font: NSFont) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        // A list that changed starts at its first row again; the same list keeps the row that was picked.
        let row = items == self.items ? max(table.selectedRow, 0) : 0
        self.items = items
        self.font = font
        table.reloadData()
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)

        let widest = items.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let width = min(max(widest + 36, 180), 460)
        let height = CGFloat(min(items.count, Self.visibleRows)) * Self.rowHeight + 8
        var origin = NSPoint(x: anchor.minX - 10, y: anchor.minY - height - 2)
        if let screen = window.screen?.visibleFrame {
            if origin.y < screen.minY { origin.y = anchor.maxY + 2 }
            origin.x = min(max(origin.x, screen.minX), screen.maxX - width)
        }
        panel.appearance = window.effectiveAppearance
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            // A child of the editor's window: it moves with it and is never in front of another app.
            window.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
    }

    private var font = NSFont.systemFont(ofSize: 13)

    func hide() {
        guard let panel, panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    /// Moves the selection; past an end it goes round to the other.
    func move(by step: Int) {
        guard !items.isEmpty else { return }
        let row = (max(table.selectedRow, 0) + step + items.count) % items.count
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func clicked() {
        if items.indices.contains(table.clickedRow) {
            onPick?(items[table.clickedRow])
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let made = NSTableCellView()
            made.identifier = id
            let label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            made.addSubview(label)
            made.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: made.leadingAnchor, constant: 10),
                label.trailingAnchor.constraint(equalTo: made.trailingAnchor, constant: -10),
                label.centerYAnchor.constraint(equalTo: made.centerYAnchor),
            ])
            return made
        }()
        cell.textField?.stringValue = items[row]
        cell.textField?.font = font
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SuggestionRow()
    }
}

/// The picked row keeps its strong colour although the list does not have the keyboard.
private final class SuggestionRow: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set {}
    }
}
