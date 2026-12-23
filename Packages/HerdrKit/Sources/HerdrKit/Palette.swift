import Foundation

/// The app's colours as plain values, so a unit test can check that they're readable
/// (PaletteTests). The app reads them through `HerdrTheme` and `HC`; mods get them from theme().
public enum Palette {
    // MARK: Palettes (SPEC §6, resolved with settings.rs rules)

    private static let graphiteAnsi = ["#45484f", "#dc8c95", "#a6bd91", "#d8be87", "#96b2d7", "#b5a2ce", "#8cbdc3", "#d2d4d9",
                                       "#818793", "#f0a5ad", "#bad5a2", "#ead2a1", "#b0cbef", "#cbb7e6", "#a4d5db", "#f0f0f2"]
    private static let paperAnsi = ["#25272c", "#c62a2a", "#1a7f37", "#8f5d00", "#1f62d0", "#7a45c8", "#0f6f74", "#5f6068",
                                    "#7b7e87", "#d1242f", "#1f883d", "#9a6700", "#0969da", "#8250df", "#1b7c83", "#111214"]

    public static let dark: [String: String] = {
        var t: [String: String] = [
            "background": "#17191d", "surface": "#17191d", "canvas": "#131518", "chrome": "#101114",
            "popover": "#25272b", "raised": "#2c2e31", "hover": "#ffffff0e", "selected": "#ffffff17",
            "border": "#ffffff18", "input": "#ffffff24", "foreground": "#eeeeef", "muted": "#a6a7a8",
            "dim": "#949598", "ring": "#aeaeb0", "terminal_foreground": "#d2d4d9", "cursor": "#d2d4d9",
            "selection": "#394454", "accent": "#96b2d7", "accent_foreground": "#17191d",
            "working": "#e5c07b", "blocked": "#f0705f", "done": "#76a8ff", "idle": "#77787b", "unknown": "#77787b",
            "solid": "#eeeeef", "solid_foreground": "#111215",
        ]
        for (i, c) in graphiteAnsi.enumerated() { t["ansi\(i)"] = c }
        return t
    }()

    public static let light: [String: String] = {
        var t: [String: String] = [
            "background": "#ffffff", "surface": "#ffffff", "canvas": "#fafaf9", "chrome": "#f1f1ee",
            "popover": "#ffffff", "raised": "#f6f6f6", "hover": "#0000000c", "selected": "#00000012",
            "border": "#00000017", "input": "#00000026", "foreground": "#1b1b1e", "muted": "#585859",
            "dim": "#666668", "ring": "#5f5f62", "terminal_foreground": "#25272c", "cursor": "#25272c",
            "selection": "#cfdcf5", "accent": "#1e5ec8", "accent_foreground": "#ffffff",
            "working": "#9a6700", "blocked": "#ba3829", "done": "#2f6fe4", "idle": "#87878a", "unknown": "#87878a",
            "solid": "#1b1b1e", "solid_foreground": "#ffffff",
        ]
        for (i, c) in paperAnsi.enumerated() { t["ansi\(i)"] = c }
        return t
    }()

    /// Space badge palette (spaces/main.js:37, darkened so the white letter reads): fixed, theme-independent.
    public static let badges: [String: String] = [
        "ansi6": "#1a8377", "ansi3": "#c1551f", "ansi4": "#306feb",
        "ansi5": "#715ef4", "ansi2": "#308551", "ansi1": "#cf3c80",
    ]
    public static let badgeOrder = ["ansi6", "ansi3", "ansi4", "ansi5", "ansi2", "ansi1"]
}

/// A colour as numbers, to compute how well it reads.
public struct PlainColor: Equatable, Sendable {
    public var red, green, blue, alpha: Double

    /// "#rrggbb" or "#rrggbbaa".
    public init?(hex: String, alpha: Double? = nil) {
        let digits = hex.dropFirst()
        guard hex.hasPrefix("#"), digits.count == 6 || digits.count == 8, let v = UInt32(digits, radix: 16) else { return nil }
        let rgba = digits.count == 8 ? v : v << 8 | 0xff
        func part(_ shift: UInt32) -> Double { Double(rgba >> shift & 0xff) / 255 }
        red = part(24); green = part(16); blue = part(8)
        self.alpha = alpha ?? part(0)
    }

    /// What you see when this lies on `under`, which is opaque.
    public func over(_ under: PlainColor) -> PlainColor {
        func mix(_ a: Double, _ b: Double) -> Double { a * alpha + b * (1 - alpha) }
        var out = self
        out.red = mix(red, under.red); out.green = mix(green, under.green); out.blue = mix(blue, under.blue); out.alpha = 1
        return out
    }

    /// WCAG 2 contrast with `background`, 1 to 21.
    public func contrast(on background: PlainColor) -> Double {
        let a = over(background).luminance, b = background.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}
