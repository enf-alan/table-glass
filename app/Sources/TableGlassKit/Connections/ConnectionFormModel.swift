import Foundation
import Observation

/// Checks whether a connection can be opened. The database core does the work;
/// tests use a stand-in.
public protocol ConnectionTester: Sendable {
    /// Returns a short line about the server on success ("PostgreSQL 18.1"); throws otherwise.
    func test(_ connection: SavedConnection, password: String, sshPassword: String) async throws -> String
}

/// The state of one connection form: the values being edited and what the form says back.
@MainActor
@Observable
public final class ConnectionFormModel: Identifiable {
    public enum Message: Equatable {
        case testing
        case connecting
        case success(String)
        case failure(String)
    }

    public nonisolated let id = UUID()
    public var draft: SavedConnection
    public var password = ""
    public var sshPassword = ""
    public var sshKeyPassphrase = ""
    public var sqlitePassphrase = ""
    public var message: Message?

    /// Whether the bootstrap commands popover is open.
    public var showsBootstrap = false
    /// Whether the popover for the password command is open.
    public var showsPasswordCommand = false

    /// True when the form creates a connection, false when it edits a saved one.
    public let isNew: Bool
    /// The group a new connection goes into.
    public let group: UUID?

    @ObservationIgnored private let store: ConnectionStore
    @ObservationIgnored private let secrets: SecretStore
    @ObservationIgnored private let tester: ConnectionTester?
    /// The connection as the form opened, to tell what was typed here.
    @ObservationIgnored private let original: SavedConnection
    @ObservationIgnored private let allowed: AllowedCommands
    @ObservationIgnored private let targets: KnownTargets

    public init(
        connection: SavedConnection, isNew: Bool, group: UUID? = nil,
        store: ConnectionStore, secrets: SecretStore, tester: ConnectionTester? = nil,
        password: String? = nil, sshPassword: String? = nil, allowed: AllowedCommands = .shared,
        targets: KnownTargets = .shared
    ) {
        draft = connection
        original = connection
        self.allowed = allowed
        self.targets = targets
        self.isNew = isNew
        self.group = group
        self.store = store
        self.secrets = secrets
        self.tester = tester
        if isNew {
            self.password = password ?? ""
            self.sshPassword = sshPassword ?? ""
        } else {
            // A saved connection shows its stored passwords, so that saving again keeps them.
            self.password = (try? secrets.secret(.password, for: connection.id)) ?? ""
            self.sshPassword = (try? secrets.secret(.sshPassword, for: connection.id)) ?? ""
            sshKeyPassphrase = (try? secrets.secret(.sshKeyPassphrase, for: connection.id)) ?? ""
            sqlitePassphrase = (try? secrets.secret(.sqlitePassphrase, for: connection.id)) ?? ""
        }
        if connection.driver == .mongodb {
            // The form shows the whole URL; its password is kept apart when saved.
            if !self.password.isEmpty {
                draft.url = ConnectionURL.insertPassword(self.password, into: draft.url)
            }
            self.password = ""
        }
    }

    public var tags: [ConnectionTag] { store.tags }
    /// The tag manager, while it is open over the form.
    public var tagManager: TagManagerModel?

    public func openTagManager() {
        let manager = TagManagerModel(store: store)
        manager.onRemove = { [weak self] name in
            if self?.draft.tag == name {
                self?.draft.tag = ""
            }
        }
        tagManager = manager
    }

