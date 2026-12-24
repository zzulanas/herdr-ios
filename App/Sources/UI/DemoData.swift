import Foundation
import HerdrKit

extension AppStore {
    /// HERDR_DEMO=1 (DEBUG builds only): fake data for screenshots.
    static var isDemoMode: Bool {
        #if DEBUG
        isDemo
        #else
        false
        #endif
    }
}

#if DEBUG

// Demo content for screenshots before the real store lands.
// Launch with HERDR_DEMO=1 (e.g. SIMCTL_CHILD_HERDR_DEMO=1 xcrun simctl launch ...).

extension AppStore {
    /// HERDR_DEBUG_ON_LEAVE: a push tapped a moment before the app is in front, as iOS delivers it.
    /// With it, `terminal.get` is answered only then, right after the tap.
    func debugLeft() {
        guard !Self.demoLeft, let tap = ProcessInfo.processInfo.environment["HERDR_DEBUG_ON_LEAVE"].flatMap(PendingOpen.init(debug:)) else { return }
        Self.demoLeft = true
        open(tap)
        for c in Self.demoLookups { c.resume() }
        Self.demoLookups = []
    }
    private static var demoLeft = false
    private static var demoLookups: [CheckedContinuation<Void, Never>] = []

    static var isDemo: Bool { ProcessInfo.processInfo.environment["HERDR_DEMO"] == "1" }

    /// HERDR_DEBUG_ON_RETURN, for UI tests of coming back to the app: "demo" makes the
    /// reconnect succeed (with demo data); anything else stands in for tapping a push: its
    /// "herdr" part as JSON, or just the address, as the first notifier sent it.
    func debugReturned() -> Bool {
        guard let what = ProcessInfo.processInfo.environment["HERDR_DEBUG_ON_RETURN"] else { return false }
        if what == "demo" { disconnect(); loadDemo(); return true }
        if let tap = PendingOpen(debug: what) { open(tap) }
        return false
    }

