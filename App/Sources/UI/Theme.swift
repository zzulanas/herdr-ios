import SwiftUI
import UIKit
import HerdrKit

// CONTRACT (owned by the UI builder): fill in from docs/SPEC.md §6.
enum HerdrTheme {
    /// Token name -> "#rrggbb[aa]" for dark (Graphite) or light (Paper);
    /// includes ansi0..ansi15, working/blocked/done/idle, background, foreground, ...
    /// The mod host passes this to mods' theme().
    static func tokens(dark: Bool) -> [String: String] { dark ? graphite : paper }

    // The values are in HerdrKit, where PaletteTests can check them.
    static var graphite: [String: String] { Palette.dark }
    static var paper: [String: String] { Palette.light }
    static var badgeColors: [String: String] { Palette.badges }
    static var badgeOrder: [String] { Palette.badgeOrder }
}

// MARK: Hex parsing

extension UIColor {
    /// "#rgb", "#rrggbb" or "#rrggbbaa". Bad input gives clear.
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else {
            self.init(white: 0, alpha: 0); return
        }
        let has8 = s.count == 8
        let r = CGFloat((v >> (has8 ? 24 : 16)) & 0xff) / 255
        let g = CGFloat((v >> (has8 ? 16 : 8)) & 0xff) / 255
        let b = CGFloat((v >> (has8 ? 8 : 0)) & 0xff) / 255
        let a = has8 ? CGFloat(v & 0xff) / 255 : 1
        self.init(red: r, green: g, blue: b, alpha: a)
    }

    /// A color that follows the trait collection: Graphite in dark, Paper in light.
    static func herdr(_ token: String) -> UIColor {
        let dark = UIColor(hex: HerdrTheme.graphite[token] ?? "#ff00ff")
        let light = UIColor(hex: HerdrTheme.paper[token] ?? "#ff00ff")
        return UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }
}

extension Color {
    init(hex: String) { self.init(uiColor: UIColor(hex: hex)) }
}

// MARK: Semantic colors (dynamic; no environment plumbing needed)

/// Herdr design tokens as SwiftUI colors. They resolve per color scheme.
/// Text in a color, or on a background, that PaletteTests doesn't list yet: add the pair there.
enum HC {
    static let background = Color(uiColor: .herdr("background"))
    static let canvas = Color(uiColor: .herdr("canvas"))
    static let chrome = Color(uiColor: .herdr("chrome"))
    static let popover = Color(uiColor: .herdr("popover"))
    static let raised = Color(uiColor: .herdr("raised"))
    static let hover = Color(uiColor: .herdr("hover"))
    static let selected = Color(uiColor: .herdr("selected"))
    static let border = Color(uiColor: .herdr("border"))
    static let input = Color(uiColor: .herdr("input"))
    static let fg = Color(uiColor: .herdr("foreground"))
    static let muted = Color(uiColor: .herdr("muted"))
    static let dim = Color(uiColor: .herdr("dim"))
    static let ring = Color(uiColor: .herdr("ring"))
    static let accent = Color(uiColor: .herdr("accent"))
    /// Under text the system writes in white (swipe actions), in both themes.
    static let accentUnderWhite = Color(hex: Palette.light["accent"]!)
    static let blockedUnderWhite = Color(hex: Palette.light["blocked"]!)
    static let accentFg = Color(uiColor: .herdr("accent_foreground"))
    static let working = Color(uiColor: .herdr("working"))
    static let blocked = Color(uiColor: .herdr("blocked"))
    static let done = Color(uiColor: .herdr("done"))
    static let idle = Color(uiColor: .herdr("idle"))
    static let solid = Color(uiColor: .herdr("solid"))
    static let solidFg = Color(uiColor: .herdr("solid_foreground"))
    static let connected = Color(uiColor: .herdr("ansi2"))

    static func status(_ a: Attention) -> Color {
        switch a {
        case .working: working
        case .blocked: blocked
        case .done: done
        case .idle, .none: idle
        }
    }

    static func badge(_ key: String?) -> Color {
        Color(hex: HerdrTheme.badgeColors[key ?? "ansi6"] ?? "#22a99a")
    }
}

// MARK: Fonts

enum HF {
    /// PostScript names verified with CTFontManagerCreateFontDescriptorsFromURL.
    static let uiName = "Geist-Regular"
    static let monoName = "JetBrainsMono-Regular"
    static let monoBold = "JetBrainsMono-Regular_Bold"
    static let monoItalic = "JetBrainsMono-Italic"
    static let monoBoldItalic = "JetBrainsMono-Italic_Bold-Italic"

