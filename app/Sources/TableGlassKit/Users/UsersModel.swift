import Foundation
import Observation

/// What user management needs from a database.
public protocol UserManaging: Sendable {
    /// `nil` when the server has no users to manage here (a SQLite file).
    var userDialect: UserDialect? { get }
    func loadUserDirectory() async throws -> UserDirectory
    func sendUserStatement(_ sql: String) async throws
}

public enum UserTab: String, CaseIterable, Sendable {
    case general = "General"
    case global = "Global Privileges"
    case scoped = "Scoped"
    case resource = "Resource"
}

/// The window "User Management": the users of the server, edited as a whole and applied at once.
@MainActor
@Observable
public final class UsersModel {
    public let dialect: UserDialect
    @ObservationIgnored private let manager: UserManaging
    /// Asks before sending when the connection's safe mode wants it. The statements it gets have no passwords.
    @ObservationIgnored public var confirm: (([String]) async -> Bool)?
    @ObservationIgnored public var log: ((String) -> Void)?

    /// The users as edited, the new ones included; deleted ones are not in it.
    public private(set) var users: [ServerUser] = []
    /// Each user as the server has it, by the user's id. New users have none.
    public private(set) var baseline: [String: ServerUser] = [:]
    public private(set) var deleted: [ServerUser] = []
    /// New passwords by user id; an empty one means "leave it".
    public private(set) var passwords: [String: String] = [:]
    public private(set) var scopes: [String] = []

    public var search = ""
    public var scopeSearch = ""
    public private(set) var selection: String?
    public private(set) var scope: String?
    public var tab: UserTab = .general
    public var showsPreview = false

    public private(set) var problem: String?
    public private(set) var note: String?
    public private(set) var isLoading = false
    public private(set) var isApplying = false
    public private(set) var hasLoaded = false
    private var newCount = 0

    public init(dialect: UserDialect, manager: UserManaging) {
        self.dialect = dialect
        self.manager = manager
    }

    // MARK: What is shown

    public var tabs: [UserTab] { dialect.isMySQL ? [.general, .global, .scoped, .resource] : [.general, .global, .scoped] }

    public func title(of tab: UserTab) -> String {
        tab == .scoped ? (dialect.isMySQL ? "Database Privileges" : "Table Privileges") : tab.rawValue
    }

    public var noun: String { dialect.isMySQL ? "user" : "role" }
    public var scopeNoun: String { dialect.isMySQL ? "database" : "table" }