    func loadDemo() {
        let now = Date().timeIntervalSince1970 * 1000
        func rec(_ addr: String, title: String, cwd: String, space: String?, tab: String?, status: String?,
                 app: String? = "claude-code", argv: [String] = ["claude"], parent: String? = nil,
                 cols: Int = 133, rows: Int = 33, turn: Int = 3, agoMin: Double = 2, name: String? = nil) -> TerminalRecord {
            var labels: [String: JSONValue] = [:]
            if let space { labels["herdr.space"] = .string(space) }
            if let tab { labels["herdr.tab"] = .string(tab) }
            var o: [String: JSONValue] = [
                "address": .string(addr), "state": "live", "title": .string(title), "cwd": .string(cwd),
                "argv": .array(argv.map(JSONValue.string)), "labels": .object(labels),
                "foreground": .object(["cwd": .string(cwd), "argv": .array(argv.map(JSONValue.string))]),
                "cols": .number(Double(cols)), "rows": .number(Double(rows)), "turn": .number(Double(turn)),
                "status_ms": .number(now - agoMin * 60_000), "created_ms": .number(now - 3_600_000), "keep": true,
                "pid": .number(Double(2_400_000 + (Int(addr.dropFirst()) ?? 0))),
            ]
            if let status {
                o["status"] = .object(["state": .string(status), "app": app.map(JSONValue.string) ?? .null,
                                       "msg": .string(status == "blocked" ? "approve Bash: \(DemoData.firstCommand.0)" : "")])
            }
            if let parent { o["parent"] = .string(parent) }
            if let name { o["name"] = .string(name) }
            return TerminalRecord(raw: .object(o))
        }
        let h = "/home/dev/projects"
        let qd = "sp0e8740efde1fda7f685c0830eccaf96", hi = "sp949e2b1c0f3a4d7e8b6c5a4f3e2d1c0b", df = "sp3c1d9a7e5b2f4c6d8e0a1b3c5d7e9f1a", hm = "sp7a5b3c1d9e8f7a6b5c4d3e2f1a0b9c8d"
        var records = [
            rec("t14", title: "✻ Global time slider for analytics dashboard", cwd: "\(h)/webapp", space: qd, tab: "tbe1c617622ecfb9c2bc24abdb3c5c02e3", status: "working", agoMin: 1),
            rec("t21", title: "Explore chart components", cwd: "\(h)/webapp", space: qd, tab: "tbe1c617622ecfb9c2bc24abdb3c5c02e3", status: "working", parent: "t14", agoMin: 0.5, name: "Explore"),
            rec("t15", title: "Migrate auth to OAuth device flow", cwd: "\(h)/herdr-ios", space: hi, tab: "tb11aa22bb33cc44dd55ee66ff77889900", status: "blocked", agoMin: 4),
            rec("t16", title: "Fix flaky e2e tests in CI", cwd: "\(h)/webapp", space: qd, tab: "tb2b3c4d5e6f708192a3b4c5d6e7f80910", status: "done", app: "codex", argv: ["codex"], agoMin: 12),
            rec("t18", title: "Tidy nvim config", cwd: "/home/dev/dotfiles", space: df, tab: "tb3c4d5e6f708192a3b4c5d6e7f8091021", status: "idle", turn: 9, agoMin: 180),
            rec("t17", title: "dev@my-box: ~/projects/herdr-ios", cwd: "\(h)/herdr-ios", space: hi, tab: "tb4d5e6f708192a3b4c5d6e7f809102132", status: nil, app: nil, argv: ["bash"], cols: 120, rows: 30),
            rec("t20", title: "htop", cwd: "/home/dev", space: nil, tab: nil, status: nil, app: nil, argv: ["htop"], cols: 120, rows: 40),
            rec("t22", title: "docker compose logs -f", cwd: "\(h)/webapp", space: nil, tab: nil, status: nil, app: nil, argv: ["docker", "compose", "logs", "-f"]),
        ]
        // HERDR_DEMO_SUBAGENTS=1: busy sub-agents of an idle parent, sub-agents of a
        // blocked one, and an agent in no space (Home's grouping).
        if ProcessInfo.processInfo.environment["HERDR_DEMO_SUBAGENTS"] == "1" {
            records += [
                rec("t23", title: "Check plugins", cwd: "/home/dev/dotfiles", space: df, tab: nil, status: "blocked", parent: "t18", agoMin: 1, name: "Check plugins"),
                rec("t24", title: "Read changelogs", cwd: "/home/dev/dotfiles", space: df, tab: nil, status: "working", parent: "t18", agoMin: 2, name: "Read changelogs"),
                rec("t25", title: "Compare providers", cwd: "\(h)/herdr-ios", space: hi, tab: nil, status: "working", parent: "t15", agoMin: 3, name: "Compare providers"),
                rec("t27", title: "Draft tests", cwd: "\(h)/herdr-ios", space: hi, tab: nil, status: "idle", parent: "t15", agoMin: 5, name: "Draft tests"),
                rec("t26", title: "Write release notes", cwd: "/home/dev", space: nil, tab: nil, status: "idle", agoMin: 30),
            ]
        }
        terminals = Dictionary(uniqueKeysWithValues: records.map { ($0.address, $0) })

        func pane(_ t: String) -> PaneRef { PaneRef(id: "p" + t, terminal: t, mod: nil, modProps: .null) }
        spaces = [
            SpaceRef(id: qd, name: "", folder: "\(h)/webapp", tabs: [
                TabRef(id: "tbe1c617622ecfb9c2bc24abdb3c5c02e3", name: "Global time slider", panes: [pane("t14"), pane("t21")]),
                TabRef(id: "tb2b3c4d5e6f708192a3b4c5d6e7f80910", name: "Flaky e2e", panes: [pane("t16")]),
            ]),
            SpaceRef(id: hi, name: "herdr-ios", folder: "\(h)/herdr-ios", tabs: [
                TabRef(id: "tb11aa22bb33cc44dd55ee66ff77889900", name: "OAuth", panes: [pane("t15")]),
                TabRef(id: "tb4d5e6f708192a3b4c5d6e7f809102132", name: "", panes: [pane("t17")]),
            ]),
            SpaceRef(id: df, name: "dotfiles", folder: "/home/dev/dotfiles", tabs: [
                TabRef(id: "tb3c4d5e6f708192a3b4c5d6e7f8091021", name: "nvim", panes: [pane("t18")]),
            ]),
            SpaceRef(id: hm, name: "", folder: "", tabs: []),
        ]
        // HERDR_DEMO_TWINS=1: spaces that share a name, in another folder and in the same one.
        if ProcessInfo.processInfo.environment["HERDR_DEMO_TWINS"] == "1" {
            func twin(_ n: Int, _ folder: String, _ tab: String) -> SpaceRef {
                SpaceRef(id: "sptwin\(n)", name: "webapp", folder: folder, tabs: [TabRef(id: "tbtwin\(n)", name: tab, panes: [])])
            }
            spaces += [twin(1, "/home/dev/archive/webapp", "Old charts"), twin(2, "/home/dev/clients/webapp", "Checkout"), twin(3, "/home/dev/clients/webapp", "Search")]
        }
        hello = HelloInfo(coreID: "c0ffee42deadbeef", coreName: "my-box", version: "0.1.14", methods: [])
        home = "/home/dev"
        if machines.isEmpty { machines = [MachineConfig(label: "my-box", host: "my-box.local", user: "dev")] }
        if !Self.hasDemoMachines { activeMachineID = machines.first?.id }
        if Self.hasDemoMachines { addDemoMachines(rec) }
        phase = .connected
        reviews.refresh()
    }

