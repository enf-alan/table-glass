import Foundation

/// A kind of database server the app can connect to.
public enum Driver: String, Codable, CaseIterable, Sendable, Identifiable {
    case postgres
    case mysql
    case mariadb
    case sqlite
    case redis
    case valkey
    case mongodb

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .postgres: "PostgreSQL"
        case .mysql: "MySQL"
        case .mariadb: "MariaDB"
        case .sqlite: "SQLite"
        case .redis: "Redis"
        case .valkey: "Valkey"
        case .mongodb: "MongoDB"
        }
    }

    /// The title of the connection form, for example "PostgreSQL Connection".
    public var formTitle: String { "\(displayName) Connection" }

    /// The port used when the port field is left empty. `nil` for a file database.
    public var defaultPort: Int? {
        switch self {
        case .postgres: 5432
        case .mysql, .mariadb: 3306
        case .sqlite: nil
        case .redis, .valkey: 6379
        case .mongodb: 27017
        }
    }

    /// Two or three letters drawn in the driver's badge in lists.
    public var badge: String {
        switch self {
        case .postgres: "Pg"
        case .mysql: "My"
        case .mariadb: "Ma"
        case .sqlite: "Sl"
        case .redis: "Re"
        case .valkey: "Vk"
        case .mongodb: "Mg"
        }
    }

    /// The scheme written when a connection is copied as a URL.
    public var urlScheme: String {
        switch self {
        case .postgres: "postgresql"
        case .mysql: "mysql"
        case .mariadb: "mariadb"
        case .sqlite: "sqlite"
        case .redis: "redis"
        case .valkey: "valkey"
        case .mongodb: "mongodb"
        }
    }

    /// The driver a URL scheme stands for, without any "+ssh" or "+srv" part.
    public init?(urlScheme: String) {
        switch urlScheme.lowercased() {
        case "postgresql", "postgres": self = .postgres
        case "mysql": self = .mysql
        case "mariadb": self = .mariadb
        case "sqlite", "sqlite3": self = .sqlite
        case "redis", "rediss": self = .redis
        case "valkey", "valkeys": self = .valkey
        case "mongodb": self = .mongodb
        default: return nil
        }
    }

    /// The values of the "SSL mode" popup, in the order they are shown.
    /// The first one is the default.
    public var sslModes: [String] {
        switch self {
        case .postgres: ["PREFERRED", "DISABLED", "REQUIRED", "ALLOW", "VERIFY-CA", "VERIFY-FULL"]
        case .mysql: ["PREFERRED", "DISABLED", "REQUIRED", "VERIFY-CA", "VERIFY-IDENTITY"]
        case .mariadb: ["PREFERRED", "ENFORCE", "VERIFY-SERVER-CERT"]
        case .sqlite: []
        case .redis, .valkey: ["SSL_OFF", "SSL_VERIFY_NONE", "SSL_VERIFY_PEER"]
        case .mongodb: ["NO SSL", "USE SSL", "USE SSL (Allow Invalid Certificates)"]
        }
    }

    /// The values of the "Dialect" popup; empty when the driver has none.
    public var dialects: [String] {
        switch self {
        case .mysql: ["Default", "Old - Old MySQL"]
        case .mongodb: ["Default", "Old - MongoDB 3.6 and 4.0"]
        default: []
        }
    }

    /// Password storage choices of the main password field.
    public var passwordModes: [PasswordMode] {
        switch self {
        case .postgres, .mysql, .mariadb: [.keychain, .askEveryTime, .noPassword, .commandLine]
        case .redis, .valkey: [.keychain, .askEveryTime, .noPassword]
        case .sqlite, .mongodb: []
        }
    }

    public var supportsSSH: Bool { self != .sqlite }
    public var supportsBootstrap: Bool { [.postgres, .mysql, .mariadb, .sqlite].contains(self) }
    public var supportsSocket: Bool { [.mysql, .mariadb, .redis, .valkey].contains(self) }
}

/// Where a password comes from when the connection opens.
public enum PasswordMode: String, Codable, CaseIterable, Sendable {
    case keychain
    case askEveryTime
    case noPassword
    case commandLine

    public var label: String {
        switch self {
        case .keychain: "Store in keychain"
        case .askEveryTime: "Ask every time"
        case .noPassword: "No password"
        case .commandLine: "Command Line"
        }
    }
}

/// How much the app asks before it changes data on a connection.
public enum SafeMode: String, Codable, CaseIterable, Sendable {
    case silent
    case alert1
    case alert2
    case safe1
    case safe2

    public var label: String {
        switch self {
        case .silent: "Silent Mode"
        case .alert1: "Alert Mode 1"
        case .alert2: "Alert Mode 2"
        case .safe1: "Safe Mode 1"
        case .safe2: "Safe Mode 2"
        }
    }

    /// True for every level that asks before a change.
    public var isProtected: Bool { self != .silent }
}
