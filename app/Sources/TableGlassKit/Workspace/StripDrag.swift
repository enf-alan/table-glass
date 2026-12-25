import AppKit
import SwiftUI

/// An icon of the connection strip on its way with the pointer, as a tab in a browser: up and down in its own
/// strip, into the strip of another window, or out to a window of its own. Esc puts it back.
@MainActor
final class StripDrag {
    static var current: StripDrag?

    /// What letting go does.
    enum Place {
        case ownStrip
        case strip(of: WorkspaceWindowController, at: Int)
        case outside
    }

    private let model: WorkspaceModel
    private let source: WorkspaceWindowController
    private let indexBefore: Int
    /// From the window's top left corner to the place of the first icon, so that a new window comes up with its icon under the pointer.
    private let grab: CGSize
    private let ghost = StripGhost()
    private let panel: NSPanel
    private var monitor: Any?
    private var place = Place.ownStrip
    private var point: NSPoint
    private var isCancelled = false

    init?(_ model: WorkspaceModel, in source: WorkspaceWindowController, at start: NSPoint) {
        guard let window = source.window, let index = source.workspaces.all.firstIndex(where: { $0 === model }) else { return nil }
        self.model = model
        self.source = source
        indexBefore = index
        point = start
        let first = source.workspaces.all.first.flatMap { source.workspaces.centres[$0.stripID] }.map { source.screenPoint(CGPoint(x: 0, y: $0)).y }
        grab = CGSize(width: start.x - window.frame.minX, height: window.frame.maxY - (first ?? start.y))

        panel = NSPanel(contentRect: NSRect(origin: .zero, size: StripGhostView.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.level = .popUpMenu
        #if DEBUG
        if DebugDriver.keepsWindowsHidden { panel.level = DebugDriver.hiddenLevel }
        #endif
        panel.appearance = window.appearance
        panel.contentView = NSHostingView(rootView: StripGhostView(ghost: ghost, driver: model.connection.driver, statusColor: model.connection.statusColor, name: model.shortName))
        source.workspaces.dragged = model
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                guard event.keyCode == 53, !isCancelled else { return event }
                cancel()
                return nil
            }
            // Should the strip not hear of the button's release, nothing may stay behind on screen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, StripDrag.current === self else { return }
                cancel()
                StripDrag.current = nil
            }
            return event
        }
    }

    func move(to point: NSPoint) {
        guard !isCancelled else { return }
        self.point = point
        place = findPlace()
        show(place)
        panel.setFrameOrigin(NSPoint(x: point.x - StripGhostView.grip.x, y: point.y - StripGhostView.grip.y))
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    /// The button was let go. The work waits until the strip is through with the event: its window may close.
    func drop() {
        let wasCancelled = isCancelled
        finish()
        guard !wasCancelled else { return }
        DispatchQueue.main.async { [self] in
            guard source.workspaces.contains(model) else { return }
            switch place {
            // Also a click with a hand that slipped a little.
            case .ownStrip: source.workspaces.select(model)
            case .strip(let target, let index):
                guard target.window?.isVisible == true else { return }
                source.give(model, to: target, at: index)
            case .outside: takeOut()
            }
        }
    }

    private func takeOut() {
        guard let window = source.window else { return }
        let isAlone = source.workspaces.all.count == 1
        guard !window.styleMask.contains(.fullScreen) else { return isAlone ? () : source.moveOut(model) }
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? window.screen ?? NSScreen.main
        let room = screen?.visibleFrame ?? window.frame
        let frame = Self.frame(size: window.frame.size, grab: grab, at: point, in: room)
        if isAlone {
            window.setFrame(frame, display: true, animate: false)
        } else {
            source.moveOut(model, frame: Self.beside(window.frame, frame, in: room))
        }
    }

    private func cancel() {
        source.workspaces.move(model, to: indexBefore)
        finish()
        isCancelled = true
    }

    private func finish() {
        panel.orderOut(nil)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        show(nil)
        source.workspaces.dragged = nil
    }

    // MARK: Where the pointer is

    private func findPlace() -> Place {
        // The icon is wider than the pointer: it is over a strip already a little beside it.
        for side in [0, 16, -16] as [CGFloat] {
            let place = NSPoint(x: point.x + side, y: point.y)
            guard let under = window(under: place), under !== source, under.window?.attachedSheet == nil, under.stripFrame?.contains(place) == true else { continue }
            return .strip(of: under, at: under.stripIndex(at: place, leaving: nil))
        }
        // A hand is not that steady: a little beside its own strip is still in it.
        if source.stripFrame?.insetBy(dx: -24, dy: -12).contains(point) == true { return .ownStrip }
        return .outside
    }

    /// The workspace window that a click at the place would reach; none when another app's window covers it.
    private func window(under point: NSPoint) -> WorkspaceWindowController? {
        #if DEBUG
        if DebugDriver.keepsWindowsHidden {
            // Behind the desktop no click reaches them.
            return NSApp.orderedWindows.lazy.filter { $0.isVisible && $0.frame.contains(point) }
                .compactMap { $0.windowController as? WorkspaceWindowController }.first
        }
        #endif
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: panel.isVisible ? panel.windowNumber : 0)
        return NSApp.window(withWindowNumber: number)?.windowController as? WorkspaceWindowController
    }

    private weak var marked: WindowWorkspaces?
    private var animation: Animation? { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .snappy(duration: 0.18) }

    private func show(_ place: Place?) {
        var target: WindowWorkspaces?
        switch place {
        case .strip(let controller, let index):
            target = controller.workspaces
            if target?.dropIndex != index { withAnimation(animation) { target?.dropIndex = index } }
            ghost.hint = "Move to this window"
        case .outside:
            ghost.hint = source.workspaces.all.count == 1 ? "Move window" : "New window"
        case .ownStrip:
            ghost.hint = nil
            let index = source.stripIndex(at: point, leaving: model)
            withAnimation(animation) { source.workspaces.move(model, to: index) }
        case nil: break
        }
        if let marked, marked !== target { withAnimation(animation) { marked.dropIndex = nil } }
        marked = target
    }

    /// The frame, or one a step away when it would cover the window it came from and hide its strip.
    nonisolated static func beside(_ old: CGRect, _ frame: CGRect, in screen: CGRect) -> CGRect {
        guard abs(frame.minX - old.minX) < 24, abs(frame.maxY - old.maxY) < 24 else { return frame }
        let steps = [(28, -28), (-28, -28), (28, 28), (-28, 28)].map { old.offsetBy(dx: $0.0, dy: $0.1) }
        return steps.first { screen.contains($0) } ?? steps[0]
    }

    /// A window whose icon is under the pointer, kept on the screen.
    nonisolated static func frame(size: CGSize, grab: CGSize, at point: CGPoint, in screen: CGRect) -> CGRect {
        let x = min(max(point.x - grab.width, screen.minX), max(screen.minX, screen.maxX - size.width))
        // The top comes first: the window is moved and closed there.
        let top = min(max(point.y + grab.height, screen.minY + min(size.height, screen.height)), screen.maxY)
        return CGRect(x: x, y: top - size.height, width: size.width, height: size.height)
    }
}

@MainActor
@Observable
final class StripGhost {
    /// What letting go does, when it is not the plain change of the order.
    var hint: String?
}

/// The icon under the pointer, with its name and what letting go does once it has left its strip.
struct StripGhostView: View {
    static let size = CGSize(width: 300, height: 64)
    /// The middle of the icon, from the lower left corner.
    static let grip = CGPoint(x: 32, y: 32)

    let ghost: StripGhost
    let driver: Driver
    let statusColor: String
    let name: String

    var body: some View {
        HStack(spacing: 8) {
            DriverBadge(driver: driver, statusColor: statusColor, size: 32)
            if let hint = ghost.hint {
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(hint).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .padding(.trailing, 6)
                .uiID("strip.drag", text: hint)
            }
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.15)))
        .shadow(color: .black.opacity(0.25), radius: 5, y: 2)
        .padding(.leading, 8)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .leading)
    }
}
