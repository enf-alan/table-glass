import Foundation

/// Which kind of server the users belong to.
public enum UserDialect: Equatable, Sendable {
    case postgres, mysql, mariadb

    public var isMySQL: Bool { self != .postgres }
}

/// One privilege a user can have, with the text shown for it.
public struct UserPrivilege: Equatable, Hashable, Sendable, Identifiable {
    /// The words used in GRANT, e.g. "CREATE VIEW".
    public var sql: String
    public var label: String
    public var id: String { sql }

    public init(_ sql: String, _ label: String) {
        self.sql = sql
        self.label = label
    }
}

/// A group of global privileges, as the tab "Global Privileges" shows them.
public struct UserPrivilegeGroup: Equatable, Sendable, Identifiable {
    public var title: String
    public var privileges: [UserPrivilege]
    public var id: String { title }
}

/// A role of PostgreSQL, or a user at a host of MySQL.
public struct ServerUser: Equatable, Sendable, Identifiable {
    /// Stays the same while the user is edited.
    public var id: String
    public var name: String
    /// MySQL: the host part ("%", "localhost"). Empty for PostgreSQL.
    public var host: String
    /// The global privileges that are on (their `sql`).
    public var global: Set<String>
    /// Privileges per table ("schema.table", PostgreSQL) or per database (MySQL).
    public var scoped: [String: Set<String>]
    /// MySQL resource limits by their key (see `UserSQL.limits`); 0 is no limit.
    public var limits: [String: Int]
    public var isNew: Bool

    public init(
        id: String? = nil, name: String, host: String = "", global: Set<String> = [], scoped: [String: Set<String>] = [:],
        limits: [String: Int] = [:], isNew: Bool = false
    ) {
        self.id = id ?? (host.isEmpty ? name : "\(name)@\(host)")
        self.name = name
        self.host = host
        self.global = global
        self.scoped = scoped
        self.limits = limits
        self.isNew = isNew
    }

    /// "name" or "name@host".
    public var title: String { host.isEmpty ? name : "\(name)@\(host)" }
}

/// The users of a server and what privileges can be given on.
public struct UserDirectory: Equatable, Sendable {
    public var users: [ServerUser]
    /// The tables (PostgreSQL, "schema.table") or databases (MySQL) of the tab for scoped privileges.
    public var scopes: [String]

    public init(users: [ServerUser] = [], scopes: [String] = []) {
        self.users = users
        self.scopes = scopes
    }
}

/// The statements that make, change and delete users.
public enum UserSQL {
    // MARK: What can be granted

    public static func globalGroups(_ dialect: UserDialect) -> [UserPrivilegeGroup] {
        if dialect == .postgres {
            return [
                UserPrivilegeGroup(title: "Role", privileges: [
                    UserPrivilege("LOGIN", "Can log in"),
                    UserPrivilege("CREATEDB", "Can create databases"),
                    UserPrivilege("CREATEROLE", "Can create roles"),
                    UserPrivilege("SUPERUSER", "User is a superuser"),
                    UserPrivilege("REPLICATION", "Can start streaming replication and switch backup mode"),
                    UserPrivilege("BYPASSRLS", "User bypasses every row level security policy"),
                ]),
            ]
        }
        func group(_ title: String, _ names: [String]) -> UserPrivilegeGroup {
            UserPrivilegeGroup(title: title, privileges: names.map { UserPrivilege($0.uppercased(), $0) })
        }
        return [
            group("Database and Tables", ["Alter", "Create", "Delete", "Drop", "Index", "Insert", "References", "Select", "Trigger", "Update"]),
            group("Views and Procedures", ["Alter routine", "Create routine", "Create view", "Execute", "Show view"]),
            group("Replication", ["Replication client", "Replication slave"]),
            UserPrivilegeGroup(title: "Admin", privileges: [
                UserPrivilege("CREATE TABLESPACE", "Create tablespace"),
                UserPrivilege("CREATE TEMPORARY TABLES", "Create temp table"),
                UserPrivilege("CREATE USER", "Create users"),
                UserPrivilege("EVENT", "Event"),
                UserPrivilege("FILE", "File"),
                UserPrivilege("GRANT OPTION", "Grant"),
                UserPrivilege("LOCK TABLES", "Lock tables"),
                UserPrivilege("PROCESS", "Process"),
                UserPrivilege("RELOAD", "Reload"),
                UserPrivilege("SHOW DATABASES", "Show databases"),
                UserPrivilege("SHUTDOWN", "Shutdown"),
                UserPrivilege("SUPER", "Super"),
            ]),
        ]
    }