    // MARK: A second machine (HERDR_DEMO_MACHINES=1)

    static var hasDemoMachines: Bool { isDemo && ProcessInfo.processInfo.environment["HERDR_DEMO_MACHINES"] == "1" }
    private static let otherCore = "0ddba11facade123"

    private typealias Rec = (String, String, String, String?, String?, String?, String?, [String], String?, Int, Int, Int, Double, String?) -> TerminalRecord

    /// my-box, which lists other-box's t4 as other/t4, and other-box itself, saved too. Both have
    /// a t15. my-box also lists a machine that isn't saved ("third"), and new-box has never connected
    /// when HERDR_DEMO_MACHINES_NEW=1.
    private func addDemoMachines(_ rec: Rec) {
        let env = ProcessInfo.processInfo.environment
        if !machines.contains(where: { $0.label == "other-box" }) {
            machines = [MachineConfig(label: "my-box", host: "my-box.local", user: "dev", coreID: "c0ffee42deadbeef"),
                        MachineConfig(label: "other-box", host: "other-box.local", user: "dev", coreID: Self.otherCore)]
            if env["HERDR_DEMO_MACHINES_NEW"] == "1" { machines.append(MachineConfig(label: "new-box", host: "new-box.local", user: "dev")) }
            activeMachineID = machines[0].id
            Push.shared.demoRegister(on: Self.otherCore)
        }
        let claude = ["claude"], app = "claude-code"
        if activeMachine?.coreID == Self.otherCore {
            let space = "sp5e4d3c2b1a0f9e8d7c6b5a4f3e2d1c0b", tab = "tb99aa88bb77cc66dd55ee44ff33001122"
            let list = [rec("t15", "Nightly backup check", "/home/dev/backups", space, tab, "blocked", app, claude, nil, 133, 33, 3, 6, nil),
                        rec("t4", "Index the photo archive", "/home/dev/photos", space, tab, "working", app, claude, nil, 133, 33, 3, 2, nil)]
            terminals = Dictionary(uniqueKeysWithValues: list.map { ($0.address, $0) })
            spaces = [SpaceRef(id: space, name: "backups", folder: "/home/dev/backups", tabs: [
                TabRef(id: tab, name: "", panes: list.map { PaneRef(id: "p" + $0.address, terminal: $0.address, mod: nil, modProps: .null) }),
            ])]
            hello = HelloInfo(coreID: Self.otherCore, coreName: "other-box", version: "0.1.14", methods: [])
        } else {
            let r = rec("other/t4", "Index the photo archive", "/home/dev/photos", nil, nil, "working", app, claude, nil, 133, 33, 3, 2, nil)
            terminals[r.address] = r
            // HERDR_DEBUG_ALERT=1: it needs you, a few seconds later.
            if env["HERDR_DEBUG_ALERT"] == "1" {
                Task {
                    try? await Task.sleep(for: .seconds(5))
                    guard var o = r.raw.object else { return }
                    o["status"] = .object(["state": "blocked", "app": .string(app), "msg": ""])
                    demoEvent(TerminalRecord(raw: .object(o)))
                }
            }
        }
    }

