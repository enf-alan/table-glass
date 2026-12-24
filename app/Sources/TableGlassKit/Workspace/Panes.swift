import AppKit
import SwiftUI

// Two panes side by side in one workspace. Every tab belongs to a pane; the pane with the keyboard is the active one,
// and all commands work on its tab. A pane is there as long as it has a tab.

extension WorkspaceModel {
    public var isSplit: Bool { tabs.contains { $0.pane == 1 } }

    public func tabs(in pane: Int) -> [WorkspaceTab] { tabs.filter { $0.pane == pane } }

    /// The tab a pane shows.
    public func shownTab(in pane: Int) -> WorkspaceTab? {
        let inside = tabs(in: pane)
        if let selected = inside.first(where: { $0.id == selectedTabID }) { return selected }
        return inside.first { $0.id == restingTabID } ?? inside.last
    }

    /// The tabs beside the one in front, itself included.
    public var activeTabs: [WorkspaceTab] { tabs(in: activePane) }

    /// Keeps the pane numbers right after tabs came or went: with one pane left, it is pane 0.
    func settlePanes() {
        if !isSplit {
            if activePane != 0 { activePane = 0 }
            if restingTabID != nil { restingTabID = nil }
        } else if !tabs.contains(where: { $0.pane == 0 }) {
            var moved = tabs
            for index in moved.indices { moved[index].pane = 0 }
            tabs = moved
        }
    }

    /// The tab in front changed: its pane becomes the active one, and the pane that was left remembers its tab.
    func followSelection(from old: UUID?) {
        guard let tab = selectedTab, tab.pane != activePane else { return }
        if let old, tabs.contains(where: { $0.id == old && $0.pane == activePane }) { restingTabID = old }
        activePane = tab.pane
    }

    /// "Navigate > Split Pane Right" (⇧⌘D): a second pane with an empty tab, which takes the next item that is opened.
    public func splitPaneRight() {
        guard !isSplit else { return }
        if tabs.isEmpty { newTab(.empty) }
        var tab = WorkspaceTab(kind: .empty)
        tab.pane = 1
        tabs.append(tab)
        selectedTabID = tab.id
    }

    public func activate(pane: Int) {
        guard pane != activePane, let tab = shownTab(in: pane) else { return }
        selectedTabID = tab.id
    }

    /// "Select Next Pane" and "Select Previous Pane": with two panes, each goes to the other one.
    public func selectOtherPane() {
        activate(pane: 1 - activePane)
    }

    /// Whether the tab can go to the other pane: the only tab of the only pane has nowhere to go.
    public func canMoveToOtherPane(_ id: UUID) -> Bool { isSplit || tabs.count > 1 }

    public func moveToOtherPane(_ id: UUID) {
        guard canMoveToOtherPane(id), let tab = tabs.first(where: { $0.id == id }) else { return }
        move(id, toPane: 1 - tab.pane, before: nil)
    }

    /// Puts a tab in a pane, at the place of `target` or at the end, and shows it there.
    func move(_ id: UUID, toPane pane: Int, before target: UUID?) {
        guard let from = tabs.firstIndex(where: { $0.id == id }) else { return }
        let left = tabs[from].pane
        // The pane it leaves shows the tab beside it.
        let neighbour = left == pane ? nil : neighbour(of: id)
        var moved = tabs
        var tab = moved.remove(at: from)
        tab.pane = pane
        let place = target.flatMap { target in moved.firstIndex { $0.id == target } } ?? moved.endIndex
        moved.insert(tab, at: place)
        let wasShown = shownTab(in: left)?.id == id
        let stays = shownTab(in: left)?.id
        tabs = moved
        guard left != pane else { return }
        if isSplit {
            restingTabID = wasShown ? neighbour : stays
            activePane = self.tabs.first { $0.id == id }?.pane ?? 0
        }
        selectedTabID = id
    }