    /// The privileges of one table (PostgreSQL) or one database (MySQL).
    public static func scopedPrivileges(_ dialect: UserDialect) -> [UserPrivilege] {
        let names: [String] = dialect == .postgres
            ? ["SELECT", "INSERT", "UPDATE", "DELETE", "TRUNCATE", "REFERENCES", "TRIGGER"]
            : [
                "SELECT", "INSERT", "UPDATE", "DELETE", "CREATE", "DROP", "ALTER", "INDEX", "REFERENCES", "TRIGGER", "CREATE VIEW", "SHOW VIEW",
                "CREATE ROUTINE", "ALTER ROUTINE", "EXECUTE", "EVENT", "CREATE TEMPORARY TABLES", "LOCK TABLES", "GRANT OPTION",
            ]
        return names.map { UserPrivilege($0, $0) }
    }

    /// The MySQL resource limits: key, label, and the words of ALTER USER.
    public static let limits: [(key: String, label: String, sql: String)] = [
        ("connections", "Max connections", "MAX_USER_CONNECTIONS"),
        ("questions", "Max questions", "MAX_QUERIES_PER_HOUR"),
        ("updates", "Max updates", "MAX_UPDATES_PER_HOUR"),
    ]

    /// The column of `mysql.user` or `mysql.db` that holds a privilege.
    public static func mysqlColumn(for privilege: String) -> String {
        switch privilege {
        case "CREATE TEMPORARY TABLES": "Create_tmp_table_priv"
        case "REPLICATION CLIENT": "Repl_client_priv"
        case "REPLICATION SLAVE": "Repl_slave_priv"
        case "SHOW DATABASES": "Show_db_priv"
        case "GRANT OPTION": "Grant_priv"
        default: String(privilege.prefix(1)) + privilege.dropFirst().lowercased().replacingOccurrences(of: " ", with: "_") + "_priv"
        }
    }

    // MARK: Quoting

    public static func text(_ value: String, _ dialect: UserDialect) -> String {
        var escaped = value.replacingOccurrences(of: "'", with: "''")
        if dialect.isMySQL { escaped = escaped.replacingOccurrences(of: "\\", with: "\\\\") }
        return "'\(escaped)'"
    }

