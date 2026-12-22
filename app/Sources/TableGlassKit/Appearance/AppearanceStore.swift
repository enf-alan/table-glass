import Foundation
import Observation

/// Holds the window appearance and remembers it between launches.
@MainActor
@Observable
public final class AppearanceStore {
    private enum Key {
        static let opacity = "appearance.window.opacity"
        static let blur = "appearance.window.blur"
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
    }
}
