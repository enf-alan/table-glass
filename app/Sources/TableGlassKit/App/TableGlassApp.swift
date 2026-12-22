import AppKit

/// Entry point of the app.
@MainActor
public enum TableGlassApp {
    public static func run() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        // `NSApplication.delegate` is weak, so keep the delegate alive while the app runs.
        withExtendedLifetime(delegate) {
            app.run()
        }
    }

    /// The app's version, from the bundle. "dev" when run outside a bundle.
    public static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }
}
