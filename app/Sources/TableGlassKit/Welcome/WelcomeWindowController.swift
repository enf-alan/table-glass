import AppKit
import SwiftUI

/// The window shown at launch.
@MainActor
final class WelcomeWindowController: NSWindowController {
    private let appearanceStore: AppearanceStore

    init(appearanceStore: AppearanceStore) {
        self.appearanceStore = appearanceStore

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 460),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "TableGlass"
        window.titleVisibility = .hidden
        window.prepareForGlass()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WelcomeView(model: WelcomeModel(), store: appearanceStore))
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

    @objc private func displayOptionsChanged(_ notification: Notification) {
        applyAppearance()
    }

    private func applyAppearance() {
        window?.apply(appearanceStore.appearance, tint: .windowBackgroundColor)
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
