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

    /// The workspaces that were open when the app was quit are opened again when it starts.
    /// macOS starts the app when a scheduled task is due.
    public var startsForTasks: Bool {
        didSet { defaults.set(startsForTasks, forKey: "tasks.startsApp") }
    }
    /// Asks GitHub once a day for a newer release.
    public var checksForUpdates: Bool {
        didSet { defaults.set(checksForUpdates, forKey: "updates.checksByItself") }
    }
    public var reopensWorkspaces: Bool {
        didSet { defaults.set(reopensWorkspaces, forKey: "general.reopensWorkspaces") }
    }

    /// The safe mode a new connection starts with.
    public var defaultSafeMode: SafeMode {
        didSet { defaults.set(defaultSafeMode.rawValue, forKey: "security.defaultSafeMode") }
    }

    /// Ask before an UPDATE or DELETE that has no WHERE, whatever the connection's safe mode.
    public var warnsWithoutWhere: Bool {
        didSet { defaults.set(warnsWithoutWhere, forKey: "security.warnWithoutWhere") }
    }

    /// A safe mode's window takes a finger instead of the password.
    public var safeModeTouchID: Bool {
        didSet { defaults.set(safeModeTouchID, forKey: "security.safeModeTouchID") }
    }

    /// After how many seconds a running query is asked about; 0 never asks.
    public var queryTimeout: Int {
        didSet { defaults.set(max(0, queryTimeout), forKey: "general.queryTimeout") }
    }

    /// A sign of life every 30 seconds, so that an idle connection stays open.
    public var keepsAlive: Bool {
        didSet { defaults.set(keepsAlive, forKey: "general.keepsAlive") }
    }

    /// Tables with more rows than this show the server's guess instead of a count; 0 always counts.
    public var estimatesRowsOver: Int {
        didSet { defaults.set(max(0, estimatesRowsOver), forKey: "table.estimatesRowsOver") }
    }

    /// The file name of an export of one table or result, and of one file for several tables.
    public var exportName: String { didSet { defaults.set(exportName, forKey: "export.fileName") } }
    public var exportBundleName: String { didSet { defaults.set(exportBundleName, forKey: "export.bundleName") } }
    public static let standardExportName = "{table}"
    public static let standardBundleName = "{database}"

    /// What a CSV export starts with.
    public var csvDelimiter: ExportOptions.Delimiter {
        didSet { defaults.set(csvDelimiter.rawValue, forKey: "csv.delimiter") }
    }

    public var csvQuote: ExportOptions.Quote {
        didSet { defaults.set(csvQuote.rawValue, forKey: "csv.quote") }
    }

    public var csvLineBreak: ExportOptions.LineBreak {
        didSet { defaults.set(csvLineBreak.rawValue, forKey: "csv.lineBreak") }
    }

    public var csvDecimal: ExportOptions.Decimal {
        didSet { defaults.set(csvDecimal.rawValue, forKey: "csv.decimal") }
    }

    /// "Open containing folder" after an export.
    public var offersFolder: Bool {
        didSet { defaults.set(offersFolder, forKey: "export.offersFolder") }
    }

    public var consoleColors: Bool {
        didSet { defaults.set(consoleColors, forKey: "console.colors") }
    }

    public var progressStyle: ProgressStyle {
        didSet { defaults.set(progressStyle.rawValue, forKey: "status.progressStyle") }
    }

    /// The strip with the open workspaces at the left edge can be folded away.
    public var showsStrip: Bool {
        didSet { defaults.set(showsStrip, forKey: "strip.isShown") }
    }

    /// What stands under the icons of the workspace strip.
    public var stripShowsDatabase: Bool {
        didSet { defaults.set(stripShowsDatabase, forKey: "strip.showsDatabase") }
    }

    public var stripShowsConnection: Bool {
        didSet { defaults.set(stripShowsConnection, forKey: "strip.showsConnection") }
    }

    /// Which panes of a workspace window are open, and their sizes.
    @ObservationIgnored public let panes: PaneLayout

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        panes = PaneLayout(defaults: defaults)
        newTabOpens = defaults.string(forKey: "general.newTabOpens").flatMap(NewTab.init(rawValue:)) ?? .query
        startsForTasks = defaults.bool(forKey: "tasks.startsApp")
        checksForUpdates = defaults.object(forKey: "updates.checksByItself") as? Bool ?? true
        reopensWorkspaces = defaults.bool(forKey: "general.reopensWorkspaces")
        defaultSafeMode = defaults.string(forKey: "security.defaultSafeMode").flatMap(SafeMode.init(rawValue:)) ?? .silent
        warnsWithoutWhere = defaults.object(forKey: "security.warnWithoutWhere") as? Bool ?? true
        safeModeTouchID = defaults.bool(forKey: "security.safeModeTouchID")
        queryTimeout = defaults.object(forKey: "general.queryTimeout") as? Int ?? 300
        keepsAlive = defaults.object(forKey: "general.keepsAlive") as? Bool ?? true
        estimatesRowsOver = defaults.object(forKey: "table.estimatesRowsOver") as? Int ?? 1_000_000
        exportName = defaults.string(forKey: "export.fileName") ?? Self.standardExportName
        exportBundleName = defaults.string(forKey: "export.bundleName") ?? Self.standardBundleName
        csvDelimiter = defaults.string(forKey: "csv.delimiter").flatMap(ExportOptions.Delimiter.init(rawValue:)) ?? .comma
        csvQuote = defaults.string(forKey: "csv.quote").flatMap(ExportOptions.Quote.init(rawValue:)) ?? .double
        csvLineBreak = defaults.string(forKey: "csv.lineBreak").flatMap(ExportOptions.LineBreak.init(rawValue:)) ?? .lf
        csvDecimal = defaults.string(forKey: "csv.decimal").flatMap(ExportOptions.Decimal.init(rawValue:)) ?? .point
        offersFolder = defaults.object(forKey: "export.offersFolder") as? Bool ?? true
        consoleColors = defaults.object(forKey: "console.colors") as? Bool ?? true
        progressStyle = defaults.string(forKey: "status.progressStyle").flatMap(ProgressStyle.init(rawValue:)) ?? .line
        showsStrip = defaults.object(forKey: "strip.isShown") as? Bool ?? true
        stripShowsDatabase = defaults.object(forKey: "strip.showsDatabase") as? Bool ?? true
        stripShowsConnection = defaults.bool(forKey: "strip.showsConnection")
    }

    /// Everything as the app starts with it.
    public func restoreDefaults() {
        newTabOpens = .query
        startsForTasks = false
        reopensWorkspaces = false
        defaultSafeMode = .silent
        warnsWithoutWhere = true
        safeModeTouchID = false
        queryTimeout = 300
        keepsAlive = true
        estimatesRowsOver = 1_000_000
        (csvDelimiter, csvQuote, csvLineBreak, csvDecimal) = (.comma, .double, .lf, .point)
        offersFolder = true
        consoleColors = true
        progressStyle = .line
        showsStrip = true
        stripShowsDatabase = true
        stripShowsConnection = false
    }
}
