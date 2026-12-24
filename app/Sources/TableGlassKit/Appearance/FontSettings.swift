import AppKit
import Observation
import SwiftUI

/// Fonts and spacing of the SQL editor, the data table and the left sidebar. An empty family is the system's font.
@MainActor
@Observable
public final class FontSettings {
    public static let shared = FontSettings()

    public static let lineHeights = 1.0...2.0
    public static let sizes = 9.0...24.0
    public static let paddings = 0.0...12.0

    @ObservationIgnored private let defaults: UserDefaults

    public var editorFont: String { didSet { defaults.set(editorFont, forKey: "fonts.editor") } }
    /// Times the font's own line height.
    public var editorLineHeight: Double { didSet { defaults.set(editorLineHeight, forKey: "fonts.editor.lineHeight") } }
    public var tableFont: String { didSet { defaults.set(tableFont, forKey: "fonts.table") } }
    public var tableSize: Double { didSet { defaults.set(tableSize, forKey: "fonts.table.size") } }
    /// Above and below the text of a row.
    public var tablePadding: Double { didSet { defaults.set(tablePadding, forKey: "fonts.table.padding") } }
    public var sidebarFont: String { didSet { defaults.set(sidebarFont, forKey: "fonts.sidebar") } }
    public var sidebarSize: Double { didSet { defaults.set(sidebarSize, forKey: "fonts.sidebar.size") } }
    public var sidebarPadding: Double { didSet { defaults.set(sidebarPadding, forKey: "fonts.sidebar.padding") } }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func number(_ key: String, _ standard: Double, _ range: ClosedRange<Double>) -> Double {
            (defaults.object(forKey: key) as? Double).map { min(max($0, range.lowerBound), range.upperBound) } ?? standard
        }
        editorFont = defaults.string(forKey: "fonts.editor") ?? ""
        editorLineHeight = number("fonts.editor.lineHeight", 1, Self.lineHeights)
        tableFont = defaults.string(forKey: "fonts.table") ?? ""
        tableSize = number("fonts.table.size", 12, Self.sizes)
        tablePadding = number("fonts.table.padding", 3, Self.paddings)
        sidebarFont = defaults.string(forKey: "fonts.sidebar") ?? ""
        sidebarSize = number("fonts.sidebar.size", 13, Self.sizes)
        sidebarPadding = number("fonts.sidebar.padding", 0, Self.paddings)
    }

    public func restoreDefaults() {
        editorFont = ""
        editorLineHeight = 1
        tableFont = ""
        tableSize = 12
        tablePadding = 3
        sidebarFont = ""
        sidebarSize = 13
        sidebarPadding = 0
    }

    /// A font that was removed from the Mac falls back to the system's.
    public static func font(_ family: String, size: Double, monospaced: Bool) -> NSFont {
        let standard = monospaced ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size)
        guard !family.isEmpty else { return standard }
        return NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) ?? standard
    }

    public func editor(size: Double) -> NSFont { Self.font(editorFont, size: size, monospaced: true) }
    public var table: NSFont { Self.font(tableFont, size: tableSize, monospaced: false) }
    public var sidebar: Font { Font(Self.font(sidebarFont, size: sidebarSize, monospaced: false)) }

    /// 22 points with the standard font and padding.
    public var rowHeight: CGFloat {
        (NSLayoutManager().defaultLineHeight(for: table) + 2 * tablePadding + 1).rounded(.up)
    }

    public static let families: [String] = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }
}