    private static var demoDials = 0
    /// Connecting between the demo machines. HERDR_DEBUG_OTHER_BOX: "down" (other-box can't be
    /// reached), "down-once" (the first try fails) or "replaced" (another core answers there). False: a real connection.
    func demoConnect(to m: MachineConfig) -> Bool {
        guard Self.hasDemoMachines else { return false }
        if activeMachineID != m.id || hello == nil { clearLiveState() }
        activeMachineID = m.id
        phase = .connecting("Opening SSH to \(m.host)")
        Self.demoDials += 1
        let dial = Self.demoDials
        let other = ProcessInfo.processInfo.environment["HERDR_DEBUG_OTHER_BOX"]
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard dial == Self.demoDials, activeMachineID == m.id else { return }
            if m.coreID == Self.otherCore, other == "down" || (other == "down-once" && dial == 1) {
                phase = .failed("Couldn't reach \(m.host)")
            } else {
                if m.coreID == Self.otherCore, other == "replaced" { identify("5ca1ab1e0ddf00d5", at: m) }
                loadDemo()
            }
        }
        return true
    }

    /// The core's answers, as far as opening a tapped agent needs them.
    func demoCall(_ method: String) async throws -> JSONValue {
        switch method {
        case "machine.list" where activeMachine?.coreID != Self.otherCore:
            return ["machines": [["name": "other", "id": .string(Self.otherCore)], ["name": "third", "id": "c0c0a0123456789a"]]]
        case "machine.list": return ["machines": []]
        case "terminal.get":
            if !Self.demoLeft, ProcessInfo.processInfo.environment["HERDR_DEBUG_ON_LEAVE"] != nil {
                await withCheckedContinuation { Self.demoLookups.append($0) }
            }
            throw HerdrError(kind: "not_found", message: "no terminal")
        default: throw HerdrError.notConnected
        }
    }

    /// HERDR_DEBUG_NOTIFIER: what the check of the box's notifier prints ("running" and its VERSION
    /// line); HERDR_DEBUG_NOTIFIER_BUNDLED: the app's own VERSION line. An update makes them equal.
    func demoExec(_ argv: [String]) -> ExecResult? {
        let env = ProcessInfo.processInfo.environment
        guard let state = env["HERDR_DEBUG_NOTIFIER"], argv.count > 2 else { return nil }
        var out = ""
        if argv[2].contains("grep '^VERSION'") { out = Self.demoUpdated ? "running\n" + (env["HERDR_DEBUG_NOTIFIER_BUNDLED"] ?? "") : state }
        if argv[2].contains("systemctl --user restart") { Self.demoUpdated = true }
        return ExecResult(code: 0, stdout: Data(out.utf8), stderr: Data(), timedOut: false)
    }
    private static var demoUpdated = false
}

extension PendingOpen {
    init?(debug s: String) {
        guard !s.isEmpty else { return nil }
        if let herdr = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] { self.init(push: ["herdr": herdr]) }
        else { self.init(core: nil, address: s) }
    }
}

