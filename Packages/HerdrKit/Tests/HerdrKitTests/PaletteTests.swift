import XCTest
@testable import HerdrKit

/// Every colour the app writes or draws with, on every background it really sits on, in both
/// themes. A new view that puts a colour somewhere new adds its pair here, with where it is.
///
/// Not covered: Liquid Glass over content, whose colour depends on what's behind it (toasts, bottom bars, tab
/// chips) and which is judged from screenshots; terminal text, which programs colour themselves;
/// and anything disabled.
final class PaletteTests: XCTestCase {
    /// 4.5:1 for text; 3:1 for icons and marks that say something.
    private enum Kind: Double { case text = 4.5, mark = 3 }

    private struct Pair {
        var color: String
        /// Bottom to top: a token, "#rrggbb", or either with "@opacity".
        var on: [String]
        var kind: Kind = .text
        var used: String
        init(_ color: String, on: [String], _ kind: Kind = .text, used: String) {
            self.color = color; self.on = on; self.kind = kind; self.used = used
        }
    }

    /// iOS's own row colour in a Form inside a sheet.
    private static func form(dark: Bool) -> String { dark ? "#2c2c2e" : "#ffffff" }

    /// iOS's own background of a Form in a sheet that sets none (the notifier's setup).
    private static func sheet(dark: Bool) -> String { dark ? "#1c1c1e" : "#f2f2f7" }

    /// Glass over a plain background, as measured in pictures: the worst found (ReadableTests looks again).
    private static func glass(dark: Bool) -> String { dark ? "#35383d" : "#fbfbfa" }

    private static func pairs(dark: Bool) -> [Pair] {
        let form = form(dark: dark), sheet = sheet(dark: dark), glass = glass(dark: dark)
        let selectedRow = ["background", "selected"], pressedRow = ["background", "hover"]
        let bubble = ["canvas", "accent@0.16"], question = ["canvas", "blocked@0.12"]
        let ask = ["canvas", "accent@0.1"], onPicture = ["#ffffff", "#000000@0.62"]     // a white picture is the worst
        let faded = ["canvas", "accent@0.2"]
        return [
            // Plain text
            Pair("foreground", on: ["canvas"], used: "titles, Chat, the current page dot"),
            Pair("foreground", on: ["background"], used: "names in cards (Home, New agent, connect form)"),
            Pair("foreground", on: selectedRow, used: "Home: the selected row on iPad"),
            Pair("foreground", on: pressedRow, used: "Home: a pressed row"),
            Pair("foreground", on: ["raised"], used: "question card: an option; Chat: a message from an agent; review: what became of an answer, a comment (on glass, about this grey)"),
            Pair("foreground", on: [form], used: "Settings rows"),
            Pair("foreground", on: bubble, used: "Chat: your message"),
            Pair("foreground", on: question, used: "question card: the question"),
            Pair("foreground", on: ask, used: "review: what the agent asks"),
            Pair("muted", on: ["canvas"], used: "onboarding, Chat steps, review: who and when"),
            Pair("muted", on: ["background"], used: "idle names, field labels, code, table cells"),
            Pair("muted", on: selectedRow, used: "Home: an idle agent's name in the selected row on iPad"),
            Pair("muted", on: pressedRow, used: "Home: an idle agent's name in a pressed row"),
            Pair("muted", on: ["raised"], used: "question card: an option's detail; Chat: a note or command, who a message is from"),
            Pair("muted", on: ["raised"], used: "review: whether the agent was told, whose comment it is, why you can't answer (on glass, about this grey)"),
            Pair("foreground", on: faded, used: "review: 'Saving…'"),
            Pair("muted", on: [form], used: "Settings: values"),
            Pair("muted", on: ask, used: "review: where to answer"),
            Pair("muted", on: ["chrome"], used: "'All reviews' in the iPad sidebar when none waits"),
            Pair("muted", on: [glass], used: "placeholders on glass: messages in Chat and the terminal, a review comment"),
            Pair("muted", on: question, used: "question card: why there are no buttons"),
            Pair("dim", on: ["canvas"], used: "section titles, 'Worked for', hints, Settings: headers and footers; an empty space; New agent: the folder's placeholder"),
            Pair("dim", on: [sheet], used: "notifier setup: headers and footers"),
            Pair("dim", on: ["chrome"], used: "section titles in the iPad sidebar"),
            Pair("dim", on: ["background"], used: "paths, times, addresses, placeholders in cards"),
            Pair("dim", on: selectedRow, used: "Home: a space's path in the selected row on iPad"),
            Pair("dim", on: pressedRow, used: "Home: a path in a pressed row"),
            Pair("dim", on: ["raised"], used: "question card: an option's number; list markers in an agent's message"),
            Pair("dim", on: [form], used: "Settings: addresses, explanations, placeholders"),
            Pair("dim", on: question, used: "question card: 'End' under a scrolled part"),
            Pair("terminal_foreground", on: ["background"], used: "space: preview of a terminal"),
            // Accent
            Pair("accent", on: ["canvas"], used: "Chat: links"),
            Pair("accent", on: ["chrome"], used: "'All reviews' in the iPad sidebar"),
            Pair("accent", on: ask, used: "review: 'The agent asks'"),
            Pair("#ffffff", on: onPicture, used: "review: 'Before', 'After', a caption and the buttons on a picture"),
            Pair("accent", on: ["background"], used: "review: 'Try again' in a note; links in a table; checkmarks in New agent"),
            Pair("accent", on: [form], used: "Settings: buttons"),
            Pair("accent", on: ["raised"], used: "Chat: a link in an agent's message; review: 'Copy', 'Show all' and the sign of an answer (on glass, about this grey)"),
            Pair("accent", on: bubble, used: "Chat: a link in your message"),
            Pair("accent", on: [glass], used: "'Forget host key' in the connect form and after a failed connection"),
            Pair("accent", on: question, used: "question card: 'Open Terminal'"),
            Pair("accent_foreground", on: ["accent"], used: "main buttons, 'New agent' +, Send, a latched key; review: 'Approve', 'Tell the agent'"),
            Pair("#ffffff", on: [Palette.light["accent"]!], used: "Settings: 'Connect' when a machine is swiped"),
            Pair("#ffffff", on: [Palette.light["blocked"]!], used: "Settings: 'Remove' when a machine is swiped"),
            // Status
            Pair("blocked", on: ["background", "blocked@0.15"], used: "the 'Needs you' pill"),
            Pair("blocked", on: ["background"], used: "a failed tool's output, a failed mod"),
            Pair("blocked", on: ["chrome"], used: "'Needs you' above the agents in the iPad sidebar"),
            Pair("blocked", on: ["canvas"], used: "'Needs you' above the agents; errors in the connect form and New agent; the failure icon"),
            Pair("blocked", on: [form], used: "Settings: 'Disconnect', 'Forget host key', 'Remove'; a failed update, an address that showed another host key"),
            Pair("blocked", on: question, used: "question card: notes and 'More below'"),
            Pair("working", on: ["canvas"], used: "Chat: '1:36 working'"),
            Pair("working", on: ["raised"], .mark, used: "review: a picture that loads"),
            Pair("working", on: ["background"], .mark, used: "spinner"),
            Pair("working", on: selectedRow, .mark, used: "spinner in the selected row on iPad"),
            Pair("done", on: [form], used: "Settings: 'Allowed', 'Running'"),
            Pair("done", on: ["background"], .mark, used: "Done dot"),
            Pair("done", on: selectedRow, .mark, used: "Done dot in the selected row on iPad"),
            Pair("idle", on: ["background"], .mark, used: "Idle ring; a connecting step not begun"),
            Pair("idle", on: selectedRow, .mark, used: "Idle ring in the selected row on iPad"),
            Pair("idle", on: ["canvas"], .mark, used: "page dots of a space"),
            Pair("ansi2", on: [form], .mark, used: "Settings: the connected dot"),
            Pair("ansi2", on: ["background"], .mark, used: "connecting: a finished step"),
        ] + Palette.badges.keys.sorted().map { Pair("#ffffff", on: [Palette.badges[$0]!], used: "a space's letter on its \($0) badge") }
          + Palette.badges.keys.sorted().map { Pair(Palette.badges[$0]!, on: ["background"], .mark, used: "a space's \($0) badge") }
    }

