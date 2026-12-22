import CommonCrypto
import CryptoKit
import Foundation

/// The file that "Export Connections" writes and "Import Connection > From File..." reads.
///
/// It is TableGlass's own format (JSON). With a file password the contents are
/// sealed with AES-256-GCM, the key coming from the password by PBKDF2-SHA256.
/// Private key files are never part of it; connections keep only their paths.
public enum ConnectionExport {
    public static let fileExtension = "tableglassconnection"

    /// What is exported: connections and groups, the tags they use, and the
    /// passwords the user chose to include.
    public struct Contents: Codable, Equatable, Sendable {
        public var items: [LibraryItem]
        public var tags: [ConnectionTag]
        /// Connection id, then the kind of secret, to its value.
        public var secrets: [String: [String: String]]

        public init(items: [LibraryItem], tags: [ConnectionTag] = [], secrets: [String: [String: String]] = [:]) {
            self.items = items
            self.tags = tags
            self.secrets = secrets
        }

        public var connections: [SavedConnection] { Self.connections(in: items) }

        public var groupCount: Int { Self.groups(in: items) }

        private static func connections(in items: [LibraryItem]) -> [SavedConnection] {
            items.flatMap { item -> [SavedConnection] in
                switch item {
                case .connection(let connection): [connection]
                case .group(let group): connections(in: group.items)
                }
            }
        }

        private static func groups(in items: [LibraryItem]) -> Int {
            items.reduce(0) { count, item in
                if case .group(let group) = item { count + 1 + groups(in: group.items) } else { count }
            }
        }
    }

    public enum Failure: LocalizedError, Equatable {
        case notAnExportFile
        case newerVersion
        case passwordNeeded
        case wrongPassword

        public var errorDescription: String? {
            switch self {
            case .notAnExportFile: "This is not a TableGlass connection file."
            case .newerVersion: "This file was made by a newer version of TableGlass."
            case .passwordNeeded: "This file is protected. Enter its password."
            case .wrongPassword: "The password is not right."
            }
        }
    }

    private struct Envelope: Codable {
        var format = "tableglass-connections"
        var version = 1
        var contents: Contents?
        var kdf: String?
        var iterations: Int?
        var salt: Data?
        var sealed: Data?
    }

    private static let iterations = 600_000

    /// Which secrets a choice in the export window covers.
    public static let databaseSecrets: [SecretKind] = [.password, .sqlitePassphrase]
    public static let serverSecrets: [SecretKind] = [.sshPassword, .sshKeyPassphrase]

    /// Collects what to export. Secrets that are not asked for stay out.
    public static func contents(
        of items: [LibraryItem], tags: [ConnectionTag], secrets: SecretStore,
        includeDatabasePasswords: Bool, includeServerPasswords: Bool
    ) -> Contents {
        var result = Contents(items: items)
        let kinds = (includeDatabasePasswords ? databaseSecrets : []) + (includeServerPasswords ? serverSecrets : [])
        for connection in result.connections {
            var found: [String: String] = [:]
            for kind in kinds {
                if let value = (try? secrets.secret(kind, for: connection.id)) ?? nil, !value.isEmpty {
                    found[kind.rawValue] = value
                }
            }
            if !found.isEmpty {
                result.secrets[connection.id.uuidString] = found
            }
        }
        let used = Set(result.connections.map(\.tag))
        result.tags = tags.filter { used.contains($0.name) }
        return result
    }

    public static func encode(_ contents: Contents, password: String) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var envelope = Envelope()
        if password.isEmpty {
            envelope.contents = contents
        } else {
            var salt = Data(count: 16)
            let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
            guard status == errSecSuccess else { throw CocoaError(.fileWriteUnknown) }
            let box = try AES.GCM.seal(try encoder.encode(contents), using: key(password, salt: salt, iterations: iterations))
            envelope.kdf = "pbkdf2-sha256"
            envelope.iterations = iterations
            envelope.salt = salt
            envelope.sealed = box.combined
        }
        return try encoder.encode(envelope)
    }

    public static func isProtected(_ data: Data) throws -> Bool {
        try envelope(data).sealed != nil
    }

    public static func decode(_ data: Data, password: String = "") throws -> Contents {
        let envelope = try envelope(data)
        if let contents = envelope.contents {
            return contents
        }
        guard let sealed = envelope.sealed, let salt = envelope.salt, let rounds = envelope.iterations,
              envelope.kdf == "pbkdf2-sha256", (1...10_000_000).contains(rounds)
        else { throw Failure.notAnExportFile }
        guard !password.isEmpty else { throw Failure.passwordNeeded }
        do {
            let plain = try AES.GCM.open(try AES.GCM.SealedBox(combined: sealed), using: key(password, salt: salt, iterations: rounds))
            return try JSONDecoder().decode(Contents.self, from: plain)
        } catch {
            throw Failure.wrongPassword
        }
    }

    private static func envelope(_ data: Data) throws -> Envelope {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.format == "tableglass-connections"
        else { throw Failure.notAnExportFile }
        guard envelope.version == 1 else { throw Failure.newerVersion }
        return envelope
    }

    private static func key(_ password: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        var derived = [UInt8](repeating: 0, count: 32)
        let bytes = Array(password.utf8)
        let status = salt.withUnsafeBytes { saltBytes in
            bytes.withUnsafeBufferPointer { passwordBytes in
                passwordBytes.withMemoryRebound(to: CChar.self) { chars in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2), chars.baseAddress, bytes.count,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &derived, derived.count
                    )
                }
            }
        }
        guard status == kCCSuccess else { throw Failure.wrongPassword }
        return SymmetricKey(data: derived)
    }

    /// The same items under new ids, so that importing a file twice, or a file
    /// exported from this very list, never collides with what is there. Returns
    /// the old id of each connection next to its new one, for the secrets.
    public static func withNewIDs(_ items: [LibraryItem]) -> (items: [LibraryItem], ids: [UUID: UUID]) {
        var ids: [UUID: UUID] = [:]
        func renew(_ item: LibraryItem) -> LibraryItem {
            switch item {
            case .connection(var connection):
                let new = UUID()
                ids[connection.id] = new
                connection.id = new
                return .connection(connection)
            case .group(var group):
                group.id = UUID()
                group.items = group.items.map(renew)
                return .group(group)
            }
        }
        return (items.map(renew), ids)
    }
}
