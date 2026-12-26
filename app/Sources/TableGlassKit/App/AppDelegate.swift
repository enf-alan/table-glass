import AppKit
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let appearanceStore = AppearanceStore()
    private var welcomeWindow: WelcomeWindowController?
    private var settingsWindow: SettingsWindowController?
    private var connector: CoreConnector?
    /// The open workspace windows, in the order they were opened.
    private var workspaces: [WorkspaceWindowController] = []
    #if DEBUG
    private var debugDriver: DebugDriver?
    #endif
    private lazy var welcomeModel = makeWelcomeModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = MainMenu.make()
        NSApp.mainMenu = menu
        // The shortcuts the user changed (Preferences > Keymap) replace the menu's own.
        let keymap = KeymapStore.shared
        keymap.fixed = { MainMenu.fixedShortcuts(in: menu) }
        keymap.onChange = { MainMenu.apply(keymap, to: menu) }
        MainMenu.apply(keymap, to: menu)
        appearanceStore.onMode = { NSApp.appearance = $0.appearance }
        NSApp.appearance = appearanceStore.mode.appearance
        startLock()
        startTasks()
        startAgents()
        if !startedForTasks, !lock.isLocked { showWelcomeWindow(); reopenWorkspaces() }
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
        startUpdates()
        // A link or file that started the app.
        let early = earlyURLs ?? []
        earlyURLs = nil
        if !early.isEmpty { application(NSApp, open: early) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if lock.isLocked {
            curtain.showPasscode()
            return true
        }
        // Started for a task, and now wanted by the user: an app like any other.
        if startedForTasks {
            startedForTasks = false
            NSApp.setActivationPolicy(.regular)
        }
        if !hasVisibleWindows {
            showWelcomeWindow()
        }
        return true
    }

    // MARK: Passcode

    private lazy var lock: PasscodeLock = {
        #if DEBUG
        // With `-connections.file <path>` the passcode is kept next to that file, away from the real one.
        if let file = UserDefaults.standard.string(forKey: "connections.file") {
            return PasscodeLock(vault: PlainPasscodeVault(file: URL(fileURLWithPath: file).deletingLastPathComponent().appendingPathComponent("passcode.json")))
        }
        #endif
        return PasscodeLock(vault: KeychainPasscodeVault())
    }()
    private let reset = PasscodeReset()
    private lazy var curtain = LockCurtain(passcodeWindow: PasscodeWindowController(lock: lock, reset: reset))
    private var awayTimer: Timer?

    private func startLock() {
        lock.onLock = { [weak self] locked in self?.lockChanged(locked) }
        reset.connections = { [weak self] in self?.welcomeModel.store.allConnections.map(\.title) ?? [] }
        reset.run = { [weak self] in try self?.resetPasscode() }
        lock.start()
        let center = NotificationCenter.default, screens = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(wentAway), name: NSApplication.didResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(cameBack), name: NSApplication.didBecomeActiveNotification, object: nil)
        screens.addObserver(self, selector: #selector(wentAway), name: NSWorkspace.screensDidSleepNotification, object: nil)
        screens.addObserver(self, selector: #selector(screensWoke), name: NSWorkspace.screensDidWakeNotification, object: nil)
    }

    @objc private func wentAway() {
        lock.wentAway()
        awayTimer?.invalidate()
        guard lock.isEnabled, !lock.isLocked else { return }
        let timer = Timer(timeInterval: min(5, lock.awaySeconds / 2), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkAway() }
        }
        RunLoop.main.add(timer, forMode: .common)
        awayTimer = timer
    }

    private func checkAway() {
        lock.checkAway()
        if lock.isLocked { stopAwayTimer() }
    }

    private func stopAwayTimer() {
        awayTimer?.invalidate()
        awayTimer = nil
    }

    @objc private func cameBack() {
        stopAwayTimer()
        lock.cameBack()
        // Someone may have changed the shared connections meanwhile.
        welcomeModel.store.reloadSources()
        // Also after Cancel closed it.
        if lock.isLocked { curtain.showPasscode() }
        askFinger()
    }

    @objc private func screensWoke() {
        // With another app in front it is still away.
        if NSApp.isActive { cameBack() } else { checkAway() }
    }

    private func lockChanged(_ locked: Bool) {
        if locked {
            curtain.drop()
            fingerWasAsked = false
            if NSApp.isActive { askFinger() }
            return
        }
        curtain.lift()
        let files = lockedFiles
        lockedFiles = []
        if workspaces.isEmpty { showWelcomeWindow() }
        reopenWorkspaces()
        if !files.isEmpty { application(NSApp, open: files) }
        // Unlocked with another app in front: the time starts again.
        if !NSApp.isActive { wentAway() }
    }

    private var fingerWasAsked = false

    /// Touch ID is offered at once, one time, when the passcode window is in front of the user; then its button asks.
    private func askFinger() {
        guard lock.isLocked, lock.offersTouchID, !fingerWasAsked else { return }
        fingerWasAsked = true
        Task { await lock.unlockWithTouchID() }
    }

    private func resetPasscode() throws {
        for workspace in workspaces { workspace.window?.close() }
        try welcomeModel.removeEverything()
        try lock.forget()
    }

    /// Quitting was agreed to although changes are lost.
    private var quitsAnyway = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let sync = syncWindow, sync.model.isRunning {
            show(sync.window)
            sync.model.asksToStop = true
            return .terminateCancel
        }
        if let center = welcomeModel.tasks?.center, center.isBusy {
            showWelcomeWindow()
            let names = center.tasks.filter { center.isRunning($0.id) }.map(\.name).joined(separator: "\n")
            welcomeModel.ask("Quit while a scheduled task is running?", "\(names)\n\nIt is stopped, and runs again at its next time.", button: "Stop and Quit") {
                for task in center.tasks { center.stop(task.id) }
                Task {
                    await center.waitForAll()
                    NSApp.terminate(nil)
                }
            }
            return .terminateCancel
        }
        let waiting = openModels.filter { !$0.unsavedNames.isEmpty }
        guard !quitsAnyway, let first = waiting.first else { return .terminateNow }
        if lock.isLocked {
            // The question names tables and tabs: not while locked.
            curtain.showPasscode()
            return .terminateCancel
        }
        // One question for all windows, in the first of them.
        let names = WindowWorkspaces.unsaved(in: waiting)
        bringForward(first)
        first.carefully("Quit and lose the changes?", button: "Quit and Discard", losing: names) { [weak self] in
            self?.quitsAnyway = true
            NSApp.terminate(nil)
        }
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        for model in openModels { model.keepAllTexts() }
        mcp?.close()
        if updates.appQuits() { UpdateModel.openAgain(updates.environment.app) }
        // Before they were opened again there is nothing new to remember.
        if hasReopened { OpenWorkspaces.keep(workspaces.map { $0.workspaces.all.map { ($0.connection.id, $0.openedDatabase) } }) }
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

    /// Where the passwords are kept; set when the welcome model is made.
    private var secrets: SecretStore?

    private func makeWelcomeModel() -> WelcomeModel {
        let defaults = UserDefaults.standard
        // `-connections.file <path>` uses another list, and `-secrets.memory YES`
        // keeps passwords out of the Keychain: for trying the app without touching real data.
        let folders = DataFolders(), file = folders.connectionsFile
        _ = DataFolders.running
        let secrets: SecretStore = defaults.bool(forKey: "secrets.memory") ? MemorySecretStore() : KeychainSecretStore()
        let connector = CoreConnector(secrets: secrets, asking: ConnectionQuestionWindows())
        self.connector = connector
        self.secrets = secrets
        let model = WelcomeModel(store: ConnectionStore(fileURL: file, needsFolder: folders.chosen(.connections) != nil, sourceDefaults: defaults), secrets: secrets, tester: connector)
        model.settings = AppSettings.shared
        model.copy = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        model.connect = { [weak self] connection in
            await self?.openWorkspace(connection)
        }
        model.connectTogether = { [weak self] connections in
            guard let self else { return [] }
            let outcome = await openTogether(connections)
            // The welcome window goes away once something is open: what failed is then told in the window of the group.
            guard let first = outcome.workspaces.first, let window = workspaces.first(where: { $0.workspaces.contains(first) })?.window else { return outcome.failures }
            tell(outcome.failures, in: window)
            return []
        }
        model.chooseExportFile = { [weak self] name in
            await self?.chooseFile(saveAs: name)
        }
        model.chooseFolder = { await SettingsView.pickFolder(prompt: "Add") }
        model.chooseImportFile = { [weak self] in
            await self?.chooseFile(saveAs: nil)
        }
        return model
    }

    // MARK: Workspace windows

    /// The workspaces of all windows.
    private var openModels: [WorkspaceModel] { workspaces.flatMap(\.workspaces.all) }

    /// Says in a window which connections could not be opened, and why.
    private func tell(_ failures: [OpenFailure], in window: NSWindow) {
        guard let problem = OpenFailure.message(failures) else { return }
        let alert = NSAlert()
        alert.messageText = problem.title
        alert.informativeText = problem.text
        alert.beginSheetModal(for: window) { _ in }
    }

    /// Shows a workspace, in whichever window it is.
    private func bringForward(_ model: WorkspaceModel) {
        guard let window = workspaces.first(where: { $0.workspaces.contains(model) }) else { return }
        window.workspaces.select(model)
        show(window.window)
    }

    /// Shows the workspace of a connection: the open one, or a new one once the connection is made, in
    /// a window of its own or in the given one. Returns the reason when it could not connect; the
    /// welcome window then stays, as in the reference app.
    private func openWorkspace(
        _ connection: SavedConnection, database: String? = nil, in host: WorkspaceWindowController? = nil, always: Bool = false, landing: ConnectionLink.Landing? = nil
    ) async -> String? {
        let opens = database ?? connection.database
        if !always, let open = openModels.first(where: { $0.connection.id == connection.id && ($0.openedDatabase ?? $0.connection.database) == opens })
            ?? (database == nil && !always ? openModels.first { $0.connection.id == connection.id } : nil) {
            bringForward(open)
            welcomeWindow?.close()
            if let landing { await open.land(on: landing) }
            return nil
        }
        let store = welcomeModel.store
        // A password that was asked for serves every workspace of the connection.
        if !openModels.contains(where: { $0.connection.id == connection.id }) { connector?.forgetAsked(connection.id) }
        let model = WorkspaceModel(connection: connection, connector: connector)
        // Safe Mode asks for the password the connection is stored with.
        model.passwordReader = { [weak self] in self?.connector?.savedPassword(connection.id) }
        model.settings = AppSettings.shared
        // With `-connections.file <path>` the history and saved queries live next to that file, away from the real ones.
        let libraryFolder = DataFolders.running[.queries] ?? QueryLibrary.standardFolder()
        let othersFolder = DataFolders.running[.others] ?? QueryLibrary.standardFolder()
        // Workspaces of one connection share its history and saved queries.
        model.library = openModels.first { $0.connection.id == connection.id }?.library ?? QueryLibrary(folder: libraryFolder, connectionID: connection.id)
        model.openedDatabase = database
        model.loadsLazily = landing?.loadsLazily ?? false
        RecentFiles.shared = recentFiles ?? RecentFiles(folder: othersFolder)
        recentFiles = RecentFiles.shared
        model.onFileOpened = { RecentFiles.shared.add($0) }
        await model.connect()
        if case .failed(let reason) = model.link {
            // Cancelled by the user: back to the list, without an alert.
            return model.connectWasCancelled ? "" : reason
        }
        model.persist = { changed in
            // A connection opened by a link is not in the list, and its safe mode does not put it there.
            guard store.connection(changed.id) != nil else { return }
            try? store.save(changed)
        }
        model.newTab(.empty)
        model.openBeside = { [weak self, weak model] name in
            guard let self, let model else { return "" }
            return await openWorkspace(model.connection, database: name, in: workspaces.first { $0.workspaces.contains(model) })
        }
        model.otherWorkspaces = { [weak self] in self?.openModels ?? [] }
        if let host, workspaces.contains(where: { $0 === host }) {
            host.workspaces.add(model)
            show(host.window)
        } else {
            makeWindow(for: model)
        }
        prepareBoards(othersFolder)
        model.checkHistory()
        for file in waitingFiles { model.openFile(file) }
        waitingFiles = []
        followConnections()
        welcomeWindow?.close()
        if let landing { await model.land(on: landing) }
        return nil
    }

    /// Shows the connection in this window: the workspace it has here, or a new one, whatever other windows have open.
    private func openInside(_ connection: SavedConnection, _ window: WorkspaceWindowController) async -> String? {
        if let open = window.workspaces.all.first(where: { $0.connection.id == connection.id }) {
            bringForward(open)
            return nil
        }
        return await openWorkspace(connection, in: window, always: true)
    }

    /// Opens connections side by side in one window, one after the other so that questions for passwords do not
    /// pile up. A window that shows nothing but some of them is used again. One that fails is named, and the others go on.
    private func openTogether(_ connections: [SavedConnection]) async -> OpenedTogether {
        let ids = Set(connections.map(\.id))
        var host = workspaces.first { window in ids.isSubset(of: window.workspaces.all.map(\.connection.id)) }
            ?? workspaces.first { window in window.workspaces.all.allSatisfy { ids.contains($0.connection.id) } }
        var failures: [OpenFailure] = []
        for connection in connections {
            // The user may have closed the window meanwhile.
            if let window = host, !workspaces.contains(where: { $0 === window }) { host = nil }
            if host?.workspaces.all.contains(where: { $0.connection.id == connection.id }) == true { continue }
            if let reason = await openWorkspace(connection, in: host, always: true) {
                failures.append(OpenFailure(connection: connection, reason: reason))
            } else if host == nil {
                host = workspaces.last { $0.workspaces.current.connection.id == connection.id }
            }
        }
        // The first one of the group is in front, as in the list.
        let opened = connections.compactMap { connection in host?.workspaces.all.first { $0.connection.id == connection.id } }
        if let first = opened.first {
            bringForward(first)
            welcomeWindow?.close()
        }
        return OpenedTogether(workspaces: opened, failures: failures)
    }

    private var hasReopened = false

    /// Preferences > General > "Reopen closed workspaces at startup". One after the other, so that questions
    /// for passwords do not pile up; one that fails is named at the end and the others go on.
    private func reopenWorkspaces() {
        guard !hasReopened else { return }
        hasReopened = true
        guard AppSettings.shared.reopensWorkspaces else { return }
        let kept = OpenWorkspaces.kept()
        guard !kept.isEmpty else { return }
        Task {
            var failures: [OpenFailure] = []
            for window in kept {
                var host: WorkspaceWindowController?
                for (id, database) in window {
                    guard let connection = welcomeModel.store.connection(id) else { continue }
                    if let reason = await openWorkspace(connection, database: database, in: host, always: true) {
                        // One that was open twice is named once.
                        if !failures.contains(where: { $0.connection.id == id && $0.reason == reason }) {
                            failures.append(OpenFailure(connection: connection, reason: reason))
                        }
                    } else if host == nil {
                        host = workspaces.last
                    }
                }
            }
            guard !failures.isEmpty else { return }
            // Told where the user looks: in the window in front, or in the list when nothing is open.
            if let window = (workspaces.first { $0.window?.isKeyWindow == true } ?? workspaces.last)?.window {
                tell(failures, in: window)
            } else {
                showWelcomeWindow()
                if let problem = OpenFailure.message(failures) { welcomeModel.tell(problem.title, problem.text) }
            }
        }
    }

    /// What the Metrics Board needs: the saved connections, and links of its own to them.
    private func prepareBoards(_ folder: URL) {
        guard MetricsWindowController.environment == nil else { return }
        MetricsWindowController.appearance = appearanceStore
        MetricsWindowController.store = MetricsStore(folder: folder.appendingPathComponent("boards", isDirectory: true))
        MetricsWindowController.environment = MetricsEnvironment(
            connections: { [weak self] in self?.welcomeModel.store.allConnections ?? [] },
            open: { [weak self] in self?.hiddenLink($0, $1) ?? WorkspaceModel(connection: $0) },
            show: { [weak self] in self?.bringForward($0) }
        )
    }

    private func makeWindow(for model: WorkspaceModel, frame: NSRect? = nil) {
        let store = welcomeModel.store
        let controller = WorkspaceWindowController(model: model, appearanceStore: appearanceStore)
        controller.workspaces.everywhere = { [weak self] in self?.openModels ?? [] }
        controller.workspaces.show = { [weak self] in self?.bringForward($0) }
        controller.connections = { store }
        controller.onMoveOut = { [weak self] in self?.makeWindow(for: $0, frame: $1) }
        controller.onOpenConnection = { [weak self] connection, place, window in
            guard let self else { return "" }
            return switch place {
            case .here: await openWorkspace(connection, in: window)
            case .thisWindow: await openInside(connection, window)
            case .newTab: await openWorkspace(connection, in: window, always: true)
            case .newWindow: await openWorkspace(connection, always: true)
            }
        }
        controller.tagColor = { store.tagColor($0).map(HexColor.init) }
        controller.onClose = { [weak self] closed in
            self?.workspaces.removeAll { $0 === closed }
            if self?.workspaces.isEmpty == true {
                self?.showWelcomeWindow()
            }
        }
        controller.onEditConnection = { [weak self] id in
            // The form is a window of its own; the connection list stays closed.
            guard let self else { return }
            makeWelcomeWindow()
            if store.connection(id) == nil, let open = openModels.first(where: { $0.connection.id == id }) {
                // Opened by a link: the form offers to add it to the list.
                let lent = connector?.lentPasswords(id)
                welcomeModel.keep(open.connection, password: lent?.password, sshPassword: lent?.ssh)
            } else {
                welcomeModel.edit(id)
            }
        }
        workspaces.append(controller)
        // A second window does not cover the first one completely.
        if let frame {
            controller.window?.setFrame(frame, display: false)
        } else if workspaces.count > 1, let window = controller.window, let before = workspaces[workspaces.count - 2].window, before.frame.origin == window.frame.origin {
            window.setFrameOrigin(NSPoint(x: before.frame.minX + 24, y: before.frame.minY - 24))
        }
        show(controller.window)
    }

    /// A save panel (with a name) or an open panel (without) for connection files.
    private func chooseFile(saveAs name: String?) async -> URL? {
        #if DEBUG
        if let url = DebugDriver.panelURL() {
            return url
        }
        #endif
        let type = UTType(filenameExtension: ConnectionExport.fileExtension) ?? .json
        let panel: NSSavePanel
        if let name {
            panel = NSSavePanel()
            panel.nameFieldStringValue = name
            panel.allowedContentTypes = [type]
        } else {
            let open = NSOpenPanel()
            open.allowsMultipleSelection = false
            open.canChooseDirectories = false
            open.allowedContentTypes = [type, .json]
            open.prompt = "Import"
            panel = open
        }
        return await panel.begin() == .OK ? panel.url : nil
    }

    @objc func clearRecentFiles(_ sender: Any?) { RecentFiles.shared.clear() }

    /// SQL files that were opened while there was no workspace.
    private var waitingFiles: [URL] = []
    private var recentFiles: RecentFiles?

    /// Files that were opened while the app was locked.
    private var lockedFiles: [URL] = []

    /// Links and files that came before the app had started; `nil` afterwards.
    private var earlyURLs: [URL]? = []

    func application(_ application: NSApplication, open urls: [URL]) {
        if earlyURLs != nil {
            earlyURLs? += urls
            return
        }
        if lock.isLocked {
            lockedFiles += urls
            curtain.showPasscode()
            return
        }
        // From the Finder: a SQL file, for an editor of the workspace in front, a SQLite database, or a connection file.
        for url in urls {
            guard url.isFileURL else {
                Task { await openLink(url.absoluteString) }
                continue
            }
            if url.pathExtension.lowercased() == "sql" {
                if let front = NSApp.orderedWindows.lazy.compactMap({ $0.windowController as? WorkspaceWindowController }).first {
                    front.model.openFile(url)
                    show(front.window)
                } else {
                    // It is shown in the workspace that is opened next.
                    waitingFiles.append(url)
                    showWelcomeWindow()
                }
                continue
            }
            if url.pathExtension.lowercased() != ConnectionExport.fileExtension, ConnectionLink.isSQLiteFile(url) {
                let saved = welcomeModel.store.allConnections.first { $0.driver == .sqlite && ($0.filePath as NSString).expandingTildeInPath == url.path }
                var link = ConnectionLink(file: url)
                if let saved { link.connection = saved }
                Task { await open(link) }
                continue
            }
            showWelcomeWindow()
            welcomeModel.importFile(at: url)
        }
    }

    /// A connection URL from another app or the shell.
    private func openLink(_ text: String) async {
        do {
            let link = try ConnectionLink(text)
            // A condition written by hand is run as it is, and any web page can hold such a link.
            if case .raw(let condition) = link.landing.filter {
                guard await ConnectionQuestionWindows().confirm(
                    title: "Open this link?",
                    message: "It connects to \(link.connection.subtitle) and reads \(link.landing.item ?? "a table") with a condition of its own. Open it only when you know where the link comes from.",
                    detail: condition, button: "Open"
                ) else { return }
            }
            await open(link)
        } catch {
            showWelcomeWindow()
            welcomeModel.tell("The link could not be opened", error.localizedDescription)
        }
    }

    private func open(_ link: ConnectionLink) async {
        if link.password != nil || link.sshPassword != nil {
            connector?.lend(password: link.password, sshPassword: link.sshPassword, to: link.connection.id)
        }
        let front = link.opensInFrontWindow ? NSApp.orderedWindows.lazy.compactMap { $0.windowController as? WorkspaceWindowController }.first : nil
        guard let reason = await openWorkspace(link.connection, in: front, landing: link.landing), !reason.isEmpty else { return }
        // The message about another link is read first.
        while welcomeModel.alert != nil { try? await Task.sleep(for: .milliseconds(200)) }
        showWelcomeWindow()
        welcomeModel.tell("Could not connect to \(link.connection.title)", reason)
    }

    /// Brings a window forward; to the very front only when the app is in front.
    private func show(_ window: NSWindow?) {
        if lock.isLocked {
            curtain.keep(window)
            return
        }
        if NSApp.isActive {
            window?.makeKeyAndOrderFront(nil)
        } else {
            window?.orderFront(nil)
        }
    }

    /// Hands a connection that was edited in the form to its open workspace window.
    private func followConnections() {
        guard !workspaces.isEmpty else { return }
        withObservationTracking {
            for connection in welcomeModel.store.allConnections {
                for model in openModels where model.connection.id == connection.id { model.update(connection) }
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.followConnections() }
        }
    }

    // MARK: Commands of the app itself (see `AppCommands`)

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(AppCommands.chooseStyle(_:)):
            let id = item.representedObject as? String
            item.state = id == appearanceStore.lightStyle.id || id == appearanceStore.darkStyle.id ? .on : .off
            return true
        case #selector(AppCommands.followSystemTheme(_:)):
            item.state = appearanceStore.mode == .auto ? .on : .off
            return true
        case #selector(AppCommands.toggleSetupLog(_:)):
            item.state = SetupLog.shared.isOn ? .on : .off
            item.toolTip = "Writes how SSH tunnels and bash scripts of connections went to \(SetupLog.shared.file.path)"
            return true
        case #selector(AppCommands.showSetupLog(_:)):
            return SetupLog.shared.exists
        case #selector(AppCommands.selectNextWorkspace(_:)), #selector(AppCommands.selectPreviousWorkspace(_:)):
            return openModels.count > 1
        default:
            return true
        }
    }

    /// "File > New Workspace": the connection list, to open another connection.
    @objc func newWorkspace(_ sender: Any?) {
        showWelcomeWindow()
    }

    @objc func openConnection(_ sender: Any?) {
        showWelcomeWindow()
    }

    @objc func newConnection(_ sender: Any?) {
        showWelcomeWindow()
        welcomeModel.newConnection()
    }

    /// ⌘W in a window that has no tabs closes the window.
    @objc func closeTab(_ sender: Any?) {
        (NSApp.keyWindow ?? NSApp.mainWindow)?.performClose(sender)
    }

    /// Chosen with no workspace in front: the style becomes the standard one.
    @objc func chooseStyle(_ sender: Any?) {
        guard let id = (sender as? NSMenuItem)?.representedObject as? String, let style = appearanceStore.themes.style(id) else { return }
        if style.isDark {
            appearanceStore.darkStyle = style
        } else {
            appearanceStore.lightStyle = style
        }
        appearanceStore.show(style)
    }

    /// Theme > Auto: light and dark follow macOS again.
    @objc func followSystemTheme(_ sender: Any?) { appearanceStore.mode = .auto }

    @objc func importThemesFromGit(_ sender: Any?) {
        showThemeSettings(sender)
        settingsWindow?.model.themes.showGit()
    }

    @objc func importThemesFromFiles(_ sender: Any?) {
        showThemeSettings(sender)
        settingsWindow?.model.themes.importFiles()
    }

    @objc func selectNextWorkspace(_ sender: Any?) {
        stepWorkspace(by: 1)
    }

    @objc func selectPreviousWorkspace(_ sender: Any?) {
        stepWorkspace(by: -1)
    }

    private func stepWorkspace(by offset: Int) {
        let models = openModels
        guard models.count > 1 else { return }
        // The workspace in front: the key window, or (in the background, where no window is key) the first in window order.
        let order = NSApp.orderedWindows
        let window = workspaces.first { $0.window?.isKeyWindow == true }
            ?? order.lazy.compactMap { window in self.workspaces.first { $0.window === window } }.first ?? workspaces[0]
        let front = models.firstIndex { $0 === window.model } ?? 0
        bringForward(models[(front + offset + models.count) % models.count])
    }

    // MARK: Backup and restore

    private var backupWindows: [BackupMode: BackupWindowController] = [:]

    private func showBackup(_ mode: BackupMode) {
        guard let connector else { return }
        // A window that is busy stays; one that is idle starts fresh, with the list as it is now.
        if let open = backupWindows[mode], open.model.isRunning || open.window?.isVisible == true {
            show(open.window)
            return
        }
        let model = BackupModel(mode: mode, connections: welcomeModel.store.allConnections, services: Self.backupServices(connector))
        let controller = BackupWindowController(model: model)
        backupWindows[mode] = controller
        show(controller.window)
        // The connection of the window in front is offered first.
        if let front = frontConnection {
            Task { await model.pickConnection(front.id) }
        }
    }

    private var frontConnection: SavedConnection? {
        workspaces.first(where: { $0.window?.isMainWindow == true })?.model.connection ?? (workspaces.count == 1 ? workspaces[0].model.connection : nil)
    }

    private static func backupServices(_ connector: CoreConnector) -> BackupServices {
        BackupServices(
            databases: { try await connector.databaseNames(of: $0) },
            createDatabase: { try await connector.createDatabase(named: $1, on: $0) },
            access: { try await connector.access(to: $0) },
            facts: { try await connector.facts(of: $0, database: $1) },
            tools: { DumpToolFinder.installed($0) },
            runner: ProcessDumpRunner()
        )
    }

    // MARK: Sync and scheduled tasks

    private var syncWindow: SyncWindowController?
    private var historyWindow: TaskHistoryWindowController?
    private var startedForTasks = false
    /// Always on this Mac: in a synced folder two Macs would run the same tasks.
    private var tasksFolder: URL { DataFolders().standard(.others).appendingPathComponent("tasks", isDirectory: true) }

    private func storedPassword(_ connection: SavedConnection) -> String? { (try? secrets?.secret(.password, for: connection.id)) ?? nil }

    @objc func syncDatabase(_ sender: Any?) {
        guard let connector else { return }
        if let open = syncWindow, open.model.isRunning || open.window?.isVisible == true {
            show(open.window)
            return
        }
        let model = SyncModel(
            connections: welcomeModel.store.allConnections, services: Self.backupServices(connector),
            backupFolder: tasksFolder.appendingPathComponent("saved targets", isDirectory: true), password: { [weak self] in self?.storedPassword($0) }
        )
        model.onEnd = { title, text in if !NSApp.isActive { Notices.shared.post(title, text) } }
        model.makeTask = { [weak self] task in
            guard let self, let tasks = welcomeModel.tasks else { return }
            showWelcomeWindow()
            tasks.isShown = true
            tasks.edit(task)
        }
        let controller = SyncWindowController(model: model)
        syncWindow = controller
        show(controller.window)
        if let front = frontConnection, DumpFamily(front.driver) != nil { Task { await model.pick(front, .from) } }
    }

    @objc func showTaskHistory(_ sender: Any?) { _ = openHistory() }
    private func openHistory() -> TaskHistoryModel? {
        guard let center = welcomeModel.tasks?.center else { return nil }
        let controller = historyWindow ?? TaskHistoryWindowController(center: center)
        historyWindow = controller
        show(controller.window)
        return controller.model
    }

    /// The clock of the scheduled tasks, from the start of the app to its end.
    private func startTasks() {
        startedForTasks = UserDefaults.standard.bool(forKey: TaskStarter.argument)
        if startedForTasks {
            // The app is open already: its own clock does the work.
            let own = ProcessInfo.processInfo.processIdentifier
            if let id = Bundle.main.bundleIdentifier, NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != own }) { exit(0) }
            NSApp.setActivationPolicy(.accessory)
        }
        let store = welcomeModel.store
        guard let connector else { return }
        let center = TaskCenter(folder: tasksFolder, connection: { store.connection($0) }, services: { Self.backupServices(connector) }, password: { [weak self] in self?.storedPassword($0) })
        center.notify = { Notices.shared.post($0, $1, run: $2) }
        let tasks = TaskListModel(center: center, connections: { store.allConnections }, databases: { try await connector.databaseNames(of: $0) })
        tasks.showHistory = { [weak self] in _ = self?.openHistory() }
        welcomeModel.tasks = tasks
        welcomeModel.syncDatabase = { [weak self] in
            switch $0 {
            case 1: self?.showBackup(.backup)
            case 2: self?.showBackup(.restore)
            default: self?.syncDatabase(nil)
            }
        }
        Notices.shared.onOpen = { [weak self] run in
            guard let self, !lock.isLocked, let history = openHistory() else { return }
            NSApp.activate()
            history.viewing = center.runs.first { $0.id == run }
        }
        center.onChange = { [weak self] in self?.updateStarter() }
        followStarter()
        center.start()
        guard startedForTasks else { return }
        Task { [weak self] in
            await center.waitForAll()
            // Time for the notification to reach macOS.
            try? await Task.sleep(for: .seconds(2))
            if self?.startedForTasks == true, !center.isBusy { NSApp.terminate(nil) }
        }
    }

    private func followStarter() {
        withObservationTracking { _ = AppSettings.shared.startsForTasks } onChange: { [weak self] in
            Task { @MainActor in self?.updateStarter(); self?.followStarter() }
        }
    }

    private func updateStarter() {
        guard let tasks = welcomeModel.tasks?.center.tasks else { return }
        #if DEBUG
        // Only an installed app is started by macOS.
        if UserDefaults.standard.string(forKey: "connections.file") != nil { return }
        #endif
        let isOn = AppSettings.shared.startsForTasks
        Task {
            do { try await TaskStarter().update(isOn: isOn, tasks: tasks) } catch {
                AppSettings.shared.startsForTasks = false
                welcomeModel.tell("TableGlass cannot be started for its tasks", error.localizedDescription)
            }
        }
    }

    // MARK: AI agents

    private var desk: AgentDesk?
    private var mcp: MCPCenter?
    private var activityWindow: ActivityWindowController?

    /// A link to a database of its own, without a window.
    private func hiddenLink(_ connection: SavedConnection, _ database: String?) -> WorkspaceModel {
        let model = WorkspaceModel(connection: connection, connector: connector)
        model.passwordReader = { [weak self] in self?.storedPassword(connection) }
        model.settings = AppSettings.shared
        model.openedDatabase = database
        model.otherWorkspaces = { [weak self] in self?.openModels ?? [] }
        return model
    }

    private func startAgents() {
        let store = welcomeModel.store
        var environment = AgentEnvironment(
            connections: { store.allConnections },
            workspaces: { [weak self] in self?.openModels ?? [] },
            open: { [weak self] connection, database, newWindow in
                guard let self else { return "" }
                let host = newWindow ? nil : workspaces.first { $0.window?.isMainWindow == true } ?? workspaces.last
                return await openWorkspace(connection, database: database, in: host)
            },
            close: { [weak self] in self?.closeForAgent($0) },
            link: { [weak self] in self?.hiddenLink($0, $1) ?? WorkspaceModel(connection: $0) },
            show: { [weak self] model in
                self?.bringForward(model)
                #if DEBUG
                if DebugDriver.keepsWindowsHidden { return }
                #endif
                NSApp.activate()
            }
        )
        environment.groups = { id in
            var groups: [(id: UUID, name: String)] = [], at = store.parent(of: id)
            while let group = at, groups.count < 50 {
                groups.insert((group, store.group(group)?.name ?? ""), at: 0)
                at = store.parent(of: group)
            }
            return groups
        }
        environment.isLocked = { [weak self] in self?.lock.isLocked ?? true }
        if let secrets {
            environment.library = AgentLibrary(
                store: store, secrets: secrets,
                ask: { title, message, detail, button in
                    #if DEBUG
                    let comesForward = !DebugDriver.keepsWindowsHidden
                    #else
                    let comesForward = true
                    #endif
                    if comesForward { NSApp.activate() }
                    return await ConnectionQuestionWindows().confirm(title: title, message: message, detail: detail, button: button)
                },
                openTogether: { [weak self] in await self?.openTogether($0) ?? OpenedTogether() }
            )
        }
        let desk = AgentDesk(environment: environment)
        self.desk = desk
        // Always on this Mac: tokens and the log belong to it, not to a synced folder.
        let folder = DataFolders().standard(.others).appendingPathComponent("mcp", isDirectory: true)
        let secrets: NamedSecrets = UserDefaults.standard.bool(forKey: "secrets.memory") ? MemoryNamedSecrets() : KeychainNamedSecrets()
        let center = MCPCenter(desk: desk, folder: folder, secrets: secrets)
        mcp = center
        // An app started for its tasks quits again; the server is for one that stays.
        if !startedForTasks { center.start() }
        ChatModel.folder = DataFolders().standard(.others).appendingPathComponent("chats", isDirectory: true)
        ChatSettings.openPane = { [weak self] in
            self?.showPreferences(nil)
            self?.settingsWindow?.model.search = ""
            self?.settingsWindow?.model.pane = .ai
        }
        prepareBoards(DataFolders.running[.others] ?? QueryLibrary.standardFolder())
    }

    private func closeForAgent(_ model: WorkspaceModel) {
        guard let window = workspaces.first(where: { $0.workspaces.contains(model) }) else { return }
        if window.workspaces.remove(model) { Task { await model.disconnect() } } else { window.window?.close() }
    }

    @objc func showMCPServer(_ sender: Any?) {
        showPreferences(sender)
        settingsWindow?.model.search = ""
        settingsWindow?.model.pane = .mcp
    }

    @objc func showMCPActivity(_ sender: Any?) {
        guard let mcp else { return }
        let controller = activityWindow ?? ActivityWindowController(center: mcp)
        activityWindow = controller
        show(controller.window)
    }

    @objc func backupDatabase(_ sender: Any?) { showBackup(.backup) }
    @objc func restoreDatabase(_ sender: Any?) { showBackup(.restore) }

    /// "File > New SQL Viewer", with no workspace window in front: in the app's own style.
    @objc func newSQLViewer(_ sender: Any?) {
        let dark = AppearanceStore.isDark
        SQLViewerWindows.choose(style: dark ? appearanceStore.darkStyle : appearanceStore.lightStyle)
    }

    // MARK: Updates

    private lazy var updates: UpdateModel = {
        var environment = UpdateEnvironment(
            current: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init) ?? AppVersion("0")!,
            app: Bundle.main.bundleURL, fetch: UpdateEnvironment.fetch, quit: { NSApp.terminate(nil) }
        )
        #if DEBUG
        // `-updates.feed <url>`: another place to ask, for trying updates out.
        if let feed = UserDefaults.standard.string(forKey: "updates.feed"), let url = URL(string: feed) {
            let folder = url.deletingLastPathComponent()
            environment.feed = UpdateFeed(latest: url, downloads: folder.absoluteString, page: folder, allowsHTTP: true)
        }
        #endif
        let model = UpdateModel(environment)
        model.show = { [weak self] takesKeyboard in self?.showUpdateWindow(takesKeyboard) }
        return model
    }()
    private lazy var updateWindow = UpdateWindowController(updates)
    private var updateTimer: Timer?

    private func startUpdates() {
        guard !startedForTasks else { return }
        updates.reportProblem()
        #if DEBUG
        if UserDefaults.standard.string(forKey: "updates.feed") == nil { return }
        #endif
        Task {
            try? await Task.sleep(for: .seconds(5))
            await checkForUpdatesByItself()
        }
        // Looks every hour whether a day has gone by.
        updateTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = Task { await self?.checkForUpdatesByItself() } }
        }
    }

    private func checkForUpdatesByItself() async {
        guard AppSettings.shared.checksForUpdates, !lock.isLocked, !startedForTasks else { return }
        await updates.checkByItself()
    }

    private func showUpdateWindow(_ takesKeyboard: Bool) {
        guard !lock.isLocked else { return }
        if takesKeyboard { show(updateWindow.window) } else { updateWindow.window?.orderFront(nil) }
    }

    @objc func checkForUpdates(_ sender: Any?) {
        if lock.isLocked { return curtain.showPasscode() }
        Task { await updates.checkNow() }
    }

    @objc func showPreferences(_ sender: Any?) {
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(appearanceStore: appearanceStore, lock: lock)
            settingsWindow?.model.connections = welcomeModel
            settingsWindow?.model.ai = AIPaneModel()
            if let mcp {
                let pane = MCPPaneModel(center: mcp)
                pane.showActivity = { [weak self] in self?.showMCPActivity(nil) }
                settingsWindow?.model.mcp = pane
            }
        }
        show(settingsWindow?.window)
    }

    /// "Theme > Theme Settings" opens the same pane.
    @objc func showThemeSettings(_ sender: Any?) {
        showPreferences(sender)
        settingsWindow?.model.search = ""
        settingsWindow?.model.pane = .themes
    }

    /// "Change Shortcut Keys..." in the run menu of an editor.
    @objc func showKeymapSettings(_ sender: Any?) {
        showPreferences(sender)
        settingsWindow?.model.search = ""
        settingsWindow?.model.pane = .keymap
    }

    @objc func openChangelogs(_ sender: Any?) {
        NSWorkspace.shared.open(URL(string: "https://github.com/enf-alan/table-glass/releases")!)
    }

    @objc func toggleSetupLog(_ sender: Any?) { SetupLog.shared.isOn.toggle() }

    @objc func showSetupLog(_ sender: Any?) { NSWorkspace.shared.activateFileViewerSelecting([SetupLog.shared.file]) }

    @objc func reportBug(_ sender: Any?) {
        NSWorkspace.shared.open(URL(string: "https://github.com/enf-alan/table-glass/issues")!)
    }

    /// The welcome window's controller also runs the connection form window.
    private func makeWelcomeWindow() {
        if welcomeWindow == nil {
            welcomeWindow = WelcomeWindowController(model: welcomeModel, appearanceStore: appearanceStore)
        }
    }

    private func showWelcomeWindow() {
        makeWelcomeWindow()
        show(welcomeWindow?.window)
    }
}
