import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let appearanceStore = AppearanceStore()
    private var welcomeWindow: WelcomeWindowController?
    #if DEBUG
    private var debugDriver: DebugDriver?
    #endif
    private lazy var welcomeModel = makeWelcomeModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
        showWelcomeWindow()
        #if DEBUG
        // `-debug.appearance light|dark` shows the app in that appearance whatever the system uses.
        switch UserDefaults.standard.string(forKey: "debug.appearance") {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        openDebugSheet()
        if let folder = UserDefaults.standard.string(forKey: "debug.driver") {
            let driver = DebugDriver(folder: URL(fileURLWithPath: folder))
            driver.start()
            debugDriver = driver
        }
        #endif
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

    #if DEBUG
    /// `-debug.open <what>` opens one of the welcome window's sheets at launch, for
    /// pictures: chooser, group, import, form:<driver>, or edit:<connection name>.
    private func openDebugSheet() {
        guard let what = UserDefaults.standard.string(forKey: "debug.open") else { return }
        let model = welcomeModel
        switch what {
        case "chooser": model.newConnection()
        case "group": model.newGroup()
        case "import": model.importFromURL()
        default:
            let parts = what.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return }
            if parts[0] == "form", let driver = Driver(rawValue: parts[1]) {
                model.newConnection()
                if case .driverChooser(let chooser) = model.sheet {
                    chooser.onCreate(driver)
                }
            } else if parts[0] == "edit", let found = model.store.allConnections.first(where: { $0.name == parts[1] }) {
                model.edit(found.id)
            }
        }
    }
    #endif

    private func makeWelcomeModel() -> WelcomeModel {
        let defaults = UserDefaults.standard
        // `-connections.file <path>` uses another list, and `-secrets.memory YES`
        // keeps passwords out of the Keychain: for trying the app without touching real data.
        let file = defaults.string(forKey: "connections.file").map { URL(fileURLWithPath: $0) }
            ?? ConnectionStore.standardFileURL()
        let secrets: SecretStore = defaults.bool(forKey: "secrets.memory") ? MemorySecretStore() : KeychainSecretStore()
        let model = WelcomeModel(store: ConnectionStore(fileURL: file), secrets: secrets)
        model.copy = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        return model
    }

    private func showWelcomeWindow() {
        if welcomeWindow == nil {
            welcomeWindow = WelcomeWindowController(model: welcomeModel, appearanceStore: appearanceStore)
        }
        welcomeWindow?.showWindow(nil)
        welcomeWindow?.window?.makeKeyAndOrderFront(nil)
    }
}
