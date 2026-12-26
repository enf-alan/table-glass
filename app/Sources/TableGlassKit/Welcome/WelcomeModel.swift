import Foundation
import Observation

/// Everything the welcome window does, without any drawing: search, selection,
/// the sheets it opens and the actions of its buttons and menus.
@MainActor
@Observable
public final class WelcomeModel {
    /// The app's settings; without them (tests) a new connection starts in Silent Mode.
    @ObservationIgnored public var settings: AppSettings?
    /// A window that slides down over the welcome window.
    public enum Sheet: Identifiable {
        case driverChooser(DriverChooserModel)
        case form(ConnectionFormModel)
        case group(GroupEditorModel)
        case importURL(ImportURLModel)
        case export(ExportModel)
        case importFile(ImportFileModel)

        public var id: UUID {
            switch self {
            case .driverChooser(let model): model.id
            case .form(let model): model.id
            case .group(let model): model.id
            case .importURL(let model): model.id
            case .export(let model): model.id
            case .importFile(let model): model.id
            }
        }
    }

    /// A question or a message shown as an alert.
    public struct Alert: Identifiable {
        public let id = UUID()
        public let title: String
        public let message: String
        /// The label of the button that goes ahead; `nil` for a plain message with "OK".
        public let confirmLabel: String?
        public let isDestructive: Bool
        public let confirm: @MainActor () -> Void
    }

    /// The scheduled tasks, shown in the place of the list.
    @ObservationIgnored public var tasks: TaskListModel?
    @ObservationIgnored public var syncDatabase: @MainActor (Int) -> Void = { _ in }
    public let store: ConnectionStore
    public var search = ""
    /// Raised by ⌘F to put the keyboard in the search field.
    public private(set) var searchRequest = 0
    public func focusSearch() { searchRequest += 1 }
    public var selection: UUID?
    public var sheet: Sheet?
    public var alert: Alert?

    @ObservationIgnored private let secrets: SecretStore
    @ObservationIgnored private let tester: ConnectionTester?
    /// Puts text on the clipboard.
    @ObservationIgnored public var copy: @MainActor (String) -> Void = { _ in }
    /// Opens a workspace for a connection.
    /// It returns `nil` once the workspace is open, or the reason it could not connect.
    @ObservationIgnored public var connect: @MainActor (SavedConnection) async -> String? = { _ in nil }
    /// Opens connections side by side in one window, and names those that could not be opened.
    @ObservationIgnored public var connectTogether: @MainActor ([SavedConnection]) async -> [OpenFailure] = { _ in [] }
    /// The connection being opened from the list; its row shows that.
    public private(set) var connectingID: UUID?

    public init(store: ConnectionStore, secrets: SecretStore, tester: ConnectionTester? = nil) {
        self.store = store
        self.secrets = secrets
        self.tester = tester
    }

    public var rows: [ConnectionStore.Row] {
        store.rows(search: search)
    }

