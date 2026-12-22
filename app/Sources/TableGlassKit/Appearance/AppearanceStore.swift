import Foundation
import Observation

/// Holds the window appearance and remembers it between launches.
@MainActor
@Observable
public final class AppearanceStore {
    private enum Key {
        static let opacity = "appearance.window.opacity"
        static let blur = "appearance.window.blur"
        static let lightStyle = "appearance.style.light"
        static let darkStyle = "appearance.style.dark"
    }

    /// The style of windows that have no style of their own, in light appearance.
    public var lightStyle: AppStyle {
        didSet {
            guard lightStyle != oldValue else { return }
            defaults.set(lightStyle.id, forKey: Key.lightStyle)
        }
    }

    /// The same, in dark appearance.
    public var darkStyle: AppStyle {
        didSet {
            guard darkStyle != oldValue else { return }
            defaults.set(darkStyle.id, forKey: Key.darkStyle)
        }
    }

    public var appearance: WindowAppearance {
        didSet {
            guard appearance != oldValue else { return }
            defaults.set(appearance.opacity, forKey: Key.opacity)
            defaults.set(appearance.blur, forKey: Key.blur)
        }
    }

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let opacity = Self.number(defaults, Key.opacity)
        let blur = Self.number(defaults, Key.blur)
        appearance = WindowAppearance(
            opacity: opacity ?? WindowAppearance.standard.opacity,
            blur: blur ?? WindowAppearance.standard.blur
        )
        let light = AppStyle.named(defaults.string(forKey: Key.lightStyle))
        let dark = AppStyle.named(defaults.string(forKey: Key.darkStyle))
        lightStyle = light.flatMap { $0.isDark ? nil : $0 } ?? AppStyle.standardLight
        darkStyle = dark.flatMap { $0.isDark ? $0 : nil } ?? AppStyle.standardDark
    }

    /// The style for a window: the connection's own choice, else the default.
    public func style(for look: ConnectionLook?, dark: Bool) -> AppStyle {
        let own = AppStyle.named(dark ? look?.darkStyle : look?.lightStyle)
        if let own, own.isDark == dark {
            return own
        }
        return dark ? darkStyle : lightStyle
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
    }
}
