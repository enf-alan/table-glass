import Foundation

/// The SSH tunnel part of a connection.
public struct SSHSettings: Codable, Equatable, Sendable {
    public var isEnabled = false
    public var host = ""
    /// Empty means 22.
    public var port = ""
    public var user = ""
    public var passwordMode: PasswordMode = .keychain
    public var usesKey = false
    /// Path of the private key file. Empty with `usesKey` means ~/.ssh/config decides.
    public var keyPath = ""

    public init() {}

    public var effectivePort: Int { Int(port.trimmingCharacters(in: .whitespaces)) ?? 22 }
}

/// The look a connection's windows open with. `nil` means "use the default from Settings".
public struct ConnectionLook: Codable, Equatable, Sendable {
    public var lightStyle: String?
    public var darkStyle: String?
    /// "light" or "dark": the connection's windows are always so, whatever macOS shows.
    public var mode: String?
    public var opacity: Double?
    public var blur: Double?

    public init(lightStyle: String? = nil, darkStyle: String? = nil, opacity: Double? = nil, blur: Double? = nil) {
        self.lightStyle = lightStyle
        self.darkStyle = darkStyle
        self.opacity = opacity
        self.blur = blur
    }
}

/// One saved connection. Passwords are not part of it: they live in the Keychain
/// under the connection's id.
public struct SavedConnection: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var driver: Driver
    public var name = ""

    /// Status colour as six hex digits without "#"; empty for none.
    public var statusColor = ""
    /// Tag name; empty for no tag.
    public var tag = ""
    public var safeMode: SafeMode = .silent

    /// True when `host` holds the path of a socket file (MySQL, MariaDB, Redis).
    public var usesSocket = false
    /// Host name, IP address or socket path.
    public var host = ""
    /// Empty means the driver's default port.
    public var port = ""
    public var user = ""
    public var passwordMode: PasswordMode = .keychain
    /// The command whose output is the password, for `PasswordMode.commandLine`.
    public var passwordCommand = ""
    public var database = ""

    /// SQLite: path of the database file.
    public var filePath = ""
    /// MongoDB: the whole connection URL.
    public var url = ""

    /// One of `driver.sslModes`; empty means the first one.
    public var sslMode = ""
    /// PostgreSQL: "POSTGRES" or "DIRECT".
    public var sslNegotiation = "POSTGRES"
    public var sslKeyPath = ""
    public var sslCertPath = ""
    public var sslCAPath = ""
    /// MySQL: server name sent for SNI routing.
    public var sniName = ""

    /// One of `driver.dialects`; empty means the first one.
    public var dialect = ""
    /// Redis: "Default" or "Sentinel".
    public var redisMode = "Default"

    /// The switches of the "Other options" menu that are on, by name.
    public var options: Set<String> = []

    public var ssh = SSHSettings()

    /// SQL statements run right after the connection opens.
    public var bootstrapSQL = ""
    /// A bash script run before the connection opens.
    public var bootstrapScript = ""

    public var look = ConnectionLook()

    public init(id: UUID = UUID(), driver: Driver) {
        self.id = id
        self.driver = driver
    }

    /// Names of the "Other options" switches.
    public enum Option {
        public static let loadSystemSchemas = "loadSystemSchemas"
        public static let disableChannelBinding = "disableChannelBinding"
        public static let cleartextPlugin = "cleartextPlugin"
        public static let loadDataLocalInfile = "loadDataLocalInfile"
    }

    /// Redis and Valkey: `host` names Sentinels, not the server itself.
    public var usesSentinel: Bool { [.redis, .valkey].contains(driver) && redisMode == "Sentinel" && !usesSocket }

    /// The database host is written as the address of the SSH server: from there the database is usually at 127.0.0.1.
    public var namesSSHServerAsHost: Bool {
        guard ssh.isEnabled, driver.supportsSSH, !usesSocket else { return false }
        let server = ssh.host.trimmingCharacters(in: .whitespaces).lowercased()
        let place = driver == .mongodb ? KnownTargets.target(of: { var c = self; c.ssh.isEnabled = false; return c }()) : host
        let database = place.split(separator: ":").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        return !server.isEmpty && server == database && !["127.0.0.1", "localhost"].contains(server)
    }

    public var effectivePort: Int? {
        Int(port.trimmingCharacters(in: .whitespaces)) ?? driver.defaultPort
    }

    public var effectiveSSLMode: String {
        sslMode.isEmpty ? (driver.sslModes.first ?? "") : sslMode
    }

    /// The name shown in lists: the given name, or the address when there is none.
    public var title: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? (subtitle.isEmpty ? "Untitled" : subtitle) : trimmed
    }

    /// The second line of a list row: where the connection goes.
    public var subtitle: String {
        switch driver {
        case .sqlite:
            return filePath
        case .mongodb:
            return ConnectionURL.withoutPassword(url)
        default:
            var text = host.isEmpty ? "127.0.0.1" : host
            if ssh.isEnabled, !ssh.host.isEmpty {
                text = "\(ssh.host) → \(text)"
            }
            if !database.isEmpty {
                text += " : \(database)"
            }
            return text
        }
    }

    // Tolerant decoding: a file written by an older build may lack newer fields.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        driver = try c.decode(Driver.self, forKey: .driver)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        statusColor = try c.decodeIfPresent(String.self, forKey: .statusColor) ?? ""
        tag = try c.decodeIfPresent(String.self, forKey: .tag) ?? ""
        safeMode = try c.decodeIfPresent(SafeMode.self, forKey: .safeMode) ?? .silent
        usesSocket = try c.decodeIfPresent(Bool.self, forKey: .usesSocket) ?? false
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try c.decodeIfPresent(String.self, forKey: .port) ?? ""
        user = try c.decodeIfPresent(String.self, forKey: .user) ?? ""
        passwordMode = try c.decodeIfPresent(PasswordMode.self, forKey: .passwordMode) ?? .keychain
        passwordCommand = try c.decodeIfPresent(String.self, forKey: .passwordCommand) ?? ""
        database = try c.decodeIfPresent(String.self, forKey: .database) ?? ""
        filePath = try c.decodeIfPresent(String.self, forKey: .filePath) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        sslMode = try c.decodeIfPresent(String.self, forKey: .sslMode) ?? ""
        sslNegotiation = try c.decodeIfPresent(String.self, forKey: .sslNegotiation) ?? "POSTGRES"
        sslKeyPath = try c.decodeIfPresent(String.self, forKey: .sslKeyPath) ?? ""
        sslCertPath = try c.decodeIfPresent(String.self, forKey: .sslCertPath) ?? ""
        sslCAPath = try c.decodeIfPresent(String.self, forKey: .sslCAPath) ?? ""
        sniName = try c.decodeIfPresent(String.self, forKey: .sniName) ?? ""
        dialect = try c.decodeIfPresent(String.self, forKey: .dialect) ?? ""
        redisMode = try c.decodeIfPresent(String.self, forKey: .redisMode) ?? "Default"
        options = try c.decodeIfPresent(Set<String>.self, forKey: .options) ?? []
        ssh = try c.decodeIfPresent(SSHSettings.self, forKey: .ssh) ?? SSHSettings()
        bootstrapSQL = try c.decodeIfPresent(String.self, forKey: .bootstrapSQL) ?? ""
        bootstrapScript = try c.decodeIfPresent(String.self, forKey: .bootstrapScript) ?? ""
        look = try c.decodeIfPresent(ConnectionLook.self, forKey: .look) ?? ConnectionLook()
    }
}

/// A folder of connections in the list. Groups can hold groups.
public struct ConnectionGroup: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// Name of an SF Symbol; empty for the plain folder.
    public var icon: String
    public var isExpanded: Bool
    public var items: [LibraryItem]

    public init(id: UUID = UUID(), name: String, icon: String = "", isExpanded: Bool = true, items: [LibraryItem] = []) {
        self.id = id
        self.name = name
        self.icon = icon
        self.isExpanded = isExpanded
        self.items = items
    }
}

/// One entry of the connection list: a connection or a group.
public enum LibraryItem: Codable, Equatable, Identifiable, Sendable {
    case connection(SavedConnection)
    case group(ConnectionGroup)

    public var id: UUID {
        switch self {
        case .connection(let connection): connection.id
        case .group(let group): group.id
        }
    }

    public var name: String {
        switch self {
        case .connection(let connection): connection.title
        case .group(let group): group.name
        }
    }
}
