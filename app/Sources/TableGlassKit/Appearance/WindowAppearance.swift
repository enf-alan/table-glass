import Foundation

/// How see-through a window is.
///
/// The two values work like the same settings in the Kaku terminal:
/// `opacity` is how solid the window background is, and `blur` is how much
/// whatever is behind the window is blurred.
public struct WindowAppearance: Equatable, Sendable {
    /// 30% is the most see-through the window can be; below that text is too hard to read.
    public static let opacityRange: ClosedRange<Double> = 0.3...1.0
    public static let blurRange: ClosedRange<Double> = 0...100

    /// The values a new install starts with.
    public static let standard = WindowAppearance(opacity: 0.6, blur: 10)

    /// 0.3 (most see-through) to 1.0 (solid).
    public let opacity: Double
    /// Blur radius, 0 (none) to 100.
    public let blur: Double

    /// Values outside the allowed ranges are moved to the nearest allowed value.
    public init(opacity: Double, blur: Double) {
        self.opacity = Self.clamp(opacity, to: Self.opacityRange, fallback: Self.opacityRange.upperBound)
        self.blur = Self.clamp(blur, to: Self.blurRange, fallback: Self.blurRange.lowerBound)
    }

    /// What to actually draw: a solid window when macOS "Reduce transparency" is on.
    public func resolved(reduceTransparency: Bool) -> WindowAppearance {
        reduceTransparency ? WindowAppearance(opacity: 1, blur: 0) : self
    }

    public var isSolid: Bool { opacity >= 1 }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}
