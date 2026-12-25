import AppKit
import SwiftUI

/// How the panes of a workspace window were left: which are open, and how big. A new window starts the same way.
@MainActor
public final class PaneLayout {
    public enum Part: String, CaseIterable, Sendable {
        case sidebar, detail, console
        /// The right sidebar shows the Assistant instead of the row.
        case assistant
        /// The SQL editor above its results.
        case editor

        /// The size before any was chosen, where the split view's own choice leaves a gap.
        var firstSize: Double? { self == .console ? 170 : nil }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) { self.defaults = defaults }

    public func isOpen(_ part: Part) -> Bool { defaults.object(forKey: "panes.\(part.rawValue).isOpen") as? Bool ?? (part == .sidebar) }
    public func setOpen(_ part: Part, _ isOpen: Bool) { defaults.set(isOpen, forKey: "panes.\(part.rawValue).isOpen") }

    /// Points; for the editor its share of the tab, since the two halves grow with the window.
    public func size(_ part: Part) -> Double? {
        guard let size = defaults.object(forKey: "panes.\(part.rawValue).size") as? Double, size.isFinite, size > 0 else { return nil }
        return size
    }
    public func setSize(_ part: Part, _ size: Double) { defaults.set(size, forKey: "panes.\(part.rawValue).size") }
}

extension View {
    /// Gives a pane of a split view the size it had, and remembers a new one when its edge is dragged.
    func keepsSize(_ part: PaneLayout.Part, in layout: PaneLayout?) -> some View {
        background { if let layout { PaneSizeKeeper(part: part, layout: layout) } }
    }
}

private struct PaneSizeKeeper: NSViewRepresentable {
    let part: PaneLayout.Part
    let layout: PaneLayout

    func makeNSView(context: Context) -> PaneSizeView { PaneSizeView(part: part, layout: layout) }
    func updateNSView(_ view: PaneSizeView, context: Context) {}
}

/// Sits behind a pane's content and looks after the split view around it.
final class PaneSizeView: NSView {
    private let part: PaneLayout.Part
    private let layout: PaneLayout
    private weak var split: NSSplitView?
    private var observer: NSObjectProtocol?
    private var isPlacing = false

    init(part: PaneLayout.Part, layout: PaneLayout) {
        self.part = part
        self.layout = layout
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        split = nil
        guard window != nil else { return }
        var view = superview
        while let next = view, !(next is NSSplitView) { view = next.superview }
        guard let split = view as? NSSplitView else { return }
        self.split = split
        observer = NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: split, queue: nil) { [weak self] note in
            let divider = note.userInfo?["NSSplitViewDividerIndex"] as? Int
            MainActor.assumeIsolated { self?.resized(divider: divider) }
        }
        // The split view has laid out its panes by then.
        DispatchQueue.main.async { [weak self] in self?.place() }
    }

    /// The pane this view is in, and the divider at its inner edge.
    private var spot: (index: Int, divider: Int, isFirst: Bool)? {
        guard let split, let index = split.arrangedSubviews.firstIndex(where: { isDescendant(of: $0) }), split.arrangedSubviews.count > 1 else { return nil }
        return index == 0 ? (0, 0, true) : (index, index - 1, false)
    }

    private func place() {
        guard let split, let spot, let size = layout.size(part) ?? part.firstSize else { return }
        let total = split.isVertical ? split.bounds.width : split.bounds.height
        guard total > 0 else { return }
        let points = part == .editor ? size * total : size
        isPlacing = true
        split.setPosition(spot.isFirst ? points : total - points - split.dividerThickness, ofDividerAt: spot.divider)
        isPlacing = false
    }

    private func resized(divider: Int?) {
        // The system moves dividers too, when a pane opens or the window grows: only a drag of this one counts.
        guard !isPlacing, NSApp.currentEvent?.type == .leftMouseDragged, window?.inLiveResize == false else { return }
        guard let divider, let split, let spot, divider == spot.divider else { return }
        let frame = split.arrangedSubviews[spot.index].frame
        let size = split.isVertical ? frame.width : frame.height, total = split.isVertical ? split.bounds.width : split.bounds.height
        guard size > 0, total > 0 else { return }
        layout.setSize(part, part == .editor ? size / total : size)
    }
}
