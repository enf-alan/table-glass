import Foundation
import Observation

/// The settings of Preferences > Table; they hold for every grid.
@MainActor
@Observable
public final class GridSettings {
    public static let shared = GridSettings()

    @ObservationIgnored private let defaults: UserDefaults

    public var numbersTableRows: Bool { didSet { defaults.set(numbersTableRows, forKey: "table.numbersTableRows") } }
    public var numbersResultRows: Bool { didSet { defaults.set(numbersResultRows, forKey: "table.numbersResultRows") } }
    public var shadesRows: Bool { didSet { defaults.set(shadesRows, forKey: "table.shadesRows") } }
    public var hidesScrollers: Bool { didSet { defaults.set(hidesScrollers, forKey: "table.hidesScrollers") } }
    /// The row detail sidebar's gear: JSON shown on several indented lines.
    public var prettyJSON: Bool { didSet { defaults.set(prettyJSON, forKey: "table.prettyJSON") } }

    /// Geometry of PostGIS and MySQL as text such as POINT(13.4 52.5), not as the bytes it is stored in.
    public var showsWKT: Bool { didSet { defaults.set(showsWKT, forKey: "table.showsWKT") } }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        numbersTableRows = defaults.bool(forKey: "table.numbersTableRows")
        numbersResultRows = defaults.bool(forKey: "table.numbersResultRows")
        shadesRows = defaults.bool(forKey: "table.shadesRows")
        hidesScrollers = defaults.object(forKey: "table.hidesScrollers") as? Bool ?? true
        showsWKT = defaults.object(forKey: "table.showsWKT") as? Bool ?? true
        prettyJSON = defaults.object(forKey: "table.prettyJSON") as? Bool ?? true
    }
}

/// The order and widths of a table's columns as the user left them.
public struct ColumnLayout: Codable, Equatable, Sendable {
    /// Column names from the left; empty is the table's own order.
    public var order: [String] = []
    /// Only the widths the user set.
    public var widths: [String: Double] = [:]

    public init() {}

    /// Columns the layout does not know (new ones) keep their place after the known ones.
    public func sorted<T>(_ columns: [T], name: (T) -> String) -> [T] {
        guard !order.isEmpty else { return columns }
        let places = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return columns.enumerated().sorted {
            (places[name($0.element)] ?? .max, $0.offset) < (places[name($1.element)] ?? .max, $1.offset)
        }.map(\.element)
    }
}

/// Where column layouts are kept between runs, by table.
public final class ColumnLayouts: @unchecked Sendable {
    public static let shared = ColumnLayouts(defaults: .standard)
    private let defaults: UserDefaults
    private static let key = "table.columnLayouts"
    /// No more tables than this are remembered; the oldest go first.
    static let remembered = 300

    private struct Entry: Codable {
        var place: String
        var layout: ColumnLayout
    }

    public init(defaults: UserDefaults) { self.defaults = defaults }

    private var entries: [Entry] {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    public func layout(for place: String) -> ColumnLayout {
        entries.first { $0.place == place }?.layout ?? ColumnLayout()
    }

    public func save(_ layout: ColumnLayout, for place: String) {
        var all = entries.filter { $0.place != place }
        if layout != ColumnLayout() { all.append(Entry(place: place, layout: layout)) }
        defaults.set(try? JSONEncoder().encode(Array(all.suffix(Self.remembered))), forKey: Self.key)
    }
}
