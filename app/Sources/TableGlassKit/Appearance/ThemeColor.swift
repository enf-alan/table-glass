import AppKit
import SwiftUI

/// Every colour of a theme that can be changed. The raw value is its name in a theme file.
public enum ThemeColor: String, CaseIterable, Codable, Sendable, CodingKeyRepresentable {
    // SQL editor
    case comment = "editor.comment"
    case number = "editor.number"
    case singleQuoted = "editor.singleQuoted"
    case doubleQuoted = "editor.doubleQuoted"
    case backtickQuoted = "editor.backtickQuoted"
    case bracketQuoted = "editor.bracketQuoted"
    case keyword = "editor.keyword"
    case identifier = "editor.identifier"
    case function = "editor.function"
    case editorText = "editor.text"
    case jsonKey = "editor.jsonKey"
    case currentQuery = "editor.currentQuery"
    case selection = "editor.selection"
    case errorBackground = "editor.error"
    case matchingBracket = "editor.matchingBracket"
    case invisibles = "editor.invisibles"

    // Data table
    case gridSeparator = "grid.separator"
    case oddRow = "grid.oddRow"
    case evenRow = "grid.evenRow"
    case rowNumbers = "grid.rowNumbers"
    case headerBackground = "grid.headerBackground"
    case headerText = "grid.headerText"
    case cellText = "grid.text"
    case placeholderText = "grid.placeholder"
    case dropdownText = "grid.dropdown"
    case dateText = "grid.date"
    case foreignKeyText = "grid.foreignKey"
    case iconCellText = "grid.iconCell"
    case rowDetailText = "grid.rowDetail"
    case inactiveSelectionText = "grid.inactiveSelectionText"
    case cellArrows = "grid.arrows"
    case cellBorder = "grid.cellBorder"
    case cellSelection = "grid.selection"
    case deletedRow = "grid.deleted"
    case modifiedCell = "grid.modified"
    case insertedRow = "grid.inserted"

    // Application
    case windowBackground = "app.window"
    case mainText = "app.text"
    case accent = "app.accent"
    case contentBackground = "app.content"
    case sidebarBackground = "app.sidebar"
    case sectionSeparator = "app.separator"
    case controlBorder = "app.controlBorder"
    case controlBackground = "app.control"
    case welcomeButton = "app.welcomeButton"
    case validInput = "app.validInput"
    case invalidInput = "app.invalidInput"
    case success = "app.success"
    case warning = "app.warning"
    case failure = "app.error"
    case commandLog = "app.commandLog"
    case queryMessage = "app.queryMessage"
    case searchCount = "app.searchCount"
    case statusBorder = "app.statusBorder"
    case statusBackground = "app.status"
    case statusError = "app.statusError"
    case statusDisconnected = "app.statusDisconnected"
    case statusReconnecting = "app.statusReconnecting"
    case selectedTab = "app.selectedTab"
    case selectedInactive = "app.selectedInactive"
    case tabBackground = "app.tab"
    case tabHover = "app.tabHover"
    case selectedTextBarInactive = "app.selectedTextBarInactive"
    case selectedTextWindowInactive = "app.selectedTextWindowInactive"
    case unselectedTabText = "app.unselectedTabText"
    case tabButtonHover = "app.tabButtonHover"
    case connection1 = "connection.1"
    case connection2 = "connection.2"
    case connection3 = "connection.3"
    case connection4 = "connection.4"
    case connection5 = "connection.5"
    case chart1 = "chart.1"
    case chart2 = "chart.2"
    case chart3 = "chart.3"
    case chart4 = "chart.4"
    case chart5 = "chart.5"
    case mapOutline = "map.outline"
    case mapFill1 = "map.fill1"
    case mapFill2 = "map.fill2"
    case mapFill3 = "map.fill3"

    public enum Group: String, CaseIterable, Sendable {
        case editor = "SQL Editor"
        case table = "Data Table"
        case application = "Application"
    }

    public var group: Group {
        if rawValue.hasPrefix("editor.") { return .editor }
        return rawValue.hasPrefix("grid.") ? .table : .application
    }

    public static func all(in group: Group) -> [ThemeColor] { allCases.filter { $0.group == group } }

    public static let charts: [ThemeColor] = [.chart1, .chart2, .chart3, .chart4, .chart5]
    public static let connections: [ThemeColor] = [.connection1, .connection2, .connection3, .connection4, .connection5]

