import AppKit
import Foundation
import Observation

/// Whether windows follow macOS between light and dark.
public enum AppearanceMode: String, CaseIterable, Sendable {
    case auto = "Auto"
    case light = "Always light"
    case dark = "Always dark"

    @MainActor public var appearance: NSAppearance? {
        switch self {
        case .auto: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// Holds the window appearance and remembers it between launches.
@MainActor
@Observable
public final class AppearanceStore {
    private enum Key {
        static let opacity = "appearance.window.opacity"
        static let blur = "appearance.window.blur"
        static let lightStyle = "appearance.style.light"
        static let darkStyle = "appearance.style.dark"
        static let mode = "appearance.mode"
    }

    private var lightID: String { didSet { defaults.set(lightID, forKey: Key.lightStyle) } }
    private var darkID: String { didSet { defaults.set(darkID, forKey: Key.darkStyle) } }

    /// The style of windows that have no style of their own, in light appearance.
    public var lightStyle: AppStyle {
        get { usable(lightID, dark: false) ?? themes.style(AppStyle.standardLight.id) ?? AppStyle.standardLight }
        set { if newValue.id != lightID { lightID = newValue.id } }
    }

    /// The same, in dark appearance.
    public var darkStyle: AppStyle {
        get { usable(darkID, dark: true) ?? themes.style(AppStyle.standardDark.id) ?? AppStyle.standardDark }
        set { if newValue.id != darkID { darkID = newValue.id } }
    }

    public var mode: AppearanceMode {
        didSet {
            guard mode != oldValue else { return }
            defaults.set(mode.rawValue, forKey: Key.mode)
            onMode?(mode)
        }
    }

    public var appearance: WindowAppearance {
        didSet {
            guard appearance != oldValue else { return }
            defaults.set(appearance.opacity, forKey: Key.opacity)
            defaults.set(appearance.blur, forKey: Key.blur)
        }
    }

    /// The app sets its windows to the mode here.
    @ObservationIgnored var onMode: ((AppearanceMode) -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored public let themes: ThemeStore

    /// `themes`: the app's own themes, or none of the user's when other defaults are given (tests).
    public init(defaults: UserDefaults = .standard, themes: ThemeStore? = nil) {
        self.defaults = defaults
        self.themes = themes ?? (defaults === UserDefaults.standard ? .shared : ThemeStore(folder: nil))
        let opacity = Self.number(defaults, Key.opacity)
        let blur = Self.number(defaults, Key.blur)
        appearance = WindowAppearance(
            opacity: opacity ?? WindowAppearance.standard.opacity,
            blur: blur ?? WindowAppearance.standard.blur
        )
        lightID = defaults.string(forKey: Key.lightStyle) ?? AppStyle.standardLight.id
        darkID = defaults.string(forKey: Key.darkStyle) ?? AppStyle.standardDark.id
        mode = defaults.string(forKey: Key.mode).flatMap(AppearanceMode.init) ?? .auto
    }

    /// The style with this id, when it is there and of this kind.
    private func usable(_ id: String?, dark: Bool) -> AppStyle? {
        themes.style(id).flatMap { $0.isDark == dark ? $0 : nil }
    }

    /// The style for a window: the connection's own choice, else the default.
    public func style(for look: ConnectionLook?, dark: Bool) -> AppStyle {
        usable(dark ? look?.darkStyle : look?.lightStyle, dark: dark) ?? (dark ? darkStyle : lightStyle)
    }

    /// The mode a look asks for by itself; `nil` follows the app.
    public static func mode(of look: ConnectionLook?) -> AppearanceMode? {
        switch look?.mode {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    /// Whether a window with this look is dark now.
    public static func isDark(_ look: ConnectionLook?) -> Bool {
        switch mode(of: look) {
        case .light: false
        case .dark: true
        default: isDark
        }
    }

    /// Whether windows are dark now.
    public static var isDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// A theme that was picked in the menu is shown at once: a dark one also while macOS is light.
    public func show(_ style: AppStyle) {
        if style.isDark != Self.isDark || mode != .auto { mode = style.isDark ? .dark : .light }
    }

    /// Opacity and blur for a window: the connection's own values, else the defaults.
    public func windowAppearance(for look: ConnectionLook?) -> WindowAppearance {
        WindowAppearance(
            opacity: look?.opacity ?? appearance.opacity,
            blur: look?.blur ?? appearance.blur
        )
    }

    /// The saved number, or `nil` when nothing usable is saved.
    ///
    /// `object(forKey:)` tells a saved 0 apart from "never saved". A value given
    /// on the command line (`-appearance.window.opacity 0.8`) arrives as text.
    private static func number(_ defaults: UserDefaults, _ key: String) -> Double? {
        switch defaults.object(forKey: key) {
        case let number as NSNumber: number.doubleValue
        case let text as String: Double(text.trimmingCharacters(in: .whitespaces))
        default: nil
        }
    }

    public func resetToStandard() {
        appearance = .standard
        lightStyle = AppStyle.standardLight
        darkStyle = AppStyle.standardDark
        mode = .auto
    }
}