    public var visibleUsers: [ServerUser] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? users : users.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    public var visibleScopes: [String] {
        let query = scopeSearch.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? scopes : scopes.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    public var selected: ServerUser? { users.first { $0.id == selection } }

    public func isChanged(_ user: ServerUser) -> Bool {
        user.isNew || baseline[user.id] != user || !(passwords[user.id] ?? "").isEmpty
    }

    public func password(of id: String) -> String { passwords[id] ?? "" }

    /// The privileges of the picked table or database that the picked user has, and those it has not.
    public var granted: [UserPrivilege] {
        guard let user = selected, let scope else { return [] }
        let has = user.scoped[scope] ?? []
        return UserSQL.scopedPrivileges(dialect).filter { has.contains($0.sql) }
    }

    public var available: [UserPrivilege] {
        guard let user = selected, let scope else { return [] }
        let has = user.scoped[scope] ?? []
        return UserSQL.scopedPrivileges(dialect).filter { !has.contains($0.sql) }
    }

    public func grantCount(on scope: String) -> Int { selected?.scoped[scope]?.count ?? 0 }

    // MARK: Loading

    public func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let directory = try await manager.loadUserDirectory()
            take(directory)
            problem = nil
        } catch {
            problem = "The \(noun)s could not be read. \(error.localizedDescription)"
        }
        hasLoaded = true
    }

    /// "Reload": the server's state again; what was not applied is dropped.
    public func reload() async {
        let picked = selected?.title
        await load()
        if problem == nil {
            note = nil
            selection = users.first { $0.title == picked }?.id
        }
    }

    private func take(_ directory: UserDirectory) {
        users = directory.users
        baseline = Dictionary(directory.users.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        deleted = []
        passwords = [:]
        scopes = directory.scopes
        if !users.contains(where: { $0.id == selection }) { selection = nil }
        if scope == nil || !scopes.contains(scope ?? "") { scope = scopes.first }
    }

    /// After a send that stopped half way: what the server has now becomes the base, and the edits stay.
    private func rebase(onto directory: UserDirectory) {
        var left = directory.users
        var base: [String: ServerUser] = [:]
        for index in users.indices {
            let user = users[index]
            let match = left.firstIndex { $0.name == user.name && $0.host == user.host } ?? left.firstIndex { $0.id == user.id }
            if let match {
                var found = left.remove(at: match)
                found.id = user.id
                base[user.id] = found
                users[index].isNew = false
            } else {
                users[index].isNew = true
            }
        }
        deleted = deleted.compactMap { gone in
            guard let match = left.firstIndex(where: { $0.name == gone.name && $0.host == gone.host }) else { return nil }
            return left.remove(at: match)
        }
        for user in left {
            users.append(user)
            base[user.id] = user
        }
        baseline = base
        scopes = directory.scopes
    }

    // MARK: Editing

    public func pick(_ id: String?) {
        selection = id
        note = nil
    }

    public func pickScope(_ name: String) { scope = name }

    private func change(_ edit: (inout ServerUser) -> Void) {
        guard let index = users.firstIndex(where: { $0.id == selection }) else { return }
        edit(&users[index])
        problem = nil
        note = nil
    }

    public func setName(_ name: String) { change { $0.name = name } }
    public func setHost(_ host: String) { change { $0.host = host } }

    public func setPassword(_ password: String) {
        guard let id = selection else { return }
        passwords[id] = password.isEmpty ? nil : password
        note = nil
    }

    public func setGlobal(_ privilege: String, _ isOn: Bool) {
        change { if isOn { $0.global.insert(privilege) } else { $0.global.remove(privilege) } }
    }

    /// "Check all" and "Uncheck all".
    public func setAllGlobal(_ isOn: Bool) {
        let all = Set(UserSQL.globalGroups(dialect).flatMap(\.privileges).map(\.sql))
        change { $0.global = isOn ? all : [] }
    }

    public func grant(_ privilege: String) {
        guard let scope else { return }
        change { $0.scoped[scope, default: []].insert(privilege) }
    }

    public func revoke(_ privilege: String) {
        guard let scope else { return }
        change {
            $0.scoped[scope]?.remove(privilege)
            if $0.scoped[scope]?.isEmpty == true { $0.scoped[scope] = nil }
        }
    }

    public func grantAll() {
        guard let scope else { return }
        change { $0.scoped[scope] = Set(UserSQL.scopedPrivileges(dialect).map(\.sql)) }
    }

    public func revokeAll() {
        guard let scope else { return }
        change { $0.scoped[scope] = nil }
    }

    public func limit(_ key: String) -> Int { selected?.limits[key] ?? 0 }

    public func setLimit(_ key: String, _ value: Int) { change { $0.limits[key] = value } }

    /// "New": a user that is made when Apply is pressed.
    public func add() {
        newCount += 1
        var name = "new_\(noun)"
        var number = 1
        let host = dialect.isMySQL ? "%" : ""
        while users.contains(where: { $0.name == name && $0.host == host }) {
            number += 1
            name = "new_\(noun)_\(number)"
        }
        let user = ServerUser(
            id: "new-\(newCount)", name: name, host: host, global: dialect.isMySQL ? [] : ["LOGIN"], isNew: true
        )
        users.append(user)
        search = ""
        selection = user.id
        tab = .general
        problem = nil
        note = nil
    }

    /// "Delete": the user leaves the list; the server drops it when Apply is pressed.
    public func delete(_ id: String? = nil) {
        guard let id = id ?? selection, let index = users.firstIndex(where: { $0.id == id }) else { return }
        let user = users.remove(at: index)
        passwords[id] = nil
        if let saved = baseline[id] {
            deleted.append(saved)
            baseline[id] = nil
        }
        if selection == id { selection = nil }
        problem = nil
        note = user.isNew ? nil : "\(user.title) is deleted when you press Apply."
    }

    // MARK: Applying

    /// Every statement that Apply would send, passwords included.
    public var statements: [String] {
        var out = deleted.flatMap { UserSQL.drop($0, dialect) }
        for user in users {
            out += UserSQL.statements(from: baseline[user.id], to: user, password: passwords[user.id], dialect)
        }
        return out
    }

    public var hasChanges: Bool { !statements.isEmpty }

    /// The statements as they may be shown: without passwords.
    public var preview: [String] { statements.map(UserSQL.masked) }

    public var pendingText: String {
        let count = statements.count
        return count == 0 ? "No changes" : count == 1 ? "1 statement to send" : "\(count) statements to send"
    }

    /// "Apply". Answers whether everything was sent.
    @discardableResult
    public func apply() async -> Bool {
        guard !isApplying else { return false }
        for user in users where isChanged(user) {
            if let wrong = UserSQL.problem(with: user, among: users, dialect) {
                selection = user.id
                // The tab that holds what is wrong comes to the front.
                tab = user.limits.values.contains { $0 < 0 } && !user.name.trimmingCharacters(in: .whitespaces).isEmpty && !(dialect.isMySQL && user.host.trimmingCharacters(in: .whitespaces).isEmpty) && wrong.contains("limit") ? .resource : .general
                problem = wrong
                return false
            }
        }
        let all = statements
        guard !all.isEmpty else {
            note = "There is nothing to apply."
            return true
        }
        isApplying = true
        defer { isApplying = false }
        if let confirm, !(await confirm(all.map(UserSQL.masked))) { return false }

        let picked = selected.map { ($0.name, $0.host) }
        var sent = 0
        var failure: String?
        for statement in all {
            do {
                try await manager.sendUserStatement(statement)
                log?(UserSQL.masked(statement))
                sent += 1
            } catch {
                let reason = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                failure = "\(UserSQL.masked(statement)) failed: \(reason)" + (reason.hasSuffix(".") ? "" : ".")
                break
            }
        }
        do {
            let directory = try await manager.loadUserDirectory()
            if failure == nil {
                take(directory)
                selection = users.first { $0.name == picked?.0 && $0.host == picked?.1 }?.id
            } else {
                rebase(onto: directory)
                // What reached the server needs no new password.
                for user in users where !user.isNew && baseline[user.id] == user { passwords[user.id] = nil }
            }
        } catch {
            failure = (failure.map { $0 + " " } ?? "") + "The list could not be read again. \(error.localizedDescription)"
        }
        if let failure {
            let rest = all.count - sent
            problem = sent == 0
                ? "\(failure) Nothing was changed."
                : "\(failure) \(sent) of \(all.count) statements were applied; \(rest) \(rest == 1 ? "was" : "were") not. Your other edits are still here."
            note = nil
            return false
        }
        problem = nil
        note = sent == 1 ? "Applied 1 statement." : "Applied \(sent) statements."
        return true
    }
}
