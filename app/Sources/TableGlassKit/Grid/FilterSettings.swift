import Foundation

/// The settings behind the filter bar's gear. They hold for every table of every connection.
public final class FilterSettings: @unchecked Sendable {
    public static let shared = FilterSettings(defaults: .standard)

    public enum ColumnSort: String, CaseIterable, Sendable {
        case byName = "By Name"
        case byPosition = "By Ordinal Position"
    }

    public enum DefaultColumn: String, CaseIterable, Sendable {
        case primaryKey = "Primary key (if exist)"
        case anyColumn = "Any column"
        case rawSQL = "Raw SQL"
    }

    public enum DefaultOperator: String, CaseIterable, Sendable {
        case equal = "="
        case contains = "Contains"
    }

    public enum BarState: String, CaseIterable, Sendable {
        case remember = "Remember the last state"
        case alwaysShow = "Always show"
        case alwaysHide = "Always hide"
    }

    public enum TableSort: String, CaseIterable, Sendable {
        case none = "Do not sort"
        case ascending = "Sort Primary Columns in Ascending Order"
        case descending = "Sort Primary Columns in Descending Order"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    private func read<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
        defaults.string(forKey: key).flatMap(T.init(rawValue:)) ?? fallback
    }

    public var columnSort: ColumnSort {
        get { read("filter.columnSort", .byPosition) }
        set { defaults.set(newValue.rawValue, forKey: "filter.columnSort") }
    }

    public var defaultColumn: DefaultColumn {
        get { read("filter.defaultColumn", .primaryKey) }
        set { defaults.set(newValue.rawValue, forKey: "filter.defaultColumn") }
    }

    public var defaultOperator: DefaultOperator {
        get { read("filter.defaultOperator", .equal) }
        set { defaults.set(newValue.rawValue, forKey: "filter.defaultOperator") }
    }

    public var barState: BarState {
        get { read("filter.barState", .remember) }
        set { defaults.set(newValue.rawValue, forKey: "filter.barState") }
    }

    public var tableSort: TableSort {
        get { read("filter.tableSort", .ascending) }
        set { defaults.set(newValue.rawValue, forKey: "filter.tableSort") }
    }

    // MARK: The last state of the bar, per table

    private static let shownKey = "filter.barShown"
    /// No more tables than this are remembered; the oldest go first.
    static let rememberedTables = 500

    /// Whether the bar was open when this table was last left; false for a table never seen.
    public func barWasShown(place: String) -> Bool {
        (defaults.stringArray(forKey: Self.shownKey) ?? []).contains(place)
    }

    public func rememberBar(shown: Bool, place: String) {
        var places = (defaults.stringArray(forKey: Self.shownKey) ?? []).filter { $0 != place }
        if shown { places.append(place) }
        defaults.set(Array(places.suffix(Self.rememberedTables)), forKey: Self.shownKey)
    }
}
