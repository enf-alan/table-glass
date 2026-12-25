import AppKit
import SwiftUI

/// A colour written as six hex digits, for example "282A36", or as eight when it is see-through: "282A3680".
public struct HexColor: Equatable, Sendable, Codable {
    public let hex: String

    public init(_ hex: String) {
        self.hex = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")).uppercased()
    }

    /// Red, green and blue, each 0 to 1. Black when the text is not a colour.
    public var components: (red: Double, green: Double, blue: Double) {
        guard isValid, let value = UInt32(hex.prefix(6), radix: 16) else { return (0, 0, 0) }
        return (
            Double((value >> 16) & 0xFF) / 255,
            Double((value >> 8) & 0xFF) / 255,
            Double(value & 0xFF) / 255
        )
    }

    public var isValid: Bool { (hex.count == 6 || hex.count == 8) && hex.allSatisfy(\.isHexDigit) }

    /// 0 is invisible, 1 is solid.
    public var alpha: Double {
        guard isValid, hex.count == 8, let value = UInt8(hex.suffix(2), radix: 16) else { return 1 }
        return Double(value) / 255
    }

    /// The same colour, see-through.
    public func alpha(_ alpha: Double) -> HexColor {
        HexColor(String(hex.prefix(6)) + String(format: "%02X", Int((min(max(alpha, 0), 1) * 255).rounded())))
    }