    /// The first thing wrong with the form, in words; `nil` when it can be saved.
    public func problem() -> String? {
        let d = draft
        func isPort(_ text: String) -> Bool {
            let text = text.trimmingCharacters(in: .whitespaces)
            return text.isEmpty || Int(text).map { (1...65535).contains($0) } == true
        }
        switch d.driver {
        case .sqlite:
            if d.filePath.trimmingCharacters(in: .whitespaces).isEmpty {
                return "Choose the database file."
            }
        case .mongodb:
            let url = d.url.trimmingCharacters(in: .whitespaces)
            if url.isEmpty {
                return "Type the connection URL, for example mongodb://localhost:27017/admin."
            }
            if !url.lowercased().hasPrefix("mongodb://") && !url.lowercased().hasPrefix("mongodb+srv://") {
                return "A MongoDB URL starts with mongodb:// or mongodb+srv://."
            }
        default:
            if d.usesSocket && d.host.trimmingCharacters(in: .whitespaces).isEmpty {
                return "Type the path of the socket file."
            }
            if !d.usesSocket && !isPort(d.port) {
                return "Port must be a number from 1 to 65535."
            }
            if d.passwordMode == .commandLine && d.passwordCommand.trimmingCharacters(in: .whitespaces).isEmpty {
                return "Type the command that prints the password."
            }
        }
        if d.driver.supportsSSH && d.ssh.isEnabled {
            if d.ssh.host.trimmingCharacters(in: .whitespaces).isEmpty {
                return "Type the SSH server."
            }
            if !isPort(d.ssh.port) {
                return "SSH port must be a number from 1 to 65535."
            }
        }
        return nil
    }

    /// Saves the connection and its passwords. Returns false, with a message, when it cannot.
    @discardableResult
    public func save() -> Bool {
        if let problem = problem() {
            message = .failure(problem)
            return false
        }
        do {
            draft.name = draft.name.trimmingCharacters(in: .whitespaces)
            var saved = draft
            var storedPassword: String? = draft.passwordMode == .keychain && !draft.driver.passwordModes.isEmpty ? password : nil
            if draft.driver == .mongodb {
                // The password inside a MongoDB URL goes to the Keychain, not into the file.
                let parts = ConnectionURL.splitPassword(draft.url.trimmingCharacters(in: .whitespaces))
                saved.url = parts.url
                storedPassword = parts.password
            }
            try store.save(saved, in: group)
            let id = draft.id
            allowTypedCommands()
            targets.remember(saved)
            try secrets.setSecret(storedPassword, .password, for: id)
            let ssh = draft.driver.supportsSSH && draft.ssh.isEnabled
            try secrets.setSecret(ssh && draft.ssh.passwordMode == .keychain ? sshPassword : nil, .sshPassword, for: id)
            try secrets.setSecret(ssh && draft.ssh.usesKey ? sshKeyPassphrase : nil, .sshKeyPassphrase, for: id)
            try secrets.setSecret(draft.driver == .sqlite ? sqlitePassphrase : nil, .sqlitePassphrase, for: id)
            if case .failure = message {
                message = nil
            }
            return true
        } catch {
            message = .failure("The connection could not be saved: \(error.localizedDescription)")
            return false
        }
    }

    /// Tries the details without saving them.
    public func test() async {
        if let problem = problem() {
            message = .failure(problem)
            return
        }
        guard let tester else {
            message = .failure("This build cannot open connections yet.")
            return
        }
        allowTypedCommands()
        message = .testing
        do {
            let info = try await tester.test(draft, password: draft.driver == .sqlite ? sqlitePassphrase : password, sshPassword: sshPassword)
            message = .success(info.isEmpty ? "Connection is OK" : "Connection is OK · \(info)")
        } catch {
            message = .failure(error.localizedDescription)
        }
    }

    /// The commands typed or changed in this form may run without a question. One that came with an
    /// imported connection and was left as it is still gets asked about.
    private func allowTypedCommands() {
        if draft.bootstrapScript != original.bootstrapScript { allowed.allow(draft.bootstrapScript, for: draft.id) }
        if draft.passwordCommand != original.passwordCommand { allowed.allow(draft.passwordCommand, for: draft.id) }
    }

    public func clearMessage() {
        message = nil
    }

    /// Turns one "Other options" switch on or off.
    public func setOption(_ name: String, _ on: Bool) {
        if on {
            draft.options.insert(name)
        } else {
            draft.options.remove(name)
        }
    }

    public func clearSSLFiles() {
        draft.sslKeyPath = ""
        draft.sslCertPath = ""
        draft.sslCAPath = ""
    }
}