    /// The tab that is shown when this one goes: the one to its right in its pane, or else to its left.
    func neighbour(of id: UUID) -> UUID? {
        guard let tab = tabs.first(where: { $0.id == id }) else { return nil }
        let beside = tabs(in: tab.pane)
        guard let index = beside.firstIndex(where: { $0.id == id }) else { return nil }
        if beside.indices.contains(index + 1) { return beside[index + 1].id }
        return index > 0 ? beside[index - 1].id : nil
    }

    /// Closes a pane and keeps its tabs: they go to the other one.
    public func closePane(_ pane: Int) {
        guard isSplit else { return }
        let front = pane == activePane ? shownTab(in: 1 - pane)?.id : selectedTabID
        var joined = tabs(in: 0) + tabs(in: 1)
        for index in joined.indices { joined[index].pane = 0 }
        // An empty tab made only for the pane goes with it.
        let leftover = tabs(in: pane)
        if leftover.count == 1, leftover[0].kind == .empty, joined.count > 1 { joined.removeAll { $0.id == leftover[0].id } }
        tabs = joined
        selectedTabID = front
    }
}

// MARK: The panes in the window

private struct NarrowKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// A bar in a pane so narrow that its switch of views is shown as a menu.
    var isNarrow: Bool {
        get { self[NarrowKey.self] }
        set { self[NarrowKey.self] = newValue }
    }
}

/// Where a pane is in the window, so that a click in it makes it the active one.
final class PaneAreaView: NSView {
    var pane = 0
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct PaneArea: NSViewRepresentable {
    let pane: Int
    func makeNSView(context: Context) -> PaneAreaView { PaneAreaView() }
    func updateNSView(_ view: PaneAreaView, context: Context) { view.pane = pane }
}

@MainActor
enum PaneFocus {
    private static func views(in root: NSView?, _ visit: (NSView) -> Bool) {
        guard let root, visit(root) else { return }
        for child in root.subviews where !child.isHidden { views(in: child, visit) }
    }

    /// The panes of the window, by number, in window coordinates.
    static func areas(in window: NSWindow) -> [Int: NSRect] {
        var found: [Int: NSRect] = [:]
        views(in: window.contentView) { view in
            if let area = view as? PaneAreaView { found[area.pane] = area.convert(area.bounds, to: nil) }
            return true
        }
        return found
    }

    static func pane(at point: NSPoint, in window: NSWindow) -> Int? {
        areas(in: window).first { $0.value.contains(point) }?.key
    }

    /// The pane the keyboard is in; `nil` when it is elsewhere, such as in the item list.
    static func paneOfKeyboard(in window: NSWindow) -> Int? {
        guard var view = window.firstResponder as? NSView else { return nil }
        // The text of a field is typed in an editor that belongs to the window: its place is the field's.
        if let editor = view as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView { view = field }
        guard view.window === window, view !== window.contentView else { return nil }
        let place = view.convert(view.visibleRect, to: nil)
        guard place.width > 0 else { return nil }
        return areas(in: window).first { $0.value.insetBy(dx: -2, dy: -2).contains(place) }?.key
    }

    /// Gives the keyboard to the editor or the list of rows of a pane.
    @discardableResult
    static func focus(pane: Int, in window: NSWindow, editorOnly: Bool = false) -> Bool {
        guard let area = areas(in: window)[pane] else { return false }
        var target: NSView?
        views(in: window.contentView) { view in
            guard target == nil else { return false }
            let isTarget = !editorOnly && view is GridTableView || (view as? NSTextView)?.isEditable == true && (view as? NSTextView)?.isFieldEditor == false
            if isTarget, area.contains(NSPoint(x: view.convert(view.visibleRect, to: nil).midX, y: view.convert(view.visibleRect, to: nil).midY)) {
                target = view
                return false
            }
            return true
        }
        if editorOnly, target == nil { return false }
        return window.makeFirstResponder(target)
    }
}
