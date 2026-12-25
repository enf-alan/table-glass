import AppKit
import SwiftUI

/// The window shown at launch.
@MainActor
final class WelcomeWindowController: NSWindowController {
    private let appearanceStore: AppearanceStore
    private var appearanceObservation: NSKeyValueObservation?
    private let model: WelcomeModel
    private var formWindow: ConnectionFormWindowController?

    init(model: WelcomeModel, appearanceStore: AppearanceStore) {
        self.appearanceStore = appearanceStore
        self.model = model

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "TableGlass"
        window.titleVisibility = .hidden
        window.prepareForGlass()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: WelcomeView(model: model, info: CoreInfoModel(), appearance: appearanceStore)
        )
        window.contentMinSize = NSSize(width: 780, height: 480)
        window.center()
        window.setFrameAutosaveName("WelcomeWindow")
        #if DEBUG
        // For pictures of the see-through effect: keeps the window above other
        // apps' windows, so a test backdrop can sit directly behind it.
        if UserDefaults.standard.bool(forKey: "debug.floatingWindows") {
            window.level = .floating
        }
        #endif

        super.init(window: window)

        followAppearance()
        followForm()
        // Re-apply when macOS switches between light and dark.
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.applyAppearance() }
        }
        // Re-apply when the user turns macOS "Reduce transparency" on or off.
        // (An observer added with a selector is removed by the system when this object goes away.)
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(displayOptionsChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WelcomeWindowController is created in code")
    }

    /// Edit > Find > Find… (⌘F): the search field over the list.
    @objc override func performTextFinderAction(_ sender: Any?) {
        guard (sender as? NSMenuItem)?.tag == NSTextFinder.Action.showFindInterface.rawValue else { return }
        model.focusSearch()
    }

    @objc private func displayOptionsChanged(_ notification: Notification) {
        applyAppearance()
    }

    /// Opens the connection form window when the model asks for it, and closes it
    /// when the model is done with it.
    private func followForm() {
        withObservationTracking {
            if case .form(let form) = model.sheet {
                if formWindow?.form !== form {
                    formWindow?.close()
                    let controller = ConnectionFormWindowController(
                        form: form, model: model, appearanceStore: appearanceStore
                    )
                    formWindow = controller
                    // Over the connection list, or over the workspace window the form was opened from.
                    let list = window?.isVisible == true ? window : nil
                    controller.show(over: list ?? NSApp.windows.first { $0.isVisible && $0 is WorkspaceWindow })
                }
            } else if let open = formWindow {
                formWindow = nil
                open.close()
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.followForm() }
        }
    }

    private func applyAppearance() {
        let dark = AppearanceStore.isDark
        let style = appearanceStore.style(for: nil, dark: dark)
        window?.apply(appearanceStore.appearance, tint: style.background.nsColor)
        formWindow?.applyAppearance()
    }

    /// Applies the appearance now and again every time the store changes.
    private func followAppearance() {
        withObservationTracking {
            applyAppearance()
        } onChange: { [weak self] in
            Task { @MainActor in self?.followAppearance() }
        }
    }
}