    public var isSearching: Bool {
        !search.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// The group a new item goes into: the selected group, or the group of the selected connection.
    public var targetGroup: UUID? {
        guard let selection else { return nil }
        if store.group(selection) != nil {
            return selection
        }
        return store.parent(of: selection)
    }

    // MARK: Connections

    /// "+" and "New > Connection...": opens the driver chooser.
    public func newConnection() {
        let chooser = DriverChooserModel()
        let group = targetGroup
        chooser.onCreate = { [weak self] driver in
            var connection = SavedConnection(driver: driver)
            // Settings > Security > Default Safe Mode for new connection.
            connection.safeMode = self?.settings?.defaultSafeMode ?? .silent
            self?.openForm(connection, isNew: true, group: group)
        }
        chooser.onNewGroup = { [weak self] in self?.newGroup() }
        chooser.onImportURL = { [weak self] in self?.importFromURL() }
        chooser.onImportFile = { [weak self] in
            self?.sheet = nil
            self?.importFromFile()
        }
        sheet = .driverChooser(chooser)
    }

    public func edit(_ id: UUID) {
        if let connection = store.connection(id) {
            openForm(connection, isNew: false, group: nil)
        } else if let group = store.group(id) {
            editGroup(group)
        }
    }

    /// The form for a connection that was opened by a link: saving puts it in the list.
    public func keep(_ connection: SavedConnection, password: String?, sshPassword: String?) {
        openForm(connection, isNew: true, group: nil, password: password, sshPassword: sshPassword)
    }

    private func openForm(
        _ connection: SavedConnection, isNew: Bool, group: UUID?,
        password: String? = nil, sshPassword: String? = nil
    ) {
        sheet = .form(ConnectionFormModel(
            connection: connection, isNew: isNew, group: group,
            store: store, secrets: secrets, tester: tester,
            password: password, sshPassword: sshPassword
        ))
    }

    /// The form's "Save": saves and closes.
    public func saveForm(_ form: ConnectionFormModel) {
        guard form.save() else { return }
        selection = form.draft.id
        sheet = nil
    }

    /// The form's "Connect": saves, closes and opens the connection.
    public func connectForm(_ form: ConnectionFormModel) {
        Task { await connectFormNow(form) }
    }

    /// Saves the form and connects. The form stays open with the reason when the
    /// connection fails, and closes when the workspace is open.
    public func connectFormNow(_ form: ConnectionFormModel) async {
        guard form.message != .connecting, form.save() else { return }
        selection = form.draft.id
        form.message = .connecting
        if let reason = await connect(form.draft) {
            form.message = .failure(reason)
        } else {
            form.message = nil
            if case .form(let open) = sheet, open === form {
                sheet = nil
            }
        }
    }

    /// Double-click, Return or "Connect" on a row. On a group it opens or closes the group.
    /// Connects to a connection of the list; a failure is shown as a message.
    public func openConnectionNow(_ id: UUID) async {
        guard connectingID == nil, let connection = store.connection(id) else { return }
        connectingID = id
        defer { connectingID = nil }
        if let reason = await connect(connection), !reason.isEmpty {
            alert = Alert(
                title: "Could not connect to \(connection.title)", message: reason,
                confirmLabel: nil, isDestructive: false
            ) {}
        }
    }

    /// "Open All" on a group: its connections in one window. Those that fail are named, and the others open.
    public func openAllNow(_ group: UUID) async {
        let connections = store.connections(inGroup: group)
        guard connectingID == nil, !connections.isEmpty else { return }
        connectingID = group
        defer { connectingID = nil }
        if let problem = OpenFailure.message(await connectTogether(connections)) { tell(problem.title, problem.text) }
    }

    public func openAll(_ group: UUID) { Task { await openAllNow(group) } }

    public func open(_ id: UUID) {
        if store.connection(id) != nil {
            Task { await openConnectionNow(id) }
        } else if let group = store.group(id) {
            attempt { try store.setExpanded(id, !group.isExpanded) }
        }
    }

    public func duplicate(_ id: UUID) {
        attempt {
            guard let copy = try store.duplicate(id) else { return }
            try secrets.copyAll(from: id, to: copy.id)
            selection = copy.id
        }
    }

    /// Asks, then deletes a connection, or a group with everything in it.
    public func requestDelete(_ id: UUID) {
        if store.source(id) != nil { return requestRemoveSource(id) }
        guard let item = store.item(id) else { return }
        let (title, message): (String, String)
        switch item {
        case .connection(let connection):
            let source = store.holder(of: id)
            title = "Delete the connection \"\(connection.title)\"?"
            message = [
                connection.subtitle,
                source.map { "It is in \"\($0.name)\" and goes away for everyone who uses that folder." },
                "Its saved passwords are removed from the Keychain too. This cannot be undone.",
            ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        case .group(let group):
            let count = ConnectionStore.count(in: group)
            title = "Delete the group \"\(group.name)\"?"
            message = count == 0
                ? "The group is empty."
                : (store.holder(of: id).map { "It is in \"\($0.name)\" and goes away for everyone who uses that folder. " } ?? "") + "The \(count) connection\(count == 1 ? "" : "s") inside it \(count == 1 ? "is" : "are") deleted too, with their saved passwords. This cannot be undone."
        }
        alert = Alert(title: title, message: message, confirmLabel: "Delete", isDestructive: true) { [weak self] in
            self?.delete(id)
        }
    }

    private func delete(_ id: UUID) {
        attempt {
            for removed in try store.delete(id) {
                try? secrets.removeAll(for: removed)
            }
            if selection == id {
                selection = nil
            }
        }
    }

    /// Reset of the passcode: every connection and group goes, with the passwords.
    func removeEverything() throws {
        sheet = nil
        selection = nil
        for item in store.items {
            for removed in try store.delete(item.id) { try secrets.removeAll(for: removed) }
        }
        // Shared connections stay in their folders for the others.
        for source in store.sources {
            for connection in source.store.allConnections { try secrets.removeAll(for: connection.id) }
            store.removeSource(source.id)
        }
    }

    /// "Copy as URL". Asks first when the connection is in a safe mode, because
    /// the URL holds its passwords.
    public func copyAsURL(_ id: UUID) {
        guard let connection = store.connection(id) else { return }
        let doCopy: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            let password = try? secrets.secret(.password, for: id)
            let sshPassword = try? secrets.secret(.sshPassword, for: id)
            copy(ConnectionURL.string(for: connection, password: password ?? nil, sshPassword: sshPassword ?? nil))
        }
        if connection.safeMode.isProtected {
            alert = Alert(
                title: "Copy the URL of \"\(connection.title)\"?",
                message: "This connection is in \(connection.safeMode.label). The URL contains its passwords in plain text.",
                confirmLabel: "Copy", isDestructive: false, confirm: doCopy
            )
        } else {
            doCopy()
        }
    }

    // MARK: Import

    public func importFromURL() {
        let model = ImportURLModel()
        let group = targetGroup
        model.onImport = { [weak self] parsed in
            // The form opens filled in, so the details can be checked before saving.
            self?.openForm(
                parsed.connection, isNew: true, group: group,
                password: parsed.password, sshPassword: parsed.sshPassword
            )
        }
        sheet = .importURL(model)
    }

    // MARK: Export and import files

    /// Asks where to save an export file; `nil` when the user cancels.
    @ObservationIgnored public var chooseExportFile: @MainActor (String) async -> URL? = { _ in nil }
    /// Asks which export file to import; `nil` when the user cancels.
    @ObservationIgnored public var chooseImportFile: @MainActor () async -> URL? = { nil }

    /// Opens the export window for one connection or group, or with `nil` for the whole list.
    public func export(_ id: UUID?) {
        let items: [LibraryItem]
        let title: String
        let name: String
        if let id, let item = store.item(id) {
            items = [item]
            if case .group = item {
                title = "Export the group \"\(item.name)\""
            } else {
                title = "Export \"\(item.name)\""
            }
            name = item.name
        } else {
            items = store.items
            title = "Export all connections"
            name = "TableGlass connections"
        }
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
        let model = ExportModel(
            title: title, suggestedName: safe + "." + ConnectionExport.fileExtension,
            items: items, tags: store.tags, secrets: secrets
        )
        model.chooseFile = { [weak self] suggested in await self?.chooseExportFile(suggested) }
        sheet = .export(model)
    }

    public func importFromFile() {
        Task { await importFromFileNow() }
    }

    public func importFromFileNow() async {
        guard let url = await chooseImportFile() else { return }
        importFile(at: url)
    }

    /// Imports an export file. A protected one asks for its password first.
    public func importFile(at url: URL) {
        do {
            let data = try Data(contentsOf: url)
            if try ConnectionExport.isProtected(data) {
                let model = ImportFileModel(fileName: url.lastPathComponent, data: data)
                model.onImport = { [weak self] contents in
                    self?.sheet = nil
                    self?.finishImport(contents)
                }
                sheet = .importFile(model)
            } else {
                finishImport(try ConnectionExport.decode(data))
            }
        } catch {
            alert = Alert(
                title: "\"\(url.lastPathComponent)\" could not be imported", message: error.localizedDescription,
                confirmLabel: nil, isDestructive: false, confirm: {}
            )
        }
    }

    private func finishImport(_ contents: ConnectionExport.Contents) {
        guard !contents.items.isEmpty else {
            alert = Alert(
                title: "Nothing to import", message: "The file has no connections.",
                confirmLabel: nil, isDestructive: false, confirm: {}
            )
            return
        }
        attempt {
            let renewed = ConnectionExport.withNewIDs(contents.items)
            try store.importItems(renewed.items, tags: contents.tags)
            for (old, new) in renewed.ids {
                for (kind, value) in contents.secrets[old.uuidString] ?? [:] {
                    if let kind = SecretKind(rawValue: kind) {
                        try secrets.setSecret(value, kind, for: new)
                    }
                }
            }
            search = ""
            selection = renewed.items.first?.id
            let count = ExportModel.count(connections: contents.connections.count, groups: contents.groupCount)
            let withPasswords = contents.secrets.isEmpty ? "The file had no passwords in it." : "Passwords from the file were stored too."
            alert = Alert(
                title: "Imported \(count)", message: "They are at the end of the list. \(withPasswords)",
                confirmLabel: nil, isDestructive: false, confirm: {}
            )
        }
    }

    // MARK: Groups

    public func newGroup() {
        let parent = targetGroup
        let editor = GroupEditorModel(name: "", icon: "")
        editor.onSave = { [weak self] name, icon in
            self?.attempt {
                guard let self else { return }
                let group = try self.store.addGroup(name: name, icon: icon, in: parent)
                self.selection = group.id
            }
        }
        sheet = .group(editor)
    }

    private func editGroup(_ group: ConnectionGroup) {
        let editor = GroupEditorModel(name: group.name, icon: group.icon, isNew: false)
        editor.isSource = store.source(group.id) != nil
        editor.onSave = { [weak self] name, icon in
            self?.attempt { try self?.store.updateGroup(group.id, name: name, icon: icon) }
        }
        sheet = .group(editor)
    }

    public func move(_ id: UUID, to group: UUID?) {
        attempt { try store.move(id, to: group) }
    }

    public func sort(by order: ConnectionSort) {
        attempt { try store.sort(by: order) }
    }

    // MARK: Sources of shared connections

    /// Asks for a folder; `nil` when the user cancels.
    @ObservationIgnored public var chooseFolder: @MainActor () async -> URL? = { nil }

    public func addSource() {
        Task { if let folder = await chooseFolder() { addSource(folder) } }
    }

    func addSource(_ folder: URL) {
        attempt {
            try store.addSource(folder)
            search = ""
            selection = store.sources.last?.id
        }
    }

    static func removalText(_ source: ConnectionSource) -> String {
        let count = source.store.allConnections.count
        return "\(source.folder.path)\n\(count) connection\(count == 1 ? "" : "s"). The folder and its connections stay as they are; the passwords saved on this Mac stay in the Keychain."
    }

    func requestRemoveSource(_ id: UUID) {
        guard let source = store.source(id) else { return }
        alert = Alert(
            title: "Remove \"\(source.name)\" from the list?",
            message: Self.removalText(source),
            confirmLabel: "Remove", isDestructive: true
        ) { [weak self] in
            self?.store.removeSource(id)
            if self?.selection == id { self?.selection = nil }
        }
    }

    // MARK: A list that cannot be read

    public func retryLoad() {
        store.load()
    }

    public func requestReset() {
        alert = Alert(
            title: "Start with an empty connection list?",
            message: "The file that cannot be read is kept next to the new one, under the name connections-unreadable-….json.",
            confirmLabel: "Reset", isDestructive: true
        ) { [weak self] in
            self?.attempt { try self?.store.reset() }
        }
    }

    // MARK: Errors

    public func ask(_ title: String, _ message: String, button: String, confirm: @escaping @MainActor () -> Void) {
        alert = Alert(title: title, message: message, confirmLabel: button, isDestructive: true, confirm: confirm)
    }

    public func tell(_ title: String, _ message: String) {
        alert = Alert(title: title, message: message, confirmLabel: nil, isDestructive: false) {}
    }

    /// Runs a change and shows what went wrong, if anything did.
    private func attempt(_ change: () throws -> Void) {
        do {
            try change()
        } catch {
            alert = Alert(
                title: "That did not work", message: error.localizedDescription,
                confirmLabel: nil, isDestructive: false, confirm: {}
            )
        }
    }
}

extension ConnectionStore {
    /// How many connections a group holds, counting groups inside it.
    static func count(in group: ConnectionGroup) -> Int {
        group.items.reduce(0) { total, item in
            switch item {
            case .connection: total + 1
            case .group(let inner): total + count(in: inner)
            }
        }
    }
}

/// The driver chooser: a grid of database types with a search field.
@MainActor
@Observable
public final class DriverChooserModel: Identifiable {
    public nonisolated let id = UUID()
    public var search = ""
    public var selection: Driver? = .postgres