    public static func name(_ value: String, _ dialect: UserDialect) -> String {
        dialect.isMySQL
            ? "`\(value.replacingOccurrences(of: "`", with: "``"))`"
            : "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    /// The user as statements name it: "name" or 'name'@'host'.
    public static func account(_ user: ServerUser, _ dialect: UserDialect) -> String {
        dialect.isMySQL ? "\(text(user.name, dialect))@\(text(user.host, dialect))" : name(user.name, dialect)
    }

    /// "schema.table" or a database name, quoted for GRANT ... ON.
    static func target(_ scope: String, _ dialect: UserDialect) -> String {
        if dialect.isMySQL { return "\(name(scope, dialect)).*" }
        guard let dot = scope.firstIndex(of: ".") else { return "TABLE \(name(scope, dialect))" }
        return "TABLE \(name(String(scope[..<dot]), dialect)).\(name(String(scope[scope.index(after: dot)...]), dialect))"
    }

    // MARK: Checks

    /// What is wrong with a user before anything is sent; `nil` when it can be saved.
    public static func problem(with user: ServerUser, among all: [ServerUser], _ dialect: UserDialect) -> String? {
        let name = user.name.trimmingCharacters(in: .whitespaces)
        let noun = dialect.isMySQL ? "user" : "role"
        if name.isEmpty { return "A \(noun) needs a name." }
        if dialect.isMySQL, user.host.trimmingCharacters(in: .whitespaces).isEmpty {
            return "\(name) needs a host. Use % for any host."
        }
        if all.contains(where: { $0.id != user.id && $0.name == user.name && $0.host == user.host }) {
            return "There are two \(noun)s named \(user.title)."
        }
        if user.limits.values.contains(where: { $0 < 0 }) { return "A limit cannot be below 0. Use 0 for no limit." }
        return nil
    }

    // MARK: Statements

    private static func sorted(_ privileges: Set<String>, _ order: [String]) -> [String] {
        order.filter(privileges.contains) + privileges.subtracting(order).sorted()
    }

    /// The statements that turn `old` into `new`. `old` is nil for a new user; `password` is nil when it stays.
    public static func statements(from old: ServerUser?, to new: ServerUser, password: String?, _ dialect: UserDialect) -> [String] {
        var out: [String] = []
        let globalOrder = globalGroups(dialect).flatMap(\.privileges).map(\.sql)
        let scopedOrder = scopedPrivileges(dialect).map(\.sql)
        let before = old ?? ServerUser(id: new.id, name: new.name, host: new.host)
        var current = before

        if old == nil {
            if dialect.isMySQL {
                out.append("CREATE USER \(account(new, dialect))" + (password.map { " IDENTIFIED BY \(text($0, dialect))" } ?? ""))
            } else {
                // A role starts with every attribute off; those that are on are named.
                var words = globalOrder.map { new.global.contains($0) ? $0 : "NO\($0)" }
                if let password { words.append("PASSWORD \(text(password, dialect))") }
                out.append("CREATE ROLE \(account(new, dialect)) \(words.joined(separator: " "))")
            }
        } else {
            if before.name != new.name || before.host != new.host {
                out.append(dialect.isMySQL
                    ? "RENAME USER \(account(before, dialect)) TO \(account(new, dialect))"
                    : "ALTER ROLE \(account(before, dialect)) RENAME TO \(account(new, dialect))")
                current.name = new.name
                current.host = new.host
            }
            if let password {
                out.append(dialect.isMySQL
                    ? "ALTER USER \(account(new, dialect)) IDENTIFIED BY \(text(password, dialect))"
                    : "ALTER ROLE \(account(new, dialect)) PASSWORD \(text(password, dialect))")
            }
        }

        // Global privileges.
        let added = sorted(new.global.subtracting(before.global), globalOrder)
        let removed = sorted(before.global.subtracting(new.global), globalOrder)
        if dialect.isMySQL {
            if !removed.isEmpty { out.append("REVOKE \(removed.joined(separator: ", ")) ON *.* FROM \(account(new, dialect))") }
            if !added.isEmpty { out.append("GRANT \(added.joined(separator: ", ")) ON *.* TO \(account(new, dialect))") }
        } else if old != nil, !(added.isEmpty && removed.isEmpty) {
            let words = globalOrder.compactMap { added.contains($0) ? $0 : removed.contains($0) ? "NO\($0)" : nil }
            out.append("ALTER ROLE \(account(new, dialect)) \(words.joined(separator: " "))")
        }

        // Privileges on tables or databases.
        for scope in Set(before.scoped.keys).union(new.scoped.keys).sorted() {
            let had = before.scoped[scope] ?? []
            let has = new.scoped[scope] ?? []
            let gone = sorted(had.subtracting(has), scopedOrder)
            let came = sorted(has.subtracting(had), scopedOrder)
            if !gone.isEmpty { out.append("REVOKE \(gone.joined(separator: ", ")) ON \(target(scope, dialect)) FROM \(account(new, dialect))") }
            if !came.isEmpty { out.append("GRANT \(came.joined(separator: ", ")) ON \(target(scope, dialect)) TO \(account(new, dialect))") }
        }

        // Resource limits.
        if dialect.isMySQL {
            let changed = limits.filter { (before.limits[$0.key] ?? 0) != (new.limits[$0.key] ?? 0) }
            if !changed.isEmpty {
                let words = changed.map { "\($0.sql) \(new.limits[$0.key] ?? 0)" }.joined(separator: " ")
                out.append("ALTER USER \(account(new, dialect)) WITH \(words)")
            }
        }
        return out
    }

    /// The statements that delete a user. PostgreSQL keeps a role that still has privileges, so those on tables go first.
    public static func drop(_ user: ServerUser, _ dialect: UserDialect) -> [String] {
        if dialect.isMySQL { return ["DROP USER \(account(user, dialect))"] }
        let revokes = user.scoped.keys.sorted().map { "REVOKE ALL ON \(target($0, dialect)) FROM \(account(user, dialect))" }
        return revokes + ["DROP ROLE \(account(user, dialect))"]
    }

    /// The statement with the password taken out, for the log and for questions on screen.
    public static func masked(_ statement: String) -> String {
        for word in [" IDENTIFIED BY '", " PASSWORD '"] {
            guard let start = statement.range(of: word) else { continue }
            // The password runs to its closing quote; a doubled quote is part of it.
            var index = start.upperBound
            while index < statement.endIndex {
                if statement[index] == "\\" {
                    index = statement.index(index, offsetBy: 2, limitedBy: statement.endIndex) ?? statement.endIndex
                    continue
                }
                if statement[index] == "'" {
                    let next = statement.index(after: index)
                    if next < statement.endIndex, statement[next] == "'" {
                        index = statement.index(after: next)
                        continue
                    }
                    return String(statement[..<start.upperBound]) + "••••••" + String(statement[index...])
                }
                index = statement.index(after: index)
            }
            // No closing quote was found: nothing after the word is shown.
            return String(statement[..<start.upperBound]) + "••••••'"
        }
        return statement
    }
}