extension AppStore {
    /// Demo send: Chat shows the prompt, the agent works for a few seconds, then answers.
    /// Lets the composer → turns → reply path run in the simulator without a box.
    func demoSend(_ address: String, text: String) async throws {
        try await Task.sleep(for: .milliseconds(text.contains("slow-send") ? 6000 : 300))
        if text.contains("fail-send") { throw DemoError() }
        let now = Date()
        ChatModel.demoPost(address, [.user(text, now)])
        setDemoStatus(address, "working")
        if text.contains("edit-machine"), let m = activeMachine {   // as if all its addresses were edited, and then edited back
            var other = m
            other.host = "edited-box.local"
            other.otherAddresses = []
            saveMachine(other, password: nil)
            saveMachine(m, password: nil)
        }
        if text.contains("ask-first") {   // comes back with a permission dialog
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(8))
                self.setDemoStatus(address, "blocked")
            }
            return
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            ChatModel.demoPost(address, [.text("Looking into it."),
                                         .tool(id: "demo\(now.timeIntervalSince1970)", name: "Bash", summary: "Run the tests", detail: "", at: now)])
            try? await Task.sleep(for: .seconds(2))
            ChatModel.demoPost(address, [.text("Done. **All 42 tests pass.**\n\nSecond paragraph that should not be spoken."), .duration(ms: 3800)])
            self.setDemoStatus(address, "done")
        }
    }

    /// The blocked agent's screen. HERDR_DEBUG_DIALOG picks what it shows: "question" (options
    /// with descriptions), "long" (a 15-line command), "checklist" (several choices, so no buttons), "unreadable" (no dialog the app can parse), "changes" (a different
    /// request replaces it just before the first tap is answered), "replaced" (the same, by itself
    /// after 25 s); default: approve a command.
    func demoRead(_ address: String) -> String {
        guard terminals[address]?.statusWord == "blocked" else { return "❯ \n" }
        switch ProcessInfo.processInfo.environment["HERDR_DEBUG_DIALOG"] {
        case "question": return DemoData.questionDialog
        case "long": return DemoData.commandDialog(DemoData.longCommand)
        case "checklist": return DemoData.checklistDialog
        case "replaced":
            Self.demoFirstRead = Self.demoFirstRead ?? .now
            return DemoData.commandDialog(Date.now.timeIntervalSince(Self.demoFirstRead!) > 25 ? DemoData.secondCommand : DemoData.firstCommand)
        case "unreadable": return "Some screen the app can't read\n"
        default: return DemoData.commandDialog(Self.demoChanged ? DemoData.secondCommand : DemoData.firstCommand)
        }
    }

    private static var demoChanged = false
    private static var demoFirstRead: Date?
    /// Called between a tap on the card and the check before sending, as if someone answered at the desk.
    func demoBeforeAnswer() {
        if ProcessInfo.processInfo.environment["HERDR_DEBUG_DIALOG"] == "changes" { Self.demoChanged = true }
    }

    /// Keys show up in the chat, so a test can see that one was sent (or wasn't).
    /// HERDR_DEBUG_KEY_DELAY: seconds the call takes, as when the core holds a key.
    /// HERDR_DEBUG_KEY_IGNORED=1: it is confirmed, but the agent stays on its dialog.
    func demoKeys(_ address: String, _ keys: [String]) async {
        if let s = ProcessInfo.processInfo.environment["HERDR_DEBUG_KEY_DELAY"].flatMap(Double.init) {
            try? await Task.sleep(for: .seconds(s))
        }
        ChatModel.demoPost(address, [.command("keys: \(keys.joined(separator: " "))")])
        if ProcessInfo.processInfo.environment["HERDR_DEBUG_KEY_IGNORED"] == "1" { return }
        if terminals[address]?.statusWord == "blocked" { setDemoStatus(address, "working") }
    }

    struct DemoError: LocalizedError { var errorDescription: String? { "Demo send failed" } }

    func setDemoStatus(_ address: String, _ word: String) {
        guard let r = terminals[address], var o = r.raw.object else { return }
        var st = o["status"]?.object ?? [:]
        st["state"] = .string(word)
        o["status"] = .object(st)
        terminals[address] = TerminalRecord(raw: .object(o))
        settleKeyCalls()
    }
}

enum DemoData {
    static let firstCommand = ("npm run test -- --runInBand", "Run the test suite")
    static let longCommand = ((1...14).map { "npm run build:step\($0) &&" }.joined(separator: "\n ") + "\n rm -rf build dist", "Build every step, then clean up")
    static let secondCommand = ("rm -rf build dist", "Delete the build output")

    private static let rule = String(repeating: "─", count: 80), dashes = String(repeating: "╌", count: 80)

    /// Claude Code's dialogs, as `terminal.read` returns them.
    static func commandDialog(_ command: (String, String)) -> String {
        """
        ⏺ Bash(\(command.0))
          ⎿  Waiting…

        \(rule)
         Bash command
         \(command.1)

        \(dashes)
         \(command.0)
        \(dashes)

         Do you want to proceed?
         ❯ 1. Yes
           2. Yes, and always allow access to /home/dev/projects/herdr-ios from this
              project
           3. Yes, and switch to auto mode · auto mode handles these prompts for you
           4. No

         tab to amend · esc to cancel
        """
    }

    static let questionDialog = """
        \(rule)
          Ask · Token store

          Where should the app keep the OAuth refresh token?
          ❯ 1. Keychain
               Encrypted by the system and kept out of backups
            2. App group file
               Shared with extensions, needs its own encryption
            3. Memory only
               Sign in again after every launch
            4. Type something else

          ↑/↓ to navigate · enter to select · esc to cancel
        """