    public var nsColor: NSColor {
        let c = components
        return NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: alpha)
    }

    public var color: Color { Color(nsColor: nsColor) }

    /// How bright the colour looks, 0 (black) to 1 (white), by the WCAG formula.
    public var luminance: Double {
        func channel(_ value: Double) -> Double {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let c = components
        return 0.2126 * channel(c.red) + 0.7152 * channel(c.green) + 0.0722 * channel(c.blue)
    }

    /// WCAG contrast ratio between two colours, 1 (same) to 21 (black on white).
    public func contrast(with other: HexColor) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    public init(_ color: NSColor) {
        let rgb = color.usingColorSpace(.sRGB) ?? .black
        func byte(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        let solid = String(format: "%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
        hex = byte(rgb.alphaComponent) == 255 ? solid : solid + String(format: "%02X", byte(rgb.alphaComponent))
    }
}

/// A named set of colours for the app's windows, grid and editor.
public struct AppStyle: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public let isDark: Bool

    /// Window and content background.
    public var background: HexColor
    /// Main text.
    public var foreground: HexColor
    /// Less important text: second lines, placeholders, comments in SQL.
    public let muted: HexColor
    /// Selected row or text background.
    public let selection: HexColor
    /// Links, focus, the selected tab.
    public var accent: HexColor

    // SQL editor and grid value colours.
    public let keyword: HexColor
    public let string: HexColor
    public let number: HexColor
    public let function: HexColor
    public let error: HexColor

    /// The colours that differ from what follows from the ones above.
    public var colors: [ThemeColor: HexColor] = [:]

    /// Second-line text on see-through surfaces. The `muted` colour is made for the
    /// style's solid background and gets lost over glass, so this one is the main
    /// text colour at lower strength, which keeps its contrast whatever is behind.
    public var secondary: Color { foreground.color.opacity(0.68) }

    public static let light: [AppStyle] = [solarizedLight, githubLight, atomOneLight, latte, roseDawn]
    public static let dark: [AppStyle] = [dracula, atomOneDark, nord, tokyoNight, nightOwl]
    public static let all: [AppStyle] = light + dark
    /// The plain look of macOS, without colours of its own.
    public static let system: [AppStyle] = [systemLight, systemDark]

    /// The styles a new install uses.
    public static let standardLight = githubLight
    public static let standardDark = tokyoNight

    public static func named(_ id: String?) -> AppStyle? {
        guard let id else { return nil }
        return (all + system).first { $0.id == id }
    }

    public static let systemLight = AppStyle(
        id: "system-light", name: "Light", isDark: false,
        background: HexColor("FFFFFF"), foreground: HexColor("1D1D1F"), muted: HexColor("6E6E73"),
        selection: HexColor("B3D7FF"), accent: HexColor("007AFF"),
        keyword: HexColor("9B2393"), string: HexColor("C41A16"), number: HexColor("1C00CF"),
        function: HexColor("326D74"), error: HexColor("D70015")
    )
    public static let systemDark = AppStyle(
        id: "system-dark", name: "Dark", isDark: true,
        background: HexColor("1E1E1E"), foreground: HexColor("F5F5F7"), muted: HexColor("98989D"),
        selection: HexColor("3F638B"), accent: HexColor("0A84FF"),
        keyword: HexColor("FC5FA3"), string: HexColor("FC6A5D"), number: HexColor("D0BF69"),
        function: HexColor("67B7A4"), error: HexColor("FF453A")
    )

    public static let solarizedLight = AppStyle(
        id: "solarized-light", name: "Solarized", isDark: false,
        background: HexColor("FDF6E3"), foreground: HexColor("586E75"), muted: HexColor("93A1A1"),
        selection: HexColor("EEE8D5"), accent: HexColor("268BD2"),
        keyword: HexColor("859900"), string: HexColor("2AA198"), number: HexColor("D33682"),
        function: HexColor("268BD2"), error: HexColor("DC322F")
    )
    public static let githubLight = AppStyle(
        id: "github-light", name: "GitHub", isDark: false,
        background: HexColor("FFFFFF"), foreground: HexColor("1F2328"), muted: HexColor("6E7781"),
        selection: HexColor("DDF4FF"), accent: HexColor("0969DA"),
        keyword: HexColor("CF222E"), string: HexColor("0A3069"), number: HexColor("0550AE"),
        function: HexColor("8250DF"), error: HexColor("CF222E")
    )
    public static let atomOneLight = AppStyle(
        id: "atom-one-light", name: "Atom One", isDark: false,
        background: HexColor("FAFAFA"), foreground: HexColor("383A42"), muted: HexColor("A0A1A7"),
        selection: HexColor("E5E5E6"), accent: HexColor("4078F2"),
        keyword: HexColor("A626A4"), string: HexColor("50A14F"), number: HexColor("986801"),
        function: HexColor("4078F2"), error: HexColor("E45649")
    )
    public static let latte = AppStyle(
        id: "latte", name: "Latte", isDark: false,
        background: HexColor("EFF1F5"), foreground: HexColor("4C4F69"), muted: HexColor("8C8FA1"),
        selection: HexColor("CCD0DA"), accent: HexColor("1E66F5"),
        keyword: HexColor("8839EF"), string: HexColor("40A02B"), number: HexColor("FE640B"),
        function: HexColor("1E66F5"), error: HexColor("D20F39")
    )
    public static let roseDawn = AppStyle(
        id: "rose-dawn", name: "Rosé Dawn", isDark: false,
        background: HexColor("FAF4ED"), foreground: HexColor("575279"), muted: HexColor("9893A5"),
        selection: HexColor("DFDAD9"), accent: HexColor("286983"),
        keyword: HexColor("286983"), string: HexColor("EA9D34"), number: HexColor("D7827E"),
        function: HexColor("907AA9"), error: HexColor("B4637A")
    )
    public static let dracula = AppStyle(
        id: "dracula", name: "Dracula", isDark: true,
        background: HexColor("282A36"), foreground: HexColor("F8F8F2"), muted: HexColor("6272A4"),
        selection: HexColor("44475A"), accent: HexColor("BD93F9"),
        keyword: HexColor("FF79C6"), string: HexColor("F1FA8C"), number: HexColor("BD93F9"),
        function: HexColor("50FA7B"), error: HexColor("FF5555")
    )
    public static let atomOneDark = AppStyle(
        id: "atom-one-dark", name: "Atom One", isDark: true,
        background: HexColor("282C34"), foreground: HexColor("ABB2BF"), muted: HexColor("5C6370"),
        selection: HexColor("3E4451"), accent: HexColor("61AFEF"),
        keyword: HexColor("C678DD"), string: HexColor("98C379"), number: HexColor("D19A66"),
        function: HexColor("61AFEF"), error: HexColor("E06C75")
    )
    public static let nord = AppStyle(
        id: "nord", name: "Nord", isDark: true,
        background: HexColor("2E3440"), foreground: HexColor("D8DEE9"), muted: HexColor("7B88A1"),
        selection: HexColor("434C5E"), accent: HexColor("88C0D0"),
        keyword: HexColor("81A1C1"), string: HexColor("A3BE8C"), number: HexColor("B48EAD"),
        function: HexColor("88C0D0"), error: HexColor("BF616A")
    )
    public static let tokyoNight = AppStyle(
        id: "tokyo-night", name: "Tokyo Night", isDark: true,
        background: HexColor("1A1B26"), foreground: HexColor("C0CAF5"), muted: HexColor("565F89"),
        selection: HexColor("283457"), accent: HexColor("7AA2F7"),
        keyword: HexColor("BB9AF7"), string: HexColor("9ECE6A"), number: HexColor("FF9E64"),
        function: HexColor("7AA2F7"), error: HexColor("F7768E")
    )
    public static let nightOwl = AppStyle(
        id: "night-owl", name: "Night Owl", isDark: true,
        background: HexColor("011627"), foreground: HexColor("D6DEEB"), muted: HexColor("637777"),
        selection: HexColor("1D3B53"), accent: HexColor("82AAFF"),
        keyword: HexColor("C792EA"), string: HexColor("ECC48D"), number: HexColor("F78C6C"),
        function: HexColor("82AAFF"), error: HexColor("EF5350")
    )
}
