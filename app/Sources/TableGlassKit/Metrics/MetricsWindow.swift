import AppKit
import SwiftUI

/// The one Metrics Board window of the app.
@MainActor
public final class MetricsWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    public static private(set) var shared: MetricsWindowController?
    /// Set by the app.
    static var environment: MetricsEnvironment?
    static var store: MetricsStore?
    static var appearance: AppearanceStore?

    let model: MetricsBoardModel
    private let appearanceStore: AppearanceStore

    /// Shows the boards, on the connection of this workspace.
    @discardableResult
    static func show(from workspace: WorkspaceModel) -> MetricsBoardModel? {
        guard let environment, let store, let appearance else { return nil }
        let controller: MetricsWindowController
        if let shared {
            controller = shared
            shared.model.use(workspace)
            shared.followAppearance()
        } else {
            controller = MetricsWindowController(MetricsBoardModel(store: store, environment: environment, origin: workspace), appearance)
            shared = controller
        }
        controller.window?.makeKeyAndOrderFront(nil)
        return controller.model
    }

    /// The workspace is disconnected or closed: its board has no connection any longer.
    static func workspaceClosed(_ workspace: WorkspaceModel) {
        if let shared, shared.model.origin === workspace {
            shared.model.stopAssistants()
            shared.close()
        }
    }

    private init(_ model: MetricsBoardModel, _ appearanceStore: AppearanceStore) {
        self.model = model
        self.appearanceStore = appearanceStore
        let window = MetricsWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1160, height: 740), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        window.title = "Metrics Board"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 760, height: 420)
        super.init(window: window)
        let host = NSHostingController(rootView: MetricsBoardView(model: model, look: { [weak self] in self?.style ?? .standardLight }))
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(NSSize(width: 1160, height: 740))
        window.center()
        window.setFrameAutosaveName("MetricsBoard")
        model.takeKeyboard = { [weak window] in window?.makeFirstResponder(nil) }
        window.initialFirstResponder = nil
        window.delegate = self
        #if DEBUG
        if DebugDriver.keepsWindowsHidden { window.level = DebugDriver.hiddenLevel }
        #endif
        followAppearance()
    }

    required init?(coder: NSCoder) { nil }

    private var look: ConnectionLook { model.origin?.connection.look ?? ConnectionLook() }
    private var style: AppStyle { appearanceStore.style(for: look, dark: AppearanceStore.isDark(look)) }

    private func followAppearance() {
        withObservationTracking {
            window?.appearance = AppearanceStore.mode(of: look)?.appearance
            window?.apply(appearanceStore.windowAppearance(for: look), tint: style.background.nsColor)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followAppearance() }
        }
    }

    public func windowWillClose(_ notification: Notification) {
        model.close()
        Self.shared = nil
    }

    @objc func closeTab(_ sender: Any?) { window?.performClose(sender) }
    @objc func deleteSelection(_ sender: Any?) {
        if let text = window?.firstResponder as? NSText { return text.delete(sender) }
        if !model.isLocked { model.deleting = model.selected }
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(deleteSelection(_:)): window?.firstResponder is NSText || (model.selected != nil && !model.isLocked)
        default: true
        }
    }
}

/// Takes the keys nothing in it wants: Delete, Escape and the arrows act on the chosen object.
private final class MetricsWindow: NSWindow {
    private var board: MetricsBoardModel? { (windowController as? MetricsWindowController)?.model }

    // A window answers these itself, for its text fields, so the controller would never be asked.
    @objc(undo:) func undoChange(_ sender: Any?) { board?.undo() }
    @objc(redo:) func redoChange(_ sender: Any?) { board?.redo() }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undoChange(_:)): board?.canUndo == true
        case #selector(redoChange(_:)): board?.canRedo == true
        default: super.validateMenuItem(item)
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let model = board, model.selected != nil,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 51, 117: if !model.isLocked { model.deleting = model.selected }
        case 53: model.select(nil)
        case 123: model.nudge(-1, 0)
        case 124: model.nudge(1, 0)
        case 125: model.nudge(0, 1)
        case 126: model.nudge(0, -1)
        default: super.keyDown(with: event)
        }
    }
}
