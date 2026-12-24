import AppKit

/// The block of selected cells: the selected rows and one or more columns side by side.
extension TableGridModel {
    /// The selected cells' columns from the left, as they stand on the screen.
    public var selectedColumns: [Int] {
        guard let current = currentColumn else { return [] }
        guard let end = blockEnd else { return [current] }
        let shown = shownColumnOrder
        guard let from = shown.firstIndex(of: current), let to = shown.firstIndex(of: end) else { return [current] }
        return Array(shown[min(from, to)...max(from, to)])
    }

    /// The shown columns in the order of the screen: the user may have dragged them.
    var shownColumnOrder: [Int] {
        columnLayout.sorted(visibleColumns) { $0.column.name }.map(\.index)
    }

    /// Stretches the block from the current cell to a column. The rows are the selected ones.
    public func extendBlock(to column: Int) {
        guard currentColumn != nil, shownColumnOrder.contains(column) else { return }
        blockEnd = column == currentColumn ? nil : column
    }

    /// A block given by two of its corners; the first is the cell it started from.
    public func selectBlock(from: (row: Int, column: Int), to: (row: Int, column: Int)) {
        guard displayRowCount > 0 else { return }
        let last = displayRowCount - 1
        focusedColumn = from.column
        extendBlock(to: to.column)
        let rows = min(max(min(from.row, to.row), 0), last)...min(max(from.row, to.row, 0), last)
        if selectedRows != IndexSet(integersIn: rows) { selectedRows = IndexSet(integersIn: rows) }
    }

    /// How many cells the block has, when it is more than one cell.
    public var blockSize: (rows: Int, columns: Int)? {
        let columns = selectedColumns.count, rows = selectedRows.count
        return columns > 0 && rows * columns > 1 ? (rows, columns) : nil
    }
}

/// The frame around a block of cells, with a round handle at two of its corners. It takes no clicks itself:
/// the table asks where the handles are.
final class CellBlockView: NSView {
    private let first = NSView(), last = NSView()
    static let handle: CGFloat = 9

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.zPosition = 10
        layer?.borderWidth = 1.5
        layer?.cornerRadius = 3
        layer?.masksToBounds = false
        for dot in [first, last] {
            dot.wantsLayer = true
            dot.layer?.cornerRadius = Self.handle / 2
            dot.layer?.borderWidth = 1
            dot.layer?.borderColor = NSColor.white.cgColor
            addSubview(dot)
        }
        setAccessibilityIdentifier("grid.block")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ rect: NSRect, colour: NSColor, handles: Bool) {
        frame = rect
        isHidden = false
        layer?.borderColor = colour.cgColor
        layer?.backgroundColor = handles ? colour.withAlphaComponent(0.08).cgColor : nil
        let half = Self.handle / 2
        first.frame = NSRect(x: -half + 1, y: -half + 1, width: Self.handle, height: Self.handle)
        last.frame = NSRect(x: rect.width - half - 1, y: rect.height - half - 1, width: Self.handle, height: Self.handle)
        for dot in [first, last] {
            dot.isHidden = !handles
            dot.layer?.backgroundColor = colour.cgColor
        }
    }

    enum Corner { case first, last }

    /// The handle under a point of the table, with room around it for the pointer.
    func corner(at point: NSPoint) -> Corner? {
        guard !isHidden, !first.isHidden else { return nil }
        func near(_ x: CGFloat, _ y: CGFloat) -> Bool { abs(point.x - x) <= 6 && abs(point.y - y) <= 6 }
        if near(frame.maxX, frame.maxY) { return .last }
        return near(frame.minX, frame.minY) ? .first : nil
    }
}