    /// Geist UI text, scaled with Dynamic Type relative to `style`.
    /// Geist ships as static faces (no variable axis), so a weight picks its
    /// face by name; `.weight()` on a custom font would silently stay Regular.
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular, italic: Bool = false, relativeTo style: Font.TextStyle = .body) -> Font {
        Font.custom(uiFace(weight, italic: italic), size: size, relativeTo: style)
    }

    static func uiFace(_ weight: Font.Weight, italic: Bool = false) -> String {
        if italic { return weight == .regular || weight == .light || weight == .thin || weight == .ultraLight ? "Geist-Italic" : "Geist-SemiBoldItalic" }
        switch weight {
        case .medium: return "Geist-Medium"
        case .semibold: return "Geist-SemiBold"
        case .bold, .heavy, .black: return "Geist-Bold"
        default: return uiName
        }
    }
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        Font.custom(monoName, size: size).weight(weight)
    }

    static func terminalFonts(size: CGFloat) -> (normal: UIFont, bold: UIFont, italic: UIFont, boldItalic: UIFont) {
        let normal = UIFont(name: monoName, size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
        let bold = UIFont(name: monoBold, size: size) ?? .monospacedSystemFont(ofSize: size, weight: .bold)
        let italic = UIFont(name: monoItalic, size: size) ?? normal
        let boldItalic = UIFont(name: monoBoldItalic, size: size) ?? bold
        return (normal, bold, italic, boldItalic)
    }
}

// MARK: Metrics (SPEC §6)

enum HM {
    static let rowHeight: CGFloat = 44          // touch-friendly version of the 30pt desktop row
    static let rowRadius: CGFloat = 10
    static let cardRadius: CGFloat = 14
    static let chipRadius: CGFloat = 9
    static let hairline: CGFloat = 1 / UIScreen.main.scale
}

// MARK: Small shared styles

extension View {
    /// The main button. The system writes on it in white, which can't be read on Graphite's pale accent.
    func herdrProminent() -> some View {
        buttonStyle(ProminentButton())
    }

    /// For the label of a small glass button: with the button's own padding it's 44 pt to touch.
    func touchLabel() -> some View { frame(minWidth: 24, minHeight: 30) }

    /// Herdr card: background fill, hairline border, radius 10-ish. Content surface (no glass).
    func herdrCard(radius: CGFloat = HM.cardRadius, focused: Bool = false) -> some View {
        self
            .background(HC.background, in: .rect(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(focused ? HC.accent : HC.border, lineWidth: 1))
    }

    /// Section header: 11.5 medium dim, sentence case.
    func herdrSectionHeader() -> some View {
        self.font(HF.ui(12.5, .medium, relativeTo: .footnote)).foregroundStyle(HC.dim)
    }
}

extension Text {
    /// What an empty field shows: iOS's own grey for that can't be read. Glass is paler than a card
    /// in Graphite, so it takes the stronger grey.
    static func placeholder(_ s: String, onGlass: Bool = false) -> Text {
        Text(s).foregroundStyle(onGlass ? HC.muted : HC.dim)
    }

    /// A Form's section header or footer, which iOS writes in a grey too pale on Paper.
    static func formNote(_ s: String) -> Text { Text(s).foregroundStyle(HC.dim) }

    /// The label of a destructive button: iOS's own red is too pale on Paper, and in a Form on Graphite.
    static func destructive(_ s: String) -> Text { Text(s).foregroundStyle(HC.blocked) }
}

/// Like `.plain`, but a disabled label keeps its colours: `.plain` draws it at about half, which can't
/// be read. For buttons that say something while disabled ("Saving…"), or that show it their own way.
struct UnfadedButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Colours the label itself: set around the button, the system style may put its white over it.
private struct ProminentButton: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) { Colored(content: configuration.label) }
            .buttonStyle(.glassProminent)
    }

    private struct Colored<Content: View>: View {
        var content: Content
        @Environment(\.isEnabled) private var enabled
        var body: some View { content.foregroundStyle(enabled ? HC.accentFg : HC.muted) }
    }
}

/// Short relative time like the agents list: "<1m", "5m", "2h", "3d".
func herdrSince(_ date: Date?, now: Date = .now) -> String? {
    guard let date else { return nil }
    let s = max(0, now.timeIntervalSince(date))
    if s < 60 { return "<1m" }
    if s < 3600 { return "\(Int(s / 60))m" }
    if s < 86400 { return "\(Int(s / 3600))h" }
    return "\(Int(s / 86400))d"
}
