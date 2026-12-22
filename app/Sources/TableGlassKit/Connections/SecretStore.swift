import Foundation
import Security

/// Which secret of a connection.
public enum SecretKind: String, Sendable, CaseIterable {
    case password
    case sshPassword
    case sshKeyPassphrase
    case sqlitePassphrase
}

/// Where passwords are kept. The app uses the macOS Keychain; tests use memory.
public protocol SecretStore: AnyObject, Sendable {
    func secret(_ kind: SecretKind, for connection: UUID) throws -> String?
    /// An empty or `nil` value removes the secret.
    func setSecret(_ value: String?, _ kind: SecretKind, for connection: UUID) throws
}

extension SecretStore {
    /// Removes every secret of a connection, for when it is deleted.
    public func removeAll(for connection: UUID) throws {
        for kind in SecretKind.allCases {
            try setSecret(nil, kind, for: connection)
        }
    }

    /// Copies every secret of one connection to another, for "Duplicate".
    public func copyAll(from source: UUID, to target: UUID) throws {
        for kind in SecretKind.allCases {
            try setSecret(try secret(kind, for: source), kind, for: target)
        }
    }
}

public struct KeychainError: Error, LocalizedError, Equatable {
    public let status: OSStatus

    public var errorDescription: String? {
        let detail = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return "The Keychain could not be used: \(detail)"
    }
}

/// Generic passwords in the login Keychain, one per connection and kind.
public final class KeychainSecretStore: SecretStore {
    private let service: String

    public init(service: String = "io.github.enf-alan.tableglass") {
        self.service = service
    }

    private func query(_ kind: SecretKind, _ connection: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "\(connection.uuidString).\(kind.rawValue)",
        ]
    }

    public func secret(_ kind: SecretKind, for connection: UUID) throws -> String? {
        var query = query(kind, connection)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func setSecret(_ value: String?, _ kind: SecretKind, for connection: UUID) throws {
        let query = query(kind, connection)
        guard let value, !value.isEmpty else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        let data = Data(value.utf8)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "TableGlass connection"
            let status = SecItemAdd(add as CFDictionary, nil)
            guard status == errSecSuccess else { throw KeychainError(status: status) }
        } else if update != errSecSuccess {
            throw KeychainError(status: update)
        }
    }
}

/// Keeps secrets in memory only. For tests and for previews of the app.
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    public init() {}

    private func key(_ kind: SecretKind, _ connection: UUID) -> String {
        "\(connection.uuidString).\(kind.rawValue)"
    }

    public func secret(_ kind: SecretKind, for connection: UUID) throws -> String? {
        lock.withLock { values[key(kind, connection)] }
    }

    public func setSecret(_ value: String?, _ kind: SecretKind, for connection: UUID) throws {
        lock.withLock {
            if let value, !value.isEmpty {
                values[key(kind, connection)] = value
            } else {
                values[key(kind, connection)] = nil
            }
        }
    }

    public var count: Int { lock.withLock { values.count } }
}