    public var label: String {
        switch self {
        case .comment: "Comment text"
        case .number: "Number text"
        case .singleQuoted: "Single quoted text"
        case .doubleQuoted: "Double quoted text"
        case .backtickQuoted: "Backtick quoted text"
        case .bracketQuoted: "Bracket quoted text"
        case .keyword: "Keyword text"
        case .identifier: "Identifier text"
        case .function: "Function text"
        case .editorText: "Default editor text"
        case .jsonKey: "JSON key text"
        case .currentQuery: "Current query background"
        case .selection: "Selection background"
        case .errorBackground: "Error background"
        case .matchingBracket: "Matching bracket background"
        case .invisibles: "Invisible characters"
        case .gridSeparator: "Grid & Ruler Separator"
        case .oddRow: "Odd row background"
        case .evenRow: "Even row background"
        case .rowNumbers: "Row numbers and handles"
        case .headerBackground: "Column header background"
        case .headerText: "Column header text"
        case .cellText: "Default cell text"
        case .placeholderText: "Placeholder text"
        case .dropdownText: "Dropdown text"
        case .dateText: "Date and time text"
        case .foreignKeyText: "Foreign key text"
        case .iconCellText: "Icon cell text"
        case .rowDetailText: "Row detail text"
        case .inactiveSelectionText: "Inactive selection text"
        case .cellArrows: "Cell arrows and chevrons"
        case .cellBorder: "Cell selection border"
        case .cellSelection: "Cell selection background"
        case .deletedRow: "Deleted content background"
        case .modifiedCell: "Modified content background"
        case .insertedRow: "Inserted content background"
        case .windowBackground: "Window background"
        case .mainText: "Main text"
        case .accent: "Accent"
        case .contentBackground: "Content background"
        case .sidebarBackground: "Sidebar background"
        case .sectionSeparator: "Section separator"
        case .controlBorder: "Control border"
        case .controlBackground: "Control background"
        case .welcomeButton: "Welcome button background"
        case .validInput: "Valid input background"
        case .invalidInput: "Invalid input background"
        case .success: "Success notification"
        case .warning: "Warning notification"
        case .failure: "Error notification"
        case .commandLog: "Command log text"
        case .queryMessage: "Query message text"
        case .searchCount: "Search result count"
        case .statusBorder: "Status border"
        case .statusBackground: "Default status background"
        case .statusError: "Error status background"
        case .statusDisconnected: "Disconnected background"
        case .statusReconnecting: "Reconnecting background"
        case .selectedTab: "Selected tab background"
        case .selectedInactive: "Selected background (window inactive)"
        case .tabBackground: "Tab background"
        case .tabHover: "Tab hover background"
        case .selectedTextBarInactive: "Selected text (bar inactive)"
        case .selectedTextWindowInactive: "Selected text (window inactive)"
        case .unselectedTabText: "Unselected tab text"
        case .tabButtonHover: "Tab button hover background"
        case .connection1: "Connection color 1"
        case .connection2: "Connection color 2"
        case .connection3: "Connection color 3"
        case .connection4: "Connection color 4"
        case .connection5: "Connection color 5"
        case .chart1: "Chart color 1"
        case .chart2: "Chart color 2"
        case .chart3: "Chart color 3"
        case .chart4: "Chart color 4"
        case .chart5: "Chart color 5"
        case .mapOutline: "Geometry outline"
        case .mapFill1: "Polygon fill 1"
        case .mapFill2: "Polygon fill 2"
        case .mapFill3: "Polygon fill 3"
        }
    }

