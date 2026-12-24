import Foundation
import Observation

/// The settings of the app that are not about one editor or one look; remembered between runs.
@MainActor
@Observable
public final class AppSettings {
    public static let shared = AppSettings()

    /// What ⌘T opens.
    public enum NewTab: String, CaseIterable, Sendable {
        case query
        case empty

        public var label: String {
            switch self {
            case .query: "SQL Query Editor tab"
            case .empty: "Empty tab"
            }
        }
    }

    @ObservationIgnored private let defaults: UserDefaults

    public var newTabOpens: NewTab {
        didSet { defaults.set(newTabOpens.rawValue, forKey: "general.newTabOpens") }
    }

    /// The safe mode a new connection starts with.
    public var defaultSafeMode: SafeMode {
        didSet { defaults.set(defaultSafeMode.rawValue, forKey: "security.defaultSafeMode") }
    }

    /// Ask before an UPDATE or DELETE that has no WHERE, whatever the connection's safe mode.
    public var warnsWithoutWhere: Bool {
        didSet { defaults.set(warnsWithoutWhere, forKey: "security.warnWithoutWhere") }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        newTabOpens = defaults.string(forKey: "general.newTabOpens").flatMap(NewTab.init(rawValue:)) ?? .query
        defaultSafeMode = defaults.string(forKey: "security.defaultSafeMode").flatMap(SafeMode.init(rawValue:)) ?? .silent
        warnsWithoutWhere = defaults.object(forKey: "security.warnWithoutWhere") as? Bool ?? true
    }

    /// Everything as the app starts with it.
    public func restoreDefaults() {
        newTabOpens = .query
        defaultSafeMode = .silent
        warnsWithoutWhere = true
    }
}
