import AppKit
import SwiftUI

/// Objects and arrays on several indented lines, in whatever column they are.
@MainActor
enum PrettyJSON {
    /// Longer values stay as they are: reading them would hold up the window.
    static let longest = 2_000_000
    /// Views ask again at each drawing.
    private static let cache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 60
        return cache
    }()

    /// `nil` for text that is no JSON object or array, or an empty one.
    static func text(_ raw: String) -> String? {
        guard raw.utf8.count <= longest, let start = raw.utf8.first(where: { !isSpace($0) }), let end = raw.utf8.last(where: { !isSpace($0) }),
              (start == UInt8(ascii: "{") && end == UInt8(ascii: "}")) || (start == UInt8(ascii: "[") && end == UInt8(ascii: "]"))
        else { return nil }
        if let known = cache.object(forKey: raw as NSString) { return known.length == 0 ? nil : known as String }
        let node = try? JSONTree.parse(raw)
        let pretty = node.map { $0.children.isEmpty ? "" : JSONTree.text($0, pretty: true) } ?? ""
        cache.setObject(pretty as NSString, forKey: raw as NSString)
        return pretty.isEmpty ? nil : pretty
    }

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }

    /// How high the lines are, as far as `most`.
    static func height(_ text: String, width: CGFloat, most: CGFloat) -> CGFloat {
        let font = FontSettings.font(EditorFont.chosen.family, size: EditorSettings.shared.fontSize, monospaced: true)
        // More text than this fills the space in any case.
        let start = String(text.prefix(12_000))
        let box = (start as NSString).boundingRect(
            with: NSSize(width: max(width - 26, 60), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]
        )
        return min(ceil(box.height) + 24, most)
    }
}

/// What a cell shows while the pointer rests on it.
struct JSONPeek: View {
    /// No more than this is coloured and shown.
    static let longest = 200_000
    let text: String
    let style: AppStyle
    let width: CGFloat

    var body: some View {
        let shown = text.count > Self.longest ? String(text.prefix(Self.longest)) + "\n…" : text
        SQLTextView(
            text: .constant(shown), selection: .constant(NSRange()), style: style, backslashEscapes: true, sql: false,
            fontSize: EditorSettings.shared.fontSize, fonts: .chosen, identifier: "grid.peek.text", readOnly: true, marksBrackets: false
        )
        .frame(width: width, height: PrettyJSON.height(shown, width: width, most: 420))
        .background(style[.contentBackground])
        .uiID("grid.peek", text: String(shown.prefix(400)))
    }
}

/// Opens the JSON of the cell the pointer rests on, and closes it when the pointer leaves the cell and what it opened.
@MainActor
final class CellPeek {
    #if DEBUG
    /// The click driver's pointer: the real one is somewhere else.
    static var drivenPointer: NSPoint?
    static var pointer: NSPoint { drivenPointer ?? NSEvent.mouseLocation }
    #else
    static var pointer: NSPoint { NSEvent.mouseLocation }
    #endif

    private weak var table: NSTableView?
    private let content: (_ row: Int, _ place: Int) -> NSViewController?
    private var cell: (row: Int, place: Int)?
    private var popover: NSPopover?
    private var waiting: Task<Void, Never>?

    init(table: NSTableView, content: @escaping (_ row: Int, _ place: Int) -> NSViewController?) {
        self.table = table
        self.content = content
    }

    func moved(to point: NSPoint) {
        guard let table else { return }
        let row = table.row(at: point), place = table.column(at: point)
        guard row >= 0, place >= 0 else { return left() }
        if let cell, cell == (row, place) { return }
        // On the way into the open popover the pointer may touch the next row.
        if popover != nil { return }
        cell = (row, place)
        waiting?.cancel()
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            self?.open()
        }
    }

    /// The pointer left the table. An open popover looks after itself.
    func left() {
        guard popover == nil else { return }
        close()
    }

    func close() {
        waiting?.cancel()
        waiting = nil
        cell = nil
        popover?.close()
        popover = nil
    }

    private func open() {
        guard let table, let window = table.window, window.isKeyWindow, window.attachedSheet == nil, NSEvent.pressedMouseButtons == 0, table.currentEditor() == nil,
              !(window.firstResponder is NSTextView && (window.firstResponder as? NSView)?.isDescendant(of: table) == true),
              let cell, cell.row < table.numberOfRows, cell.place < table.numberOfColumns, area(cell).contains(Self.pointer),
              let view = table.view(atColumn: cell.place, row: cell.row, makeIfNecessary: false), let controller = content(cell.row, cell.place)
        else { return }
        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.contentViewController = controller
        popover.contentSize = controller.view.fittingSize
        // The keyboard stays where it is.
        let responder = window.firstResponder
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: view.isFlipped ? .maxY : .minY)
        if !window.isKeyWindow { window.makeKey() }
        if window.firstResponder !== responder { window.makeFirstResponder(responder) }
        self.popover = popover
        waiting = Task { [weak self] in
            var outside = 0
            while !Task.isCancelled, let self, self.popover === popover {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                // Twice in a row: the pointer may cross the gap between the cell and the popover.
                outside = self.holdsPointer(popover, cell) ? 0 : outside + 1
                if outside >= 3 { return self.close() }
            }
        }
    }

    private func holdsPointer(_ popover: NSPopover, _ cell: (row: Int, place: Int)) -> Bool {
        guard popover.isShown, let table, table.window?.isVisible == true, cell.row < table.numberOfRows, cell.place < table.numberOfColumns else { return false }
        if NSEvent.pressedMouseButtons != 0, popover.contentViewController?.view.window?.isKeyWindow == true { return true }
        let own = popover.contentViewController?.view.window?.frame ?? .null
        return own.insetBy(dx: -4, dy: -4).contains(Self.pointer) || area(cell).contains(Self.pointer)
    }

    /// The cell on the screen, as far as it is scrolled into view.
    private func area(_ cell: (row: Int, place: Int)) -> NSRect {
        guard let table, let window = table.window else { return .null }
        let seen = table.rect(ofRow: cell.row).intersection(table.rect(ofColumn: cell.place)).intersection(table.visibleRect)
        return seen.isNull ? .null : window.convertToScreen(table.convert(seen, to: nil))
    }
}
