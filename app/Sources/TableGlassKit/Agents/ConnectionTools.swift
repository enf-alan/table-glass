import Foundation

/// What the tools that change the connection list work with.
@MainActor
struct AgentLibrary {
    var store: ConnectionStore
    var secrets: SecretStore
    var allowed = AllowedCommands.shared
    var targets = KnownTargets.shared
    /// Asks the user; `false` when they say no.
    var ask: (_ title: String, _ message: String, _ detail: String, _ button: String) async -> Bool
    /// Opens connections side by side in one window.
    var openTogether: ([SavedConnection]) async -> OpenedTogether
}

/// What came of opening a group: the workspaces in its window, in the order of the list, and what did not open.
@MainActor
struct OpenedTogether {
    var workspaces: [WorkspaceModel] = []
    var failures: [OpenFailure] = []
}

/// A connection of a group that did not open. The reason is empty when the user cancelled it.
public struct OpenFailure: Equatable, Sendable {
    public var connection: SavedConnection
    public var reason: String

    public init(connection: SavedConnection, reason: String) {
        self.connection = connection
        self.reason = reason
    }

    var text: String { reason.isEmpty ? "The user cancelled the connection." : reason }

    /// What to tell the user, who knows already what they cancelled.
    static func message(_ failures: [OpenFailure]) -> (title: String, text: String)? {
        let told = failures.filter { !$0.reason.isEmpty }
        guard let first = told.first else { return nil }
        if told.count == 1 { return ("Could not connect to \(first.connection.title)", first.reason) }
        return ("\(told.count) connections could not be opened", told.map { "\($0.connection.title): \($0.reason)" }.joined(separator: "\n\n"))
    }
}

