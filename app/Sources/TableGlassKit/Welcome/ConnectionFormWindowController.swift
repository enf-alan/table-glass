import AppKit
import SwiftUI

/// The connection form, in a window of its own that is as tall as its fields.
@MainActor
final class ConnectionFormWindowController: NSWindowController, NSWindowDelegate {
    let form: ConnectionFormModel
    private let model: WelcomeModel
    private let appearanceStore: AppearanceStore

    init(form: ConnectionFormModel, model: WelcomeModel, appearanceStore: AppearanceStore) {
        self.form = form
        self.model = model
        self.appearanceStore = appearanceStore

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = form.draft.driver.formTitle
        window.titleVisibility = .hidden
        window.prepareForGlass()
        window.isReleasedWhenClosed = false
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "debug.floatingWindows") {
            window.level = .floating
        }
        #endif
        super.init(window: window)
        window.delegate = self

        let host = NSHostingController(rootView: FormRoot(
            form: form, appearance: appearanceStore,
            onSave: { [weak model] in model?.saveForm(form) },
            onConnect: { [weak model] in model?.connectForm(form) },
            onCancel: { [weak self] in self?.window?.performClose(nil) }
        ))
        // The window follows the height of the form, which changes with its switches.
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ConnectionFormWindowController is created in code")
    }

    private weak var parentWindow: NSWindow?
    /// False once the user has moved the window; then it is no longer re-centred.
    private var followsParent = true

    /// Shows the window centred over the welcome window.
    func show(over parent: NSWindow?) {
        guard let window else { return }
        parentWindow = parent
        window.layoutIfNeeded()
        place()
        // Order front without activating the app when it was started in the background.
        if NSApp.isActive {
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFront(nil)
        }
        applyAppearance()
        followLook()
    }

    /// Centres the window over its parent and keeps all of it on the screen.
    private func place() {
        guard let window else { return }
        let size = window.frame.size
        let screen = (parentWindow?.screen ?? window.screen ?? NSScreen.main)?.visibleFrame
        var origin = window.frame.origin
        if followsParent {
            if let frame = parentWindow?.frame {
                origin = NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2)
            } else if let screen {
                origin = NSPoint(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2)
            }
        }
        if let screen {
            origin.x = max(min(origin.x, screen.maxX - size.width), screen.minX)
            origin.y = max(min(origin.y, screen.maxY - size.height), screen.minY)
        }
        isPlacing = true
        window.setFrameOrigin(origin)
        isPlacing = false
    }

    private var isPlacing = false

    func windowDidResize(_ notification: Notification) {
        // The form changed height (a switch showed more fields): keep it on the screen.
        place()
    }

    func windowDidMove(_ notification: Notification) {
        if !isPlacing, window?.isVisible == true, NSEvent.pressedMouseButtons != 0 {
            followsParent = false
        }
    }

    /// Re-tints the window while the look pickers of the form change.
    private func followLook() {
        withObservationTracking {
            _ = form.draft.look
            applyAppearance()
        } onChange: { [weak self] in
            Task { @MainActor in self?.followLook() }
        }
    }

    func applyAppearance() {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let style = appearanceStore.style(for: form.draft.look, dark: dark)
        // A form has many fields to read, so it is never more see-through than 85%.
        let look = appearanceStore.windowAppearance(for: form.draft.look)
        window?.apply(WindowAppearance(opacity: max(look.opacity, 0.85), blur: look.blur), tint: style.background.nsColor)
    }

    func windowWillClose(_ notification: Notification) {
        // Closed by its close button or Cancel: tell the model the form is gone.
        if case .form(let current) = model.sheet, current === form {
            model.sheet = nil
        }
    }
}

/// Picks the style for the form from the connection's own look, and follows changes to it.
private struct FormRoot: View {
    let form: ConnectionFormModel
    let appearance: AppearanceStore
    let onSave: () -> Void
    let onConnect: () -> Void
    let onCancel: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ConnectionFormView(
            form: form,
            style: appearance.style(for: form.draft.look, dark: colorScheme == .dark),
            onSave: onSave, onConnect: onConnect, onCancel: onCancel
        )
        .ignoresSafeArea()
    }
}
