import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let appearanceStore = AppearanceStore()
    private var welcomeWindow: WelcomeWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
        showWelcomeWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            showWelcomeWindow()
        }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    private func showWelcomeWindow() {
        if welcomeWindow == nil {
            welcomeWindow = WelcomeWindowController(appearanceStore: appearanceStore)
        }
        welcomeWindow?.showWindow(nil)
        welcomeWindow?.window?.makeKeyAndOrderFront(nil)
    }
}