    @ObservationIgnored public var onCreate: @MainActor (Driver) -> Void = { _ in }
    @ObservationIgnored public var onNewGroup: @MainActor () -> Void = {}
    @ObservationIgnored public var onImportURL: @MainActor () -> Void = {}
    @ObservationIgnored public var onImportFile: @MainActor () -> Void = {}

    public init() {}

    public var drivers: [Driver] {
        let needle = search.trimmingCharacters(in: .whitespaces)
        return Driver.allCases.filter { needle.isEmpty || $0.displayName.localizedCaseInsensitiveContains(needle) }
    }

    /// The driver "Create" would use: the selected one when it is still shown, else the first shown.
    public var chosen: Driver? {
        let shown = drivers
        if let selection, shown.contains(selection) {
            return selection
        }
        return shown.first
    }

    public func create() {
        if let chosen {
            onCreate(chosen)
        }
    }
}

/// The small window for a group's name and icon.
@MainActor
@Observable
public final class GroupEditorModel: Identifiable {
    public nonisolated let id = UUID()
    public var name: String
    public var icon: String
    public let isNew: Bool
    /// A source of shared connections: it has a name, but no icon to choose.
    public var isSource = false

    @ObservationIgnored public var onSave: @MainActor (String, String) -> Void = { _, _ in }