    static let checklistDialog = """
        \(rule)
          Ask · Checks

          Which checks should run before a release?
          ❯ 1. [ ] Lint
                   Style and unused code
            2. [✔] Unit tests
                   Fast, no network
            3. [ ] Type something else
               Submit

          ↑/↓ to navigate · space to toggle · esc to cancel
        """

    /// A plausible first paint for the terminal screen (VT bytes).
    static func screen(for address: String, record: TerminalRecord?) -> [UInt8] {
        let cols = record?.cols ?? 133
        let e = "\u{1b}["
        let dim = "\(e)38;5;8m", reset = "\(e)0m", orange = "\(e)38;2;217;119;87m", bold = "\(e)1m"
        let green = "\(e)32m", yellow = "\(e)33m", blue = "\(e)34m", red = "\(e)31m"
        var s = "\(e)H\(e)2J"
        func line(_ t: String = "") { s += t + "\r\n" }
        func box(_ title: String, _ body: [String]) {
            let w = min(cols - 2, 120)
            line("\(dim)╭\(String(repeating: "─", count: w))╮\(reset)")
            line("\(dim)│\(reset) \(title)")
            for b in body { line("\(dim)│\(reset) \(b)") }
            line("\(dim)╰\(String(repeating: "─", count: w))╯\(reset)")
        }
        if record?.statusWord == nil {
            let cwd = record?.cwd.replacingOccurrences(of: "/home/dev", with: "~") ?? "~"
            line("\(green)dev@my-box\(reset):\(blue)\(cwd)\(reset)$ git status")
            line("On branch \(bold)main\(reset)")
            line("Your branch is up to date with 'origin/main'.")
            line()
            line("Changes not staged for commit:")
            line("  \(red)modified:   App/Sources/UI/TerminalScreen.swift\(reset)")
            line("  \(red)modified:   App/Sources/UI/Theme.swift\(reset)")
            line()
            line("\(green)dev@my-box\(reset):\(blue)\(cwd)\(reset)$ ls")
            line("\(blue)App\(reset)  \(blue)Packages\(reset)  \(blue)docs\(reset)  project.yml  \(blue)scripts\(reset)  README.md")
            s += "\(green)dev@my-box\(reset):\(blue)\(cwd)\(reset)$ "
            return Array(s.utf8)
        }
        box("\(orange)✻\(reset) \(bold)Welcome to Claude Code\(reset)", ["", "  \(dim)/help for help, /status for your current setup\(reset)", "", "  \(dim)cwd: \(record?.cwd ?? "~")\(reset)"])
        line()
        line("\(dim)>\(reset) Add a global time slider to the analytics dashboard so every chart shares one range")
        line()
        line("\(orange)⏺\(reset) I'll start by looking at how the dashboard wires its charts together.")
        line()
        line("\(orange)⏺\(reset) \(bold)Read\(reset)(src/dashboard/Dashboard.tsx)")
        line("  ⎿  Read \(bold)214\(reset) lines")
        line()
        line("\(orange)⏺\(reset) \(bold)Search\(reset)(pattern: \"useTimeRange\", path: \"src\")")
        line("  ⎿  Found \(bold)7\(reset) files")
        line()
        line("\(orange)⏺\(reset) \(bold)Update\(reset)(src/dashboard/TimeSlider.tsx)")
        line("  ⎿  Updated src/dashboard/TimeSlider.tsx with \(green)48 additions\(reset) and \(red)3 removals\(reset)")
        line("     \(dim)12\(reset) \(green)+ export function TimeSlider({ range, onChange }: TimeSliderProps) {\(reset)")
        line("     \(dim)13\(reset) \(green)+   const [draft, setDraft] = useState(range);\(reset)")
        line("     \(dim)14\(reset) \(green)+   const commit = useDebouncedCallback(onChange, 120);\(reset)")
        line()
        if record?.statusWord == "blocked" {
            for l in commandDialog(firstCommand).components(separatedBy: "\n") { line(l) }
        } else {
            line("\(yellow)✶\(reset) \(yellow)Wiring the slider into chart queries…\(reset) \(dim)(42s · ↓ 1.9k tokens · esc to interrupt)\(reset)")
            line()
            box("\(dim)>\(reset) ", [])
            line("  \(dim)⏵⏵ accept edits on (shift+tab to cycle)\(reset)")
        }
        return Array(s.utf8)
    }
}
#endif