    /// What the colour is when the theme does not name it.
    func standard(in style: AppStyle) -> HexColor {
        let text = style.foreground, accent = style.accent
        return switch self {
        case .comment: style.muted
        case .number: style.number
        case .singleQuoted: style.string
        case .doubleQuoted, .backtickQuoted, .bracketQuoted, .function, .jsonKey: style.function
        case .keyword: style.keyword
        case .identifier, .editorText: text
        case .currentQuery: accent.alpha(0.08)
        case .selection: accent.alpha(0.30)
        case .errorBackground: style.error.alpha(0.20)
        case .matchingBracket: accent.alpha(0.35)
        case .invisibles: style.muted.alpha(0.70)
        case .gridSeparator: text.alpha(0.12)
        case .oddRow: text.alpha(0)
        case .evenRow: HexColor("808080").alpha(0.13)
        case .rowNumbers: text.alpha(0.50)
        case .headerBackground: text.alpha(0)
        case .headerText, .cellText, .dropdownText, .dateText, .foreignKeyText, .rowDetailText, .inactiveSelectionText: text
        case .placeholderText, .cellArrows: text.alpha(0.42)
        case .iconCellText: text.alpha(0.68)
        case .cellBorder: accent
        case .cellSelection: accent.alpha(0.26)
        case .deletedRow: HexColor("FF3B30").alpha(0.22)
        case .modifiedCell: HexColor("FFCC00").alpha(0.30)
        case .insertedRow: HexColor("34C759").alpha(0.22)
        case .windowBackground: style.background
        case .mainText: text
        case .accent: accent
        case .contentBackground, .sidebarBackground: style.background.alpha(0)
        case .sectionSeparator: text.alpha(0.12)
        case .controlBorder: text.alpha(0)
        case .controlBackground: text.alpha(0.08)
        case .welcomeButton: accent.alpha(0)
        case .validInput: HexColor("34C759").alpha(0.18)
        case .invalidInput: HexColor("FF3B30").alpha(0.18)
        case .success: HexColor("34C759")
        case .warning: HexColor("FF9500")
        case .failure: HexColor("FF3B30")
        case .commandLog: text
        case .queryMessage, .searchCount: text.alpha(0.68)
        case .statusBorder: accent.alpha(0.55)
        case .statusBackground: accent.alpha(0.22)
        case .statusError: HexColor("FF3B30").alpha(0.22)
        case .statusDisconnected: text.alpha(0.10)
        case .statusReconnecting: HexColor("FFCC00").alpha(0.22)
        case .selectedTab: accent.alpha(0.24)
        case .selectedInactive: text.alpha(0.12)
        case .tabBackground: text.alpha(0.04)
        case .tabHover: text.alpha(0.09)
        case .selectedTextBarInactive, .selectedTextWindowInactive, .unselectedTabText: text
        case .tabButtonHover: text.alpha(0.12)
        // Five hues that stay apart for colour-blind eyes, in this order, each stepped for its ground.
        case .chart1: HexColor(style.isDark ? "338CED" : "257DE0")
        case .chart2: HexColor(style.isDark ? "E76624" : "F47230")
        case .chart3: HexColor(style.isDark ? "00A888" : "00B894")
        case .chart4: HexColor(style.isDark ? "D28E05" : "F2A600")
        case .chart5: HexColor(style.isDark ? "E24D8B" : "EE7FAC")
        case .mapOutline: HexColor(style.isDark ? "338CED" : "257DE0")
        case .mapFill1: HexColor(style.isDark ? "338CED" : "257DE0").alpha(0.30)
        case .mapFill2: HexColor(style.isDark ? "E76624" : "F47230").alpha(0.30)
        case .mapFill3: HexColor(style.isDark ? "00A888" : "00B894").alpha(0.30)
        case .connection1: HexColor("FF3B30")
        case .connection2: HexColor("FF9500")
        case .connection3: HexColor("FFCC00")
        case .connection4: HexColor("34C759")
        case .connection5: HexColor("007AFF")
        }
    }
}

extension AppStyle {
    /// The colour as the theme has it.
    public func hex(_ key: ThemeColor) -> HexColor { colors[key] ?? key.standard(in: self) }

    public subscript(_ key: ThemeColor) -> Color { hex(key).color }

    public func ns(_ key: ThemeColor) -> NSColor { hex(key).nsColor }

    /// The style with these colours instead of its own.
    public func applying(_ changes: [ThemeColor: HexColor]) -> AppStyle {
        guard !changes.isEmpty else { return self }
        var style = self
        style.colors.merge(changes.filter { $0.value.isValid }) { _, new in new }
        // The window draws its own see-through background, so this one is always solid.
        if let color = changes[.windowBackground], color.isValid {
            style.background = HexColor(String(color.hex.prefix(6)))
            style.colors[.windowBackground] = style.background
        }
        if let color = changes[.mainText], color.isValid { style.foreground = color }
        if let color = changes[.accent], color.isValid { style.accent = color }
        return style
    }
}