    private func color(_ s: String, dark: Bool) throws -> PlainColor {
        let parts = s.split(separator: "@").map(String.init)
        let hex = parts[0].hasPrefix("#") ? parts[0] : try XCTUnwrap((dark ? Palette.dark : Palette.light)[parts[0]], "no token \(parts[0])")
        return try XCTUnwrap(PlainColor(hex: hex, alpha: parts.count > 1 ? Double(parts[1]) : nil), s)
    }

    func testEverythingCanBeRead() throws {
        for dark in [true, false] {
            for p in Self.pairs(dark: dark) {
                var under = try color(p.on[0], dark: dark)
                for layer in p.on.dropFirst() { under = try color(layer, dark: dark).over(under) }
                let ratio = try color(p.color, dark: dark).contrast(on: under)
                XCTAssertGreaterThanOrEqual(ratio, p.kind.rawValue,
                                            "\(dark ? "dark" : "light"): \(p.color) on \(p.on.joined(separator: " + ")) is \(String(format: "%.2f", ratio)):1 (\(p.used))")
            }
        }
    }

    /// The three greys stay three steps, so what matters most still stands out.
    func testTheGreysStayApart() throws {
        for dark in [true, false] {
            let bg = try color("background", dark: dark)
            let steps = try ["foreground", "muted", "dim"].map { try color($0, dark: dark).contrast(on: bg) }
            XCTAssertGreaterThan(steps[0], steps[1] * 1.15)
            XCTAssertGreaterThan(steps[1], steps[2] * 1.15)
        }
    }

    func testTheSums() throws {
        let black = try XCTUnwrap(PlainColor(hex: "#000000")), white = try XCTUnwrap(PlainColor(hex: "#ffffff"))
        XCTAssertEqual(white.contrast(on: black), 21, accuracy: 0.01)
        XCTAssertEqual(white.contrast(on: white), 1, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(PlainColor(hex: "#767676")).contrast(on: white), 4.54, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(PlainColor(hex: "#ffffff80")).over(black).red, 0.5, accuracy: 0.01)
        XCTAssertNil(PlainColor(hex: "ffffff"))
        XCTAssertNil(PlainColor(hex: "#fff"))
    }

    /// Mods look colours up by name.
    func testBothThemesHaveTheSameNames() {
        XCTAssertEqual(Set(Palette.dark.keys), Set(Palette.light.keys))
        XCTAssertEqual(Set(Palette.badgeOrder), Set(Palette.badges.keys))
    }
}