/// The tools that add, change, delete and group saved connections, and open a group.
/// Every change is asked about first, whatever is set for queries. Passwords are neither taken nor told.
enum ConnectionTools {
    static let all: [AgentTool] = [
        AgentTool(
            name: "add_connection", title: "Add Connection",
            about: "Saves a new connection in TableGlass. The user sees all details and is asked first. Never send a password: give a password_command that prints it, or let TableGlass ask the user.",
            parameters: [
                .choice("driver", "The kind of database.", Driver.allCases.map(\.rawValue), needed: true),
                .text("name", "The name in the list.", needed: true),
                .text("group", "The group it goes into: its name, or \"Outer/Inner\". Made when there is none. The top level when left out."),
            ] + details,
            changes: true, category: "Connection"
        ) { desk, caller, input in
            let library = try library(desk, caller)
            guard let driver = input["driver"]?.stringValue.flatMap(Driver.init(rawValue:)) else {
                throw ConnectionFailure("Give the \"driver\": \(Driver.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            var made = SavedConnection(driver: driver)
            made.safeMode = AppSettings.shared.defaultSafeMode
            if !driver.passwordModes.isEmpty { made.passwordMode = .askEveryTime }
            try apply(input, to: &made, library)
            guard !made.name.isEmpty else { throw ConnectionFailure("Give the \"name\".") }
            try check(made, library)
            let place = try place(input["group"], library)
            let detail = lines(made).map { "\($0.name): \($0.value)" } + ["Group: \(place.label)"]
            guard await library.ask(
                "Add the connection \"\(made.name)\"?", ["\(caller.name) wants to save this connection.", shared(place.id, library)].compactMap { $0 }.joined(separator: "\n"),
                detail.joined(separator: "\n"), "Add"
            ) else { throw refused }
            try stillWanted(desk)
            try library.store.add(made, to: try place.make(library.store))
            library.allowed.allow(made.passwordCommand, for: made.id)
            library.targets.remember(made)
            return answer("Saved", made, desk, caller)
        },
        AgentTool(
            name: "update_connection", title: "Update Connection",
            about: "Changes a saved connection. Only the fields you give are changed; an empty text clears one. The user sees what changes and is asked first. Passwords cannot be sent. Use group_connections to put it in another group.",
            parameters: [.text("connection_id", "From list_connections.", needed: true), .text("name", "The name in the list.")] + details,
            changes: true, category: "Connection"
        ) { desk, caller, input in
            let library = try library(desk, caller)
            let old = try writable(input["connection_id"]?.stringValue, library, caller)
            var new = old
            try apply(input, to: &new, library)
            try check(new, library)
            guard new != old else { throw ConnectionFailure("Nothing would change: \(old.title) has these values already.") }

            let before = lines(old), after = lines(new)
            let names = after.map(\.name) + before.map(\.name).filter { name in !after.contains { $0.name == name } }
            let detail = names.compactMap { name -> String? in
                let was = before.first { $0.name == name }?.value, now = after.first { $0.name == name }?.value
                return was == now ? nil : "\(name): \(was ?? "(none)") → \(now ?? "(none)")"
            }
            let moves = KnownTargets.target(of: old) != KnownTargets.target(of: new)
            let forgets = !old.driver.passwordModes.isEmpty && old.passwordMode == .keychain && new.passwordMode != .keychain
            let message = [
                "\(caller.name) wants to change this connection.",
                moves ? "It will connect to another server, which then gets its password. Go on only when you know that server." : nil,
                forgets ? "Its saved password is removed from the Keychain." : nil,
                shared(old.id, library),
            ].compactMap { $0 }.joined(separator: "\n")
            guard await library.ask("Change the connection \"\(old.title)\"?", message, detail.joined(separator: "\n"), "Change") else { throw refused }
            try stillWanted(desk)
            guard library.store.connection(old.id) == old else { throw changedMeanwhile }

            // The saved password belongs to the old server: opening the new one asks before it goes there.
            if moves, library.targets.changed(old) == nil { library.targets.remember(old) }
            try library.store.save(new)
            if new.passwordCommand != old.passwordCommand { library.allowed.allow(new.passwordCommand, for: new.id) }
            if forgets { try library.secrets.setSecret(nil, .password, for: new.id) }
            if old.ssh.isEnabled, !new.ssh.isEnabled {
                try library.secrets.setSecret(nil, .sshPassword, for: new.id)
                try library.secrets.setSecret(nil, .sshKeyPassphrase, for: new.id)
            }
            return answer("Changed", new, desk, caller)
        },
        AgentTool(
            name: "delete_connection", title: "Delete Connection",
            about: "Removes a saved connection and its saved passwords from TableGlass; the database itself is not touched. The user is asked first. It cannot be undone.",
            parameters: [.text("connection_id", "From list_connections.", needed: true)], changes: true, category: "Connection"
        ) { desk, caller, input in
            let library = try library(desk, caller)
            let old = try writable(input["connection_id"]?.stringValue, library, caller)
            let isOpen = desk.environment.workspaces().contains { $0.connection.id == old.id }
            let message = [
                "\(caller.name) wants to delete this connection. Its saved passwords are removed from the Keychain too. This cannot be undone.",
                isOpen ? "It is open now, and stays open until you close it." : nil, shared(old.id, library),
            ].compactMap { $0 }.joined(separator: "\n")
            let detail = lines(old).map { "\($0.name): \($0.value)" } + ["Group: \(path(library.store.parent(of: old.id), library.store))"]
            guard await library.ask("Delete the connection \"\(old.title)\"?", message, detail.joined(separator: "\n"), "Delete") else { throw refused }
            try stillWanted(desk)
            guard library.store.connection(old.id) == old else { throw changedMeanwhile }
            for removed in try library.store.delete(old.id) { try library.secrets.removeAll(for: removed) }
            return AgentAnswer("Deleted \(old.title).", connection: old.title)
        },
        AgentTool(
            name: "group_connections", title: "Group Connections",
            about: "Moves saved connections into a group, which is made when there is none, so that open_group can open them together. The user is asked once for all of them.",
            parameters: [
                .texts("connection_ids", "From list_connections.", needed: true),
                .text("group", "The name of the group, or \"Outer/Inner\". Empty for the top level of the list.", needed: true),
            ], changes: true, category: "Connection"
        ) { desk, caller, input in
            let library = try library(desk, caller)
            guard let ids = input["connection_ids"]?.items, !ids.isEmpty else { throw ConnectionFailure("Give the ids in \"connection_ids\", as a list.") }
            guard input["group"]?.stringValue != nil else { throw ConnectionFailure("Give the name in \"group\".") }
            let place = try place(input["group"], library)
            var moving: [SavedConnection] = []
            for id in ids {
                let connection = try writable(id.stringValue, library, caller)
                guard library.store.holder(of: connection.id) == nil else {
                    throw ConnectionFailure("\(connection.title) is in a shared folder. Only the user can move it, in TableGlass.")
                }
                let isThere = place.missing.isEmpty && library.store.parent(of: connection.id) == place.id
                if !isThere, !moving.contains(where: { $0.id == connection.id }) { moving.append(connection) }
            }
            guard library.store.holder(of: place.id) == nil else { throw ConnectionFailure("\(place.label) is a shared folder. Only the user can move connections there, in TableGlass.") }
            guard !moving.isEmpty else { throw ConnectionFailure("Nothing would change: they are there already.") }

            let count = moving.count == 1 ? "1 connection" : "\(moving.count) connections"
            let isTop = place.id == nil && place.missing.isEmpty
            let title = isTop ? "Move \(count) out of \(moving.count == 1 ? "its group" : "their groups")?" : "Move \(count) to the group \"\(place.label)\"?"
            let message = "\(caller.name) wants to change the list." + (place.missing.isEmpty ? "" : " The group is new.")
            let detail = moving.map { "\($0.title) (\($0.driver.displayName), \(library.store.parent(of: $0.id).map { "now in: " + path($0, library.store) } ?? "in no group now"))" }
            guard await library.ask(title, message, detail.joined(separator: "\n"), "Move") else { throw refused }
            try stillWanted(desk)
            let group = try place.make(library.store)
            for connection in moving { try library.store.move(connection.id, to: group) }
            return AgentAnswer("Moved \(moving.map(\.title).joined(separator: ", ")) to \(isTop ? "the top level of the list" : "the group \(place.label)").")
        },
        AgentTool(
            name: "open_group", title: "Open Group",
            about: "Opens every connection of a group side by side in one window, and returns their workspace_ids. Use it when the user wants the databases of a project. The user sees it, and may be asked for passwords.",
            parameters: [.text("group", "The name of the group, or \"Outer/Inner\"; list_connections shows them.", needed: true)], category: "Connection"
        ) { desk, caller, input in
            let library = try library(desk)
            let wanted = input["group"]?.stringValue ?? ""
            // A group in which it may see nothing does not exist for it.
            let found = try groups(named: wanted, library.store).map { group in library.store.connections(inGroup: group).filter { caller.right($0.id) != nil } }.filter { !$0.isEmpty }
            guard let connections = found.first else { throw ConnectionFailure("There is no group \"\(wanted)\" with connections in it. list_connections shows the groups.") }
            guard found.count == 1 else { throw ConnectionFailure("There are several groups \"\(wanted)\". Give the outer groups too, as in \"Outer/Inner\".") }
            let outcome = await library.openTogether(connections), failures = outcome.failures
            if failures.count == connections.count {
                throw ConnectionFailure("Nothing could be opened.\n" + failures.map { "\($0.connection.title): \($0.text)" }.joined(separator: "\n"))
            }
            var fields = [JSONField("opened", .array(outcome.workspaces.map { AgentTools.about($0, desk, caller) }))]
            if !failures.isEmpty {
                fields.append(JSONField("failed", .array(failures.map { .object(["name": .string($0.connection.title), "reason": .string($0.text)]) })))
            }
            return AgentAnswer(.object(fields), connection: wanted)
        },
    ]

    // MARK: What can be set

    private static let passwordModes: [(name: String, mode: PasswordMode)] = [
        ("ask", .askEveryTime), ("command", .commandLine), ("keychain", .keychain), ("none", .noPassword),
    ]

    private static let details: [AgentTool.Parameter] = [
        .text("host", "Host name or IP address."), .number("port", "The usual port of the database when left out; 0 goes back to it."),
        .text("user", "The user to sign in as."), .text("database", "The database to open; for Redis its number."),
        .choice("password_mode", "Where the password comes from: \"ask\" asks the user every time, \"command\" runs password_command, \"keychain\" uses the one the user typed in TableGlass, \"none\".", passwordModes.map(\.name)),
        .text("password_command", "PostgreSQL, MySQL and MariaDB: a shell command that prints the password, such as one that reads a .env file. The user sees it. Never write the password itself in it."),
        .text("file_path", "SQLite: the database file."), .text("url", "MongoDB: the mongodb:// address, without a password."),
        .text("tls_mode", "One of the TLS modes the connection form shows for this database, such as REQUIRED."),
        .text("tag", "One of the tags in TableGlass, such as local or production."),
        .choice("safe_mode", "When TableGlass asks before statements are sent.", SafeMode.allCases.map(\.rawValue)),
        .text("ssh_host", "Connects through this SSH server. Empty turns SSH off."), .number("ssh_port", "22 when left out."),
        .text("ssh_user", "The user on the SSH server."), .text("ssh_key_path", "The private key file; the one of ~/.ssh/config when left out."),
    ]

    /// Puts the given fields into the connection.
    @MainActor private static func apply(_ input: JSONValue, to c: inout SavedConnection, _ library: AgentLibrary) throws {
        func text(_ name: String) throws -> String? {
            guard let value = input[name] else { return nil }
            guard let text = value.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) else { throw ConnectionFailure("\"\(name)\" must be a text.") }
            // The question shows one line for each field. Nothing may look like another line, or be hidden in it.
            let hidden = CharacterSet.controlCharacters.union(.newlines).union(.illegalCharacters)
            guard text.unicodeScalars.allSatisfy({ !hidden.contains($0) && $0.properties.generalCategory != .format }) else {
                throw ConnectionFailure("\"\(name)\" must be one line, without hidden characters.")
            }
            guard text.count <= 1000 else { throw ConnectionFailure("\"\(name)\" is too long.") }
            return text
        }
        func port(_ name: String) throws -> String? {
            guard let value = input[name] else { return nil }
            guard let number = value.intValue, (0...65535).contains(number) else { throw ConnectionFailure("\"\(name)\" must be a number from 1 to 65535.") }
            return number == 0 ? "" : "\(number)"
        }
        /// A field this kind of database does not have.
        func only(_ fits: Bool, _ names: String...) throws {
            if !fits, let odd = names.first(where: { input[$0] != nil }) { throw ConnectionFailure("A \(c.driver.displayName) connection has no \"\(odd)\".") }
        }
        let isServer = c.driver != .sqlite && c.driver != .mongodb
        try only(isServer, "host", "port", "user", "database", "password_mode")
        try only(c.driver.passwordModes.contains(.commandLine), "password_command")
        try only(c.driver == .sqlite, "file_path")
        try only(c.driver == .mongodb, "url")
        try only(!c.driver.sslModes.isEmpty, "tls_mode")
        try only(c.driver.supportsSSH, "ssh_host", "ssh_port", "ssh_user", "ssh_key_path")

        if let name = try text("name") {
            guard !name.isEmpty else { throw ConnectionFailure("The \"name\" cannot be empty.") }
            c.name = name
        }
        if let host = try text("host") {
            c.host = host
            c.usesSocket = false
        }
        if let port = try port("port") { c.port = port }
        if let user = try text("user") { c.user = user }
        if let database = try text("database") { c.database = database }
        if let path = try text("file_path") { c.filePath = NSString(string: path).expandingTildeInPath }
        if let url = try text("url") {
            guard ConnectionURL.splitPassword(url).password == nil else {
                throw ConnectionFailure("Leave the password out of the \"url\". The user types it in the connection form of TableGlass.")
            }
            c.url = url
        }

        if let command = try text("password_command") {
            c.passwordCommand = command
            if input["password_mode"] == nil, !command.isEmpty { c.passwordMode = .commandLine }
        }
        if let name = try text("password_mode") {
            guard let mode = passwordModes.first(where: { $0.name == name })?.mode, c.driver.passwordModes.contains(mode) else {
                let fits = passwordModes.filter { c.driver.passwordModes.contains($0.mode) }.map(\.name)
                throw ConnectionFailure("The \"password_mode\" of a \(c.driver.displayName) connection is one of \(fits.joined(separator: ", ")).")
            }
            c.passwordMode = mode
        }

        if let mode = try text("tls_mode") {
            guard mode.isEmpty || c.driver.sslModes.contains(mode) else { throw ConnectionFailure("The \"tls_mode\" is one of \(c.driver.sslModes.joined(separator: ", ")).") }
            c.sslMode = mode
        }
        if let tag = try text("tag") {
            guard tag.isEmpty || library.store.tags.contains(where: { $0.name == tag }) else {
                throw ConnectionFailure("There is no tag \"\(tag)\". There are: \(library.store.tags.map(\.name).joined(separator: ", ")).")
            }
            c.tag = tag
        }
        if let mode = try text("safe_mode") {
            guard let mode = SafeMode(rawValue: mode) else { throw ConnectionFailure("The \"safe_mode\" is one of \(SafeMode.allCases.map(\.rawValue).joined(separator: ", ")).") }
            c.safeMode = mode
        }

        if let host = try text("ssh_host") {
            if !host.isEmpty, !c.ssh.isEnabled {
                c.ssh.usesKey = true
                c.ssh.passwordMode = .noPassword
            }
            c.ssh.host = host
            c.ssh.isEnabled = !host.isEmpty
        }
        if !c.ssh.isEnabled, let odd = ["ssh_port", "ssh_user", "ssh_key_path"].first(where: { input[$0] != nil }) {
            throw ConnectionFailure("\"\(odd)\" needs an \"ssh_host\".")
        }
        if let port = try port("ssh_port") { c.ssh.port = port }
        if let user = try text("ssh_user") { c.ssh.user = user }
        if let path = try text("ssh_key_path") {
            c.ssh.keyPath = NSString(string: path).expandingTildeInPath
            c.ssh.usesKey = true
        }
    }

    /// The same checks as in the connection form.
    @MainActor private static func check(_ connection: SavedConnection, _ library: AgentLibrary) throws {
        let form = ConnectionFormModel(connection: connection, isNew: true, store: library.store, secrets: library.secrets, allowed: library.allowed, targets: library.targets)
        if let problem = form.problem() { throw ConnectionFailure(problem) }
    }

    /// The connection as the question shows it, a line for each thing that is set.
    static func lines(_ c: SavedConnection) -> [(name: String, value: String)] {
        var lines = [("Name", c.name), ("Type", c.driver.displayName)]
        switch c.driver {
        case .sqlite: lines.append(("File", c.filePath))
        case .mongodb: lines.append(("URL", ConnectionURL.withoutPassword(c.url)))
        default:
            lines.append((c.usesSocket ? "Socket" : "Host", c.host.isEmpty ? "127.0.0.1" : c.host))
            if !c.usesSocket { lines.append(("Port", c.effectivePort.map(String.init) ?? c.port)) }
            lines += [("User", c.user), ("Database", c.database), ("Password", c.passwordMode.label)]
            if c.passwordMode == .commandLine { lines.append(("Runs the command", c.passwordCommand)) }
        }
        if c.ssh.isEnabled, c.driver.supportsSSH {
            lines.append(("SSH server", "\(c.ssh.user.isEmpty ? "" : c.ssh.user + "@")\(c.ssh.host):\(c.ssh.effectivePort)"))
            lines.append(("SSH sign-in", c.ssh.usesKey ? (c.ssh.keyPath.isEmpty ? "The key of ~/.ssh/config" : c.ssh.keyPath) : c.ssh.passwordMode.label))
        }
        lines += [("TLS", c.effectiveSSLMode), ("Tag", c.tag), ("Safe mode", c.safeMode.label)]
        return lines.filter { !$0.1.isEmpty }.map { (name: $0.0, value: $0.1) }
    }

    // MARK: Groups

    /// Where a connection goes: a group that is there, and the groups still to be made inside it.
    private struct Place {
        var id: UUID?
        var missing: [String] = []
        var label: String

        @MainActor func make(_ store: ConnectionStore) throws -> UUID? {
            var at = id
            for name in missing { at = try store.addGroup(name: name, in: at).id }
            return at
        }
    }

    @MainActor private static func place(_ input: JSONValue?, _ library: AgentLibrary) throws -> Place {
        guard let input else { return Place(label: "none") }
        guard let name = input.stringValue?.trimmingCharacters(in: .whitespaces) else { throw ConnectionFailure("\"group\" must be a text.") }
        guard !name.isEmpty else { return Place(label: "none") }
        let found = groups(named: name, library.store)
        guard found.count < 2 else { throw ConnectionFailure("There are several groups \"\(name)\". Give the outer groups too, as in \"Outer/Inner\".") }
        if let id = found.first { return Place(id: id, label: path(id, library.store)) }

        let parts = name.split(separator: "/", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        let hidden = CharacterSet.controlCharacters.union(.newlines).union(.illegalCharacters)
        guard parts.allSatisfy({ !$0.isEmpty && $0.count <= 100 }), name.unicodeScalars.allSatisfy({ !hidden.contains($0) && $0.properties.generalCategory != .format }) else {
            throw ConnectionFailure("\"\(name.prefix(100))\" is no name for a group.")
        }
        // The outer groups that are there already are used.
        for count in stride(from: parts.count - 1, to: 0, by: -1) {
            let outer = groups(named: parts.prefix(count).joined(separator: "/"), library.store)
            guard outer.count < 2 else { throw ConnectionFailure("There are several groups \"\(parts.prefix(count).joined(separator: "/"))\".") }
            if let id = outer.first {
                let missing = Array(parts.dropFirst(count))
                return Place(id: id, missing: missing, label: ([path(id, library.store)] + missing).joined(separator: "/"))
            }
        }
        return Place(missing: parts, label: parts.joined(separator: "/"))
    }

    /// The groups with this name, or with this path from the top of the list. One whose whole path fits wins.
    @MainActor private static func groups(named name: String, _ store: ConnectionStore) -> [UUID] {
        func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }
        let name = name.trimmingCharacters(in: .whitespaces), all = store.allGroups
        let whole = all.filter { same(path($0.id, store), name) }
        return (whole.isEmpty ? all.filter { same($0.name, name) } : whole).map(\.id)
    }

    @MainActor private static func path(_ group: UUID?, _ store: ConnectionStore) -> String {
        var names: [String] = [], at = group
        while let id = at, names.count < 50 {
            names.insert(store.group(id)?.name ?? "", at: 0)
            at = store.parent(of: id)
        }
        return names.isEmpty ? "none" : names.joined(separator: "/")
    }

    // MARK: Who may

    private static let refused = ConnectionFailure("The user did not allow this change. Do not send it again without asking them.")
    private static let changedMeanwhile = ConnectionFailure("The connection was changed in TableGlass while the question was open, so nothing was done.")

    @MainActor private static func library(_ desk: AgentDesk) throws -> AgentLibrary {
        guard let library = desk.environment.library else { throw ConnectionFailure("The connection list is not available.") }
        if library.store.loadError != nil { throw ConnectionStore.Unreadable() }
        return library
    }

    @MainActor private static func library(_ desk: AgentDesk, _ caller: AgentCaller) throws -> AgentLibrary {
        guard caller.changes else { throw ConnectionFailure("This needs read and write access.") }
        return try library(desk)
    }

    @MainActor private static func writable(_ id: String?, _ library: AgentLibrary, _ caller: AgentCaller) throws -> SavedConnection {
        guard let id = id.flatMap(UUID.init), let right = caller.right(id), let connection = library.store.connection(id) else {
            throw ConnectionFailure("There is no such connection. Use list_connections.")
        }
        guard right == .write else { throw ConnectionFailure("The access to \(connection.title) is read only.") }
        return connection
    }

    /// After the question: the app may have been locked, or the agent may have gone.
    @MainActor private static func stillWanted(_ desk: AgentDesk) throws {
        try Task.checkCancellation()
        guard !desk.environment.isLocked() else { throw ConnectionFailure("TableGlass is locked. Ask the user to unlock it.") }
    }

    @MainActor private static func shared(_ id: UUID?, _ library: AgentLibrary) -> String? {
        library.store.holder(of: id).map { "It is in the shared folder \"\($0.name)\", so this counts for everyone who uses that folder." }
    }

    @MainActor private static func answer(_ done: String, _ connection: SavedConnection, _ desk: AgentDesk, _ caller: AgentCaller) -> AgentAnswer {
        let note = connection.passwordMode == .keychain && !connection.driver.passwordModes.isEmpty ? " The user types its password in the connection form of TableGlass." : ""
        guard caller.right(connection.id) != nil else { return AgentAnswer("\(done) \(connection.title). This access token does not cover it.\(note)", connection: connection.title) }
        return AgentAnswer("\(done) \(connection.title). connection_id: \(connection.id.uuidString).\(note)", connection: connection.title)
    }
}