    /// SF Symbols offered as group icons. The first, empty one is the plain folder.
    public static let icons = [
        "", "briefcase", "house", "building.2", "globe", "server.rack", "cloud", "shippingbox",
        "cart", "chart.bar", "person.2", "star", "heart", "flag", "bolt", "wrench.and.screwdriver",
        "flask", "lock", "book", "gamecontroller",
    ]

    public init(name: String, icon: String, isNew: Bool = true) {
        self.name = name
        self.icon = icon
        self.isNew = isNew
    }

    public var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    public var canSave: Bool { !trimmedName.isEmpty }

    /// Returns whether it saved.
    @discardableResult
    public func save() -> Bool {
        guard canSave else { return false }
        onSave(trimmedName, icon)
        return true
    }
}

/// The small window that takes a connection URL.
@MainActor
@Observable
public final class ImportURLModel: Identifiable {
    public nonisolated let id = UUID()
    public var text = "" {
        didSet { error = nil }
    }
    public private(set) var error: String?

    @ObservationIgnored public var onImport: @MainActor (ConnectionURL.Parsed) -> Void = { _ in }

    public init() {}

    /// Returns whether the URL was accepted.
    @discardableResult
    public func importURL() -> Bool {
        do {
            onImport(try ConnectionURL.parse(text))
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}
