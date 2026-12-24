import SwiftUI
import UIKit
import HerdrKit

// CONTRACT FILE (owned by the core/store builder). UI and Mods are written
// against these signatures in parallel: implement the bodies, add API freely,
// but do not rename or remove anything here.

enum ConnectionPhase: Equatable {
    case idle
    case connecting(String)            // human step: "Opening SSH", "Saying hello"...
    case connected
    case failed(String)                // message shown to the user, with retry
}

/// One agent row in the agents list.
struct AgentRow: Identifiable, Hashable {
    var id: String { address }
    var address: String
    var label: String                  // SPEC §5 Names: agent row label
    var program: String?               // "claude", "codex", "shell", ...
    var attention: Attention
    var spaceID: String?
    var tabID: String?
    var parent: String?                // sub-agents are nested under parent
    var since: Date?
}

@MainActor
@Observable
final class AppStore {
    // MARK: Connection
    var machines: [MachineConfig] = [] { didSet { persistMachines() } }
    var activeMachineID: UUID? { didSet { persistMachines() } }
    /// There are saved machines, but this version can't read them.
    private(set) var machinesUnreadable = false
    var phase: ConnectionPhase = .idle {
        didSet {
            guard phase != oldValue else { return }
            if phase == .connected { stoppedByHand = false }
            guard tapInHand.tap != nil else { return }
            stopAsking()
            listedMachines = nil        // another core may answer next, with other machines by the same names
            // Later, not from inside the connect code that set it.
            Task { settlePendingOpen() }
        }
    }
    var hello: HelloInfo?
    /// Last stderr from the remote, for the failure screen.
    var diagnostics: String = ""

    // MARK: Live state
    var terminals: [String: TerminalRecord] = [:]
    var doc: LayoutDoc = LayoutDoc(value: .null, version: 0)
    var spaces: [SpaceRef] = []
    /// Remote $HOME, learned at connect (for names).
    var home: String = "~"

    // MARK: Per-device view state
    var selectedSpaceID: String? { didSet { persistView() } }
    var selectedTabBySpace: [String: String] = [:] { didSet { persistView() } }
    /// Terminal screen currently on screen (marks it seen).
    var visibleTerminal: String? { didSet { if let v = visibleTerminal { markSeen(v) } } }

    /// Toasts (in-app notifications; mods' notify() lands here too).
    struct Toast: Identifiable, Equatable {
        var id = UUID(); var title: String; var body: String?; var level: String = "info"
        /// Terminal the toast is about: tapping it opens that terminal.
        var address: String? = nil
        /// The core that `address` is on.
        var core: String? = nil
        /// Seconds on screen; nil = the level's default.
        var duration: Double? = nil
    }
    var toasts: [Toast] = []
    /// Unsent text (shared by Chat's and Terminal's composers) and the last key sent to a
    /// dialog, per machine and terminal. Kept here so both survive any change of screen.
    private var pending = PendingInput()
    private func place(_ address: String) -> PendingInput.Place { .init(machine: activeMachineID, address: address) }

    /// The tapped push or alert whose agent or review isn't open yet; it waits for the right machine.
    @ObservationIgnored private var tapInHand = TapInHand()
    /// Disconnected by hand, and not connected since.
    @ObservationIgnored private var stoppedByHand = false
    /// Goes up with each tap, so sheets get out of its way.
    private(set) var taps = 0
    /// Where the tap led: a screen the UI should open; the navigator clears it.
    var opening: Route?
    /// The machines the connected core has added (core id -> its name), as asked for the current tap.
    @ObservationIgnored private var listedMachines: [String: String]?
    @ObservationIgnored private var settling: Task<Void, Never>?

    /// Attention words and seen state (SPEC §5), persisted per machine.
    private(set) var attentionState = AttentionTracker()

    // MARK: Private connection state
    @ObservationIgnored private var client: HerdrClient?
    @ObservationIgnored private var subscription: EventSubscription?
    /// Decides when to dial, probe, wait and give up; `send(_:)` carries it out.
    private(set) var link = ConnectionMachine()
    /// Changes per connection attempt; callbacks from older ones are dropped.
    private var generation: Int { link.generation }
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var linkTimers: [ConnectionMachine.TimerID: Task<Void, Never>] = [:]
    @ObservationIgnored private var graceID = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private let watcher = NetworkWatcher()
    @ObservationIgnored private var network: NetworkState?
    /// The recent attempts, for the failure screen and Settings.
    private(set) var connectionLog = ConnectionLog()
    /// When the next automatic try is due.
    private(set) var nextRetry: Date?
    @ObservationIgnored private var loggedThisLaunch = false
    /// The running attempt's number in the log, and when it began.
    @ObservationIgnored private var attempt: (id: Int, start: Date)?
    /// Looks into an attempt that got no answer, until the next one begins.
    @ObservationIgnored private var answerProbe: (probe: AnswerProbe, route: Int, entry: Int)?
    /// Why we aren't connected, with the network as it was then.
    @ObservationIgnored private var lastFailure: Failure?
    private struct Failure {
        var what: ConnectFailure
        var detail: String?
        var network: NetworkState?
        /// The address it comes from; nil = the first.
        var address: MachineAddress?
        var otherKeys = OtherKeys()
    }
    /// An automatic try after a failure: the failure stays on screen meanwhile.
    @ObservationIgnored private var quietDial = false
    @ObservationIgnored private var sceneActive = true
    /// Skip alerts until the first snapshot after a connect has been absorbed.
    @ObservationIgnored private var alertsArmed = false
    @ObservationIgnored private var docRefresh: Task<Void, Never>?
    @ObservationIgnored private var docRefreshAgain = false
    @ObservationIgnored private var docGeneration = -1
    @ObservationIgnored private var saveAttentionTask: Task<Void, Never>?
    @ObservationIgnored private var restoringView = false
    @ObservationIgnored private var cachedPublicKey: String?
    private let defaults = UserDefaults.standard
    let reviews = ReviewStore()
    @ObservationIgnored private var machineList = MachineList(.standard)
    @ObservationIgnored private let pins = HostPins(.standard)
    /// A machine's first host key, waiting for someone to trust it with the password.
    struct NewKey: Equatable {
        var machine: UUID
        var key: String
        var address: MachineAddress
        var fingerprint: String { HostKeys.fingerprint(key) }
    }
    private(set) var newKey: NewKey?
    /// Keys trusted by a tap, until herdr-core has said hello there and they are pinned.
    @ObservationIgnored private var trusted: [UUID: String] = [:]
    /// This attempt at the machine's addresses.
    @ObservationIgnored private var race: RaceTransport?
    /// This address showed the right key last time, and then failed. It comes last until something connects.
    @ObservationIgnored private var unlucky: MachineAddress?

    init() {
        reviews.app = self
        loadMachines()
        loadMachineState()
        connectionLog = defaults.data(forKey: "connectionLog").flatMap { try? JSONDecoder().decode(ConnectionLog.self, from: $0) } ?? ConnectionLog()
        send(.tunnel(NetworkWatcher.tunnelUp()))
        watcher.start { [weak self] n in
            guard let self else { return }
            let first = self.network == nil
            self.network = n
            if first, let e = self.connectionLog.entries.last, self.loggedThisLaunch {
                self.connectionLog.note(n, for: e.id)
                self.saveLog()
                self.showLinkState()        // the message may be able to say more now
            }
            self.send(.network(n))
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["HERDR_DEBUG_AUTOCONNECT"] == "1", let m = currentMachine() {
            connect(to: m)
        }
        #endif
    }

    // MARK: Lifecycle

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            #if DEBUG
            let returned = !sceneActive
            #endif
            sceneActive = true
            markSeenVisible()
            #if DEBUG
            if returned, debugReturned() { return }
            #endif
            send(.foreground)
            followTap()
        case .background:
            sceneActive = false
            stopAnswerProbe()
            saveAttentionNow()
            #if DEBUG
            debugLeft()
            #endif
            send(.background)     // closes the link after a short grace: iOS kills sockets in the background
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    func connect(to machine: MachineConfig, trigger: ConnectionMachine.Trigger = .user) {
        if !machines.contains(where: { $0.id == machine.id }) { machines.append(machine) }
        // They chose another machine, unless it's the tapped agent's.
        if activeMachineID != machine.id, tapInHand.tap?.survives(choosing: machine) != true { dropPendingOpen() }
        #if DEBUG
        if demoConnect(to: machine) { return }
        #endif
        if activeMachineID != machine.id {
            unlucky = nil
            hostKeyMismatch = false
            newKey = nil
            send(.disconnect)
            flushAttentionSave()
            activeMachineID = machine.id
            clearLiveState()
            loadMachineState()
        }
        send(.connect(target(for: machine), trigger))
    }

    func reconnect() {
        guard let m = currentMachine() else { return }
        #if DEBUG
        if demoConnect(to: m) { return }
        #endif
        send(.retry(target(for: m)))
    }

    func disconnect() {
        dropPendingOpen()
        stoppedByHand = true
        newKey = nil
        send(.disconnect)
    }

    func saveMachine(_ m: MachineConfig, password: String?) {
        let old = machines.first { $0.id == m.id }
        // The form has a copy from when it was opened. Another host, port or user may be another box.
        var m = m
        if let old { m.edited(from: old) }
        if let i = machines.firstIndex(where: { $0.id == m.id }) { machines[i] = m } else { machines.append(m) }
        if let password { KeyStore.setPassword(password, for: m.id) }
        if let old { pins.edited(m, from: old) }
        if let old, !old.sharesAddress(with: m), keyConfirmed == m.id { keyConfirmed = nil }
        if let old, !old.sharesAddress(with: m) { trusted[m.id] = nil }
        pins.adopt([m])
        // It has connected before, also if the address that says so was replaced.
        let reached = "reached." + m.id.uuidString
        if let old, old.samePlace(as: m), old.addresses.contains(where: { "\($0)" == defaults.string(forKey: reached) }) {
            defaults.set("\(m.addresses[0])", forKey: reached)
        }
        if activeMachineID == nil { activeMachineID = m.id }
        // Possibly another box, also when it isn't the active one: unsent text was for the old one's agents.
        if let old, !old.samePlace(as: m) { forgetBox(of: old) }
        // Changed where/how we connect: reconnect with the new settings.
        guard m.id == activeMachineID, let old, old != m, link.target != nil else { return }
        if !old.samePlace(as: m) {
            // Possibly another box: nothing from the old session (terminals, seen
            // state, `hello`, which keeps failed connects retrying) applies to it.
            send(.disconnect)
            clearLiveState()
        }
        connect(to: m)
    }

    /// What is saved about the box behind `m`, when another one may answer or has answered there.
    private func forgetBox(of m: MachineConfig) {
        pending.forget(machine: m.id)
        if m.id == activeMachineID {
            saveAttentionTask?.cancel(); saveAttentionTask = nil
            home = "~"
        }
        for k in ["attention.", "home."] { defaults.removeObject(forKey: k + m.id.uuidString) }
    }

    /// The core that answered at `m` says who it is. Call before anything of it is taken in.
    func identify(_ core: String, at m: MachineConfig) {
        guard !core.isEmpty, let i = machines.firstIndex(where: { $0.id == m.id }) else { return }
        let before = machines[i]
        if before.coreID != core || before.movedFrom != nil {
            let left = Push.shared.leftBehind(by: before, now: core, machines: machines)
            machines[i].answered(by: core)
            reviews.forget(core: before.lastCore)
            if let left {
                Push.shared.forget(core: left)
                toast("A different herdr-core answered", body: "If \(m.label.isEmpty ? m.host : m.label) was a different machine before, that one keeps sending notifications until you turn them off there.",
                      level: "warning", address: nil, duration: 10)
            }
        }
        // `hello` too: the settings may have changed since that session.
        guard [before.coreID, hello?.coreID].contains(where: { $0 != nil && $0 != "" && $0 != core }) else { return }
        forgetBox(of: before)
        clearLiveState()
    }

    /// Removing `m` can't take this phone's push token off its box, and pushes may come from it.
    func pushesOutlive(_ m: MachineConfig) -> Bool {
        Push.shared.mayBeRegistered(on: m) && !canUnregister(m) && !sharesBox(m)
    }
    private func canUnregister(_ m: MachineConfig) -> Bool { m.id == activeMachineID && phase == .connected && client != nil }
    private func sharesBox(_ m: MachineConfig) -> Bool { PushRegistrations.shares(m, with: machines) }

    /// Takes this phone off the box over the open connection, which the caller is about to let go of.
    private func unregisterPushes(from m: MachineConfig) {
        guard canUnregister(m), !sharesBox(m), let c = client else { return }
        let name = machineTitle, registered = Push.shared.mayBeRegistered(on: m)
        c.onDisconnect = nil
        client = nil        // so that disconnecting doesn't close it under the call
        Task {
            let r = try? await c.exec(argv: Push.shared.removeCommand, timeout: 8)
            c.close()
            if r?.code != 0, registered { toast("Notifications stay on", body: Self.pushesGoOn(name), level: "warning", address: nil, duration: 10) }
        }
    }
    static func pushesGoOn(_ name: String) -> String { "Notifications from \(name) will keep coming until you turn them off on that machine." }

    func removeMachine(_ id: UUID) {
        guard let m = machines.first(where: { $0.id == id }) else { return }
        unregisterPushes(from: m)
        Push.shared.forget(m, box: !sharesBox(m))
        if id == activeMachineID {
            disconnect()
            saveAttentionTask?.cancel(); saveAttentionTask = nil
            clearLiveState()
            activeMachineID = machines.first { $0.id != id }?.id
            loadMachineState()
        }
        machines.removeAll { $0.id == id }
        pending.forget(machine: id)
        reviews.forget(core: m.lastCore)
        connectionLog.forget(machine: id)
        saveLog()
        KeyStore.setPassword(nil, for: id)
        pins.removed(m)
        trusted[id] = nil
        for k in ["attention.", "view.", "home.", "reached."].map({ $0 + id.uuidString }) + Self.winnerKeys(id) { defaults.removeObject(forKey: k) }
    }

    /// The app's own SSH public key, OpenSSH one-line form ("ssh-ed25519 AAAA... herdr-ios").
    func publicKeyLine() -> String {
        if let k = cachedPublicKey { return k }
        let k = KeyStore.publicKeyLine()
        if !k.isEmpty { cachedPublicKey = k }
        return k
    }

    /// Replace the app key with a pasted OpenSSH ed25519 private key.
    func importPrivateKey(_ text: String) throws {
        try KeyStore.importPrivateKey(text)
        cachedPublicKey = nil
    }

    /// Forget a machine's pinned host key (after a legitimate reinstall).
    func forgetHostKey(_ machine: MachineConfig) { pins.forget(machine); trusted[machine.id] = nil }

    /// Trust was tapped for this very key: log in where it is shown, and nowhere else.
    func trust(_ k: NewKey) {
        guard newKey == k, k.machine == activeMachineID else { return }
        trusted[k.machine] = k.key
        reconnect()
    }

    /// Something else may have answered there, say a stranger's machine at a home address.
    func tryOtherAddress(than k: NewKey) {
        guard newKey == k, k.machine == activeMachineID else { return }
        unlucky = k.address     // so it comes last
        reconnect()
    }

    /// The machine whose latest attempt met the pinned key, at any address.
    private var keyConfirmed: UUID?

    /// Forgetting only helps after a reinstall, and a machine that has just shown its key wasn't.
    func mayForgetHostKey(_ machine: MachineConfig) -> Bool {
        hostKeyFingerprint(machine) != nil && keyConfirmed != machine.id && !(phase == .connected && machine.id == activeMachineID)
    }

    /// The pinned host key fingerprint (SHA256:…), nil before the first connect.
    func hostKeyFingerprint(_ machine: MachineConfig) -> String? { (pins.pin(of: machine) ?? trusted[machine.id]).map(HostKeys.fingerprint) }

    /// The last connect failed because the host key changed.
    private(set) var hostKeyMismatch = false

    /// Pull-to-refresh / screens that want a step index rather than text.
    /// 0 SSH, 1 starting core, 2 hello, 3 events + layout; -1 when not connecting.
    private(set) var connectStep = -1

    // MARK: Derived views

    func spaceName(_ s: SpaceRef) -> String {
        let first = s.tabs.lazy.flatMap(\.panes).compactMap(\.terminal).first
        // Only this core's home is known: another machine's folder goes by its own name.
        let here = first.map { AgentAddress($0).machine == nil } ?? true
        return Names.spaceName(s, firstTerminalCwd: first.flatMap { terminals[$0]?.cwd }.flatMap { $0.isEmpty ? nil : $0 }, home: here ? home : "~")
    }
    func tabName(_ t: TabRef, index: Int) -> String { Names.tabName(t, index: index) }

    func attention(of address: String) -> Attention {
        let a = attentionState.display(address)
        if a != .none || attentionState.agents[address] != nil { return a }
        // Not tracked yet (e.g. records set directly): first sighting counts as seen.
        switch terminals[address]?.statusWord {
        case nil: return .none
        case "working": return .working
        case "blocked", "error": return .blocked
        default: return .idle
        }
    }
    func attention(ofSpace id: String) -> Attention {
        guard let s = spaces.first(where: { $0.id == id }) else { return .none }
        return Attention.rollup(s.tabs.lazy.flatMap(\.panes).compactMap(\.terminal).map { self.attention(of: $0) })
    }
    func attention(ofTab id: String) -> Attention {
        guard let t = spaces.lazy.flatMap(\.tabs).first(where: { $0.id == id }) else { return .none }
        return Attention.rollup(t.panes.compactMap(\.terminal).map { attention(of: $0) })
    }

    /// All agents (status-reporting terminals), sorted blocked > done > working > idle, then recency.
    func agentRows() -> [AgentRow] {
        let places = paneIndex()
        let rows: [AgentRow] = terminals.values.compactMap { t in
            guard t.isLive, t.statusWord != nil else { return nil }
            let place = places[t.address]
            let since = attentionState.agents[t.address].flatMap { $0.since > 0 ? Date(timeIntervalSince1970: Double($0.since) / 1000) : nil }
                ?? t.raw["status_ms"].double.map { Date(timeIntervalSince1970: $0 / 1000) }
            return AgentRow(address: t.address, label: displayName(of: t.address), program: Programs.identify(t).key,
                            attention: attention(of: t.address), spaceID: place?.space ?? t.spaceID, tabID: place?.tab ?? t.tabID,
                            parent: t.parent, since: since)
        }
        return rows.sorted { a, b in
            if a.attention != b.attention { return a.attention > b.attention }
            if a.since != b.since { return (a.since ?? .distantPast) > (b.since ?? .distantPast) }
            return Self.addressOrder(a.address, b.address)
        }
    }

    /// Live terminals in no tab and with no parent. Agents aren't among them: they're listed by status.
    func otherTerminals() -> [TerminalRecord] {
        let inTabs = Set(spaces.lazy.flatMap(\.tabs).flatMap(\.panes).compactMap(\.terminal))
        return terminals.values.filter { $0.isLive && $0.statusWord == nil && $0.parent == nil && !inTabs.contains($0.address) }
            .sorted { Self.addressOrder($0.address, $1.address) }
    }

    func displayName(of address: String) -> String {
        guard let t = terminals[address] else { return address }
        let program = Programs.identify(t)
        if t.parent != nil { return Names.subAgentName(t) }
        if let place = paneIndex()[address], let s = spaces.first(where: { $0.id == place.space }),
           let ti = s.tabs.firstIndex(where: { $0.id == place.tab }) {
            return Names.agentLabel(title: t.title, program: program, tab: s.tabs[ti], tabIndex: ti)
        }
        if let n = t.name, !n.isEmpty { return n }
        return Names.agentLabel(title: t.title, program: program, tab: nil, tabIndex: 0)
    }

    func programName(of address: String) -> String? {
        terminals[address].map { Programs.identify($0).key }
    }

    // MARK: Terminal streams

    /// Attach for the terminal screen. Size policy SPEC §3: mirror the record's size by default.
    func attach(_ address: String, cols: Int?, rows: Int?, observe: Bool) async throws -> TerminalStream {
        let c = try connectedClient()
        let rec = terminals[address]
        var observe = observe
        #if DEBUG
        // Verification against a live machine: watch only, never type or resize.
        if ProcessInfo.processInfo.environment["HERDR_DEBUG_OBSERVE"] == "1" { observe = true }
        #endif
        let dark = UITraitCollection.current.userInterfaceStyle != .light
        let tok = HerdrTheme.tokens(dark: dark)
        var display: JSONValue = [:]
        if let fg = tok["terminal_foreground"] { display["fg"] = .string(fg) }
        if let bg = tok["background"] { display["bg"] = .string(bg) }
        if let cur = tok["cursor"] { display["cursor"] = .string(cur) }
        let stream = try await c.attach(terminal: address, cols: cols ?? rec?.cols ?? 80, rows: rows ?? rec?.rows ?? 24,
                                        history: 2000, display: display.object?.isEmpty == false ? display : nil, observe: observe)
        if !observe { markSeen(address) }
        return stream
    }

    func read(_ address: String, lines: Int) async throws -> String {
        #if DEBUG
        if Self.isDemo { return demoRead(address) }
        #endif
        return try await connectedClient().read(terminal: address, lines: lines)
    }

    func markSeen(_ address: String) {
        guard sceneActive else { return }
        if attentionState.markSeen([address]) { scheduleAttentionSave() }
    }

    // MARK: Actions (doc writes per SPEC §5 recipes; CAS with one retry)

    /// Starts a terminal (an agent if `argv` is given) in a new tab after the
    /// space's selected one. Returns the terminal address.
    func newTab(inSpace spaceID: String, argv: [String]?, task: String?, name: String?) async throws -> String {
        try await newTab(inSpace: spaceID, argv: argv, task: task, name: name, folder: nil)
    }

    /// As above, starting in `folder` when given (mods' run("tab.new", {folder})).
    func newTab(inSpace spaceID: String, argv: [String]?, task: String?, name: String?, folder: String?) async throws -> String {
        let c = try connectedClient()
        guard let space = spaces.first(where: { $0.id == spaceID }) else { throw HerdrKit.Layout.EditError.notFound("That space") }
        let tabID = HerdrKit.Layout.newID("tb"), paneID = HerdrKit.Layout.newID("p")
        let after = selectedTabBySpace[spaceID].flatMap { id in space.tabs.contains { $0.id == id } ? id : nil } ?? space.tabs.last?.id
        let folder = folder?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let addr = try await run(c, argv: argv, task: task, cwd: folder.isEmpty ? startFolder(for: space) : folder, space: spaceID, tab: tabID)
        try await placeOrKill(addr, c) {
            try await self.writeDoc { v in
                try HerdrKit.Layout.addTab(v, space: spaceID, after: after,
                                  tab: HerdrKit.Layout.tabJSON(id: tabID, name: name ?? "", paneID: paneID, terminal: addr))
            }
        }
        selectedSpaceID = spaceID
        selectedTabBySpace[spaceID] = tabID
        return addr
    }

    /// Starts a terminal in a new space for `folder`. Returns the terminal address.
    func newSpace(folder: String, argv: [String]?, task: String?) async throws -> String {
        try await newSpace(folder: folder, argv: argv, task: task, name: nil, tabName: nil)
    }

    /// As above, naming the space and its first tab (mods' run("space.new", {name, tab})).
    func newSpace(folder: String, argv: [String]?, task: String?, name: String?, tabName: String?) async throws -> String {
        let c = try connectedClient()
        let spaceID = HerdrKit.Layout.newID("sp"), tabID = HerdrKit.Layout.newID("tb"), paneID = HerdrKit.Layout.newID("p")
        let folder = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        let addr = try await run(c, argv: argv, task: task, cwd: folder.isEmpty ? home : folder, space: spaceID, tab: tabID)
        let after = selectedSpaceID
        try await placeOrKill(addr, c) {
            try await self.writeDoc { v in
                HerdrKit.Layout.addSpace(v, id: spaceID, name: name ?? "", folder: folder == self.home ? "" : folder,
                                tab: HerdrKit.Layout.tabJSON(id: tabID, name: tabName ?? "", paneID: paneID, terminal: addr), after: after)
            }
        }
        selectedSpaceID = spaceID
        selectedTabBySpace[spaceID] = tabID
        return addr
    }

    /// Removes a pane (collapsing the tree, closing an emptied tab/space).
    /// killTerminal: kill its program afterwards; else park it (unlabeled, not kept).
    func closePane(_ paneID: String, killTerminal: Bool) async throws {
        let c = try connectedClient()
        let terminal = HerdrKit.Layout.locate(pane: paneID, in: doc.value).flatMap { loc in
            spaces.first { $0.id == loc.space }?.tabs.first { $0.id == loc.tab }?.panes.first { $0.id == paneID }?.terminal
        }
        if !killTerminal, let terminal {
            _ = try await c.call("terminal.label", ["terminal": .string(terminal), "labels": ["herdr.space": "", "herdr.tab": ""]])
            _ = try await c.call("terminal.keep", ["terminal": .string(terminal), "keep": false])
        }
        try await writeDoc { v in try HerdrKit.Layout.removePane(v, pane: paneID).value }
        if killTerminal, let terminal {
            _ = try? await c.call("terminal.kill", ["terminal": .string(terminal)], timeout: 15)
        }
        fixSelection()
    }

    func renameTab(_ tabID: String, to name: String) async throws {
        _ = try connectedClient()
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try await writeDoc { v in try HerdrKit.Layout.renameTab(v, tab: tabID, to: name) }
    }

    func renameSpace(_ spaceID: String, to name: String) async throws {
        _ = try connectedClient()
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try await writeDoc { v in try HerdrKit.Layout.renameSpace(v, space: spaceID, to: name) }
    }

    /// The core holds a message back while someone types at that terminal, with no limit, and types it
    /// later even if this call has ended by then.
    /// - Returns: whether the agent went to work within a few seconds; nil if it doesn't report that.
    @discardableResult
    func send(_ address: String, text: String, timeout: TimeInterval = 15) async throws -> Bool? {
        #if DEBUG
        if Self.isDemo { try await demoSend(address, text: text); return true }
        #endif
        return try await connectedClient().call("terminal.send", ["terminal": .string(address), "text": .string(text)], timeout: timeout)["started"].bool
    }

    func draft(for address: String) -> String { pending.draft(at: place(address)) ?? "" }
    func hasDraft(for address: String) -> Bool { pending.draft(at: place(address)) != nil }
    func setDraft(_ text: String, for address: String) { pending.setDraft(text, at: place(address)) }
    func isSendingDraft(for address: String) -> Bool { pending.isSending(at: place(address)) }

    /// Sends a terminal's draft. The one path for both composers: `AgentSend` picks how, and
    /// only a confirmed send clears the text.
    /// - Parameters:
    ///   - streamLive: the terminal's own stream is attached (Terminal only).
    ///   - type: types bytes into that stream; used for plain terminals only, never an agent.
    func submitDraft(_ address: String, streamLive: Bool = false, type: ([UInt8]) -> Void = { _ in }) {
        let at = place(address)
        let text = draft(for: address).trimmingCharacters(in: .whitespacesAndNewlines)
        let machine = machineName(of: address)
        guard !text.isEmpty, !pending.isSending(at: at) else { return }
        func finish(_ outcome: AgentSend.Outcome) {
            if !outcome.keepsDraft, pending.draft(at: at)?.trimmingCharacters(in: .whitespacesAndNewlines) == text { pending.setDraft("", at: at) }
            report(outcome, sendingTo: address, on: machine)
        }
        let program = ProgramCatalog.info(programKey(of: address))?.isAgent ?? false
        let route = AgentSend.route(record: terminals[address], agentProgram: program,
                                    connected: phase == .connected, streamLive: streamLive)
        switch route {
        case .refuse(let why): finish(why)
        case .raw:
            if let bytes = AgentSend.typed(text, via: route) { type(bytes) }
            finish(.sent)
        case .agent:
            pending.setSending(true, at: at)
            Task {
                var failure: Error?
                do { try await send(address, text: text) } catch { failure = error }
                pending.setSending(false, at: at)
                finish(AgentSend.outcome(of: failure))
            }
        }
    }

    func keys(_ address: String, _ keys: [String]) async throws {
        #if DEBUG
        if Self.isDemo { await demoKeys(address, keys); return }
        #endif
        _ = try await connectedClient().call("terminal.keys", ["terminal": .string(address), "keys": .array(keys.map { .string($0) })])
    }

    /// The last key sent to this terminal's dialog, for as long as it matters.
    func keyCall(for address: String) -> PendingInput.KeyCall? { pending.keyCall(at: place(address)) }
    func dialogShowing(_ dialog: AgentDialog, on address: String) {
        guard keyCall(for: address) != nil else { return }
        pending.showing(dialog, at: place(address), now: ProcessInfo.processInfo.systemUptime)
    }

    /// Sends the key that answers `dialog`, once. The result goes into `pending`, so it reaches
    /// whichever card is showing then. False: an earlier key is still in the way; nothing is sent.
    func answer(_ dialog: AgentDialog, with key: String, on address: String) -> Bool {
        let at = place(address)
        guard let id = pending.beginKey(key, for: dialog, at: at, now: ProcessInfo.processInfo.systemUptime) else { return false }
        let machine = machineName(of: address)      // now: another one may be active when the call ends
        Task {
            var failure: Error?
            do { try await keys(address, [key]) } catch { failure = error }
            let outcome = AgentSend.outcome(of: failure)
            pending.endKey(id, outcome, at: at, now: ProcessInfo.processInfo.systemUptime)
            settleKeyCalls()
            switch outcome {
            case .sent: break
            case .maybeSent:
                toast("May have been sent", body: "No answer from \(machine). Check the terminal before answering again.", level: "error")
            default:
                toast("Not sent", body: failure?.localizedDescription, level: "error")
            }
        }
        return true
    }

    /// Call when `terminals` has news. Not while it is empty or stale (no connection): that says nothing about the agents.
    func settleKeyCalls() {
        guard phase == .connected else { return }
        var next = pending
        next.settle(machine: activeMachineID, terminals: terminals)
        if next != pending { pending = next }
    }
    func interrupt(_ address: String) async throws {
        _ = try await connectedClient().call("terminal.interrupt", ["terminal": .string(address), "timeout": 10], timeout: 20)
    }
    func kill(_ address: String) async throws {
        _ = try await connectedClient().call("terminal.kill", ["terminal": .string(address)], timeout: 20)
    }

    // MARK: For mods
    func exec(argv: [String], cwd: String?, on: String?, timeout: Int, input: Data?) async throws -> ExecResult {
        #if DEBUG
        if Self.isDemo, let r = demoExec(argv) { return r }
        #endif
        return try await connectedClient().exec(argv: argv, cwd: cwd, on: on, timeout: timeout, input: input)
    }
    func docGet(_ name: String) async throws -> LayoutDoc { try await connectedClient().docGet(name) }
    func docSet(_ name: String, value: JSONValue, version: UInt64) async throws {
        _ = try await connectedClient().docSet(name, value: value, version: version)
    }
    func call(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        #if DEBUG
        if Self.isDemo { return try await demoCall(method) }
        #endif
        return try await connectedClient().call(method, params)
    }
    func toast(_ title: String, body: String? = nil, level: String = "info") {
        toast(title, body: body, level: level, address: nil, duration: nil)
    }
    func toast(_ title: String, body: String?, level: String, address: String?, duration: Double?) {
        toasts.append(Toast(title: title, body: body, level: level, address: address, core: address == nil ? nil : hello?.coreID, duration: duration))
        if toasts.count > 8 { toasts.removeFirst(toasts.count - 8) }
    }

    /// Pull-to-refresh: re-read the layout and terminal table on a healthy
    /// connection; reconnect only when there isn't one.
    func refresh() async {
        guard phase == .connected, let c = client else { reconnect(); return }
        reviews.refresh()
        let gen = generation
        // Terminals stay current through the event stream; the doc is the one worth re-reading.
        guard let d = try? await c.docGet(HerdrKit.Layout.docName), gen == generation else { return }
        applyDoc(d)
    }

    // MARK: Opening what was tapped

    /// Someone tapped a push, or an alert in the app: open its agent or review, wherever it is.
    func open(_ tap: PendingOpen) {
        stopAsking()
        tapInHand.take(tap)
        opening = nil
        listedMachines = nil
        taps += 1
        followTap()
    }

    /// Not before the app is in front: a push's tap comes a moment earlier, and a dial begun then
    /// would be replaced when `link` hears `.foreground`.
    private func followTap() {
        guard sceneActive else { return }
        settlePendingOpen()
        // Disconnected by hand, or not begun yet: the tap asks for the connection. A link that was only
        // suspended is `.idle` to the views too, but comes back by itself.
        if tapInHand.tap != nil, phase == .idle, link.state == .idle { reconnect() }
    }

    private func dropPendingOpen() {
        stopAsking()
        tapInHand.take(nil)
    }

    private func stopAsking() {
        tapInHand.stopAsking()
        settling?.cancel(); settling = nil
    }

    /// An answer counts only for the question last asked, on the connection it was asked on.
    /// One that comes while the app isn't in front is dropped too: `followTap` asks again.
    private func stillAsking(_ question: Int, _ core: String?) -> Bool {
        tapInHand.awaits(question) && sceneActive && phase == .connected && hello?.coreID == core
    }

    /// Takes the next step to the tapped agent. `PendingOpen.next` decides; this carries it out.
    private func settlePendingOpen() {
        guard sceneActive, let tap = tapInHand.tap else { return }
        stopAsking()
        let core = hello?.coreID, tapped = tap.card == nil ? "agent" : "review"
        switch tap.next(.init(machines: machines, active: activeMachineID, core: core, connected: phase == .connected,
                              stopped: stoppedByHand, terminals: Set(terminals.keys), listed: listedMachines,
                              cards: core.map { reviews.ids($0) } ?? [])) {
        case .open(let address):
            dropPendingOpen()
            opening = .terminal(address)
        case .review(let core, let card):
            // Its screen says so if it was deleted, or can't be loaded.
            dropPendingOpen()
            opening = .review(.init(core: core, card: card))
        case .missingCard(let core):
            // The list may be behind, or not read yet.
            let question = tapInHand.ask()
            settling = Task {
                let answered = await reviews.read()
                if !answered { await waitForLostLink() }
                guard stillAsking(question, core) else { return }
                if let id = reviews.ids(core).first(where: { ReviewCard.ref($0) == tap.card }) {
                    dropPendingOpen()
                    opening = .review(.init(core: core, card: id))
                } else if !answered {
                    giveUp("Couldn't open that review", "No answer from \(machineTitle). Tap it again.")
                } else if case .unreadable(let why) = reviews.list {
                    giveUp("Couldn't open that review", "This version can't read the reviews on \(machineTitle): \(why)")
                } else {
                    giveUp("That review is gone", "It isn't on \(machineTitle)'s list any more.")
                }
            }
        case .wait:
            break
        case .askForMachines:
            let question = tapInHand.ask()
            settling = Task {
                var reply = JSONValue.null, failure: Error?
                do { reply = try await call("machine.list", [:]) } catch { failure = error }
                if PendingOpen.lookup(failure) == .noAnswer { await waitForLostLink() }
                guard stillAsking(question, core) else { return }
                // Refused (an older core), or still no answer: go on with the saved machines alone.
                listedMachines = HerdrClient.listedMachines(reply)
                settlePendingOpen()
            }
        case .connect(let id):
            guard let m = machines.first(where: { $0.id == id }) else { return }
            listedMachines = nil
            connect(to: m)
        case .missing(let address):
            // Our list may be behind (just back from the background): ask the core itself.
            let question = tapInHand.ask()
            settling = Task {
                var failure: Error?
                do { _ = try await call("terminal.get", ["terminal": .string(address)]) } catch { failure = error }
                if PendingOpen.lookup(failure) == .noAnswer { await waitForLostLink() }
                guard stillAsking(question, core) else { return }
                let machine = AgentAddress(tap.address).machine ?? tap.name ?? machineName(of: address)
                switch PendingOpen.lookup(failure) {
                case .there:
                    dropPendingOpen()
                    opening = .terminal(address)
                case .gone:
                    giveUp("That agent is gone", "It isn't running on \(machine) any more.")
                case .unreachable:
                    giveUp("Couldn't open that agent", "\(machineTitle) can't reach \(machine) right now.")
                case .noAnswer:
                    giveUp("Couldn't open that agent", "No answer from \(machineTitle). Tap it again.")
                }
            }
        case .unidentified:
            giveUp("Couldn't open that \(tapped)", "\(machineTitle) doesn't say which machine it is. Updating herdr-core there may help.")
        case .unknownMachine(let unsure):
            let name = tap.name ?? "a machine Herdr doesn't know"
            giveUp("Can't open that \(tapped)", unsure
                ? "It's on \(name). Connect to that machine once, so Herdr knows it next time."
                : "It's on \(name), which isn't one of your machines here.")
        }
    }

    /// A call for a tap got no answer. If the link is dead, that shows within seconds; the change
    /// of `phase` cancels the caller, and the tap is decided again once it's back.
    private func waitForLostLink() async { try? await Task.sleep(for: .seconds(6)) }

    private func giveUp(_ title: String, _ body: String) {
        dropPendingOpen()
        toast(title, body: body, level: "warning", address: nil, duration: 8)
    }

    // MARK: - Connect pipeline

    private func currentMachine() -> MachineConfig? {
        machines.first { $0.id == activeMachineID } ?? machines.first
    }

    private func connectedClient() throws -> HerdrClient {
        guard let client, phase == .connected || client.isConnected else {
            throw HerdrError.notConnected
        }
        return client
    }

    // MARK: Carrying out what `link` decides

    private static let clock = ContinuousClock()
    private static let clockStart = clock.now
    /// Seconds that keep counting while the phone sleeps.
    private static var now: TimeInterval { (clock.now - clockStart) / .seconds(1) }

    private func send(_ event: ConnectionMachine.Event) {
        let before = link.state
        let effects = link.handle(event, at: Self.now)
        for e in effects { perform(e) }
        if !effects.isEmpty || link.state != before { showLinkState() }
    }

    private func perform(_ effect: ConnectionMachine.Effect) {
        switch effect {
        case .dial(let gen, let trigger):
            dial(gen, trigger)
        case .closeLink:
            closeLink()
        case .probe(let gen, let probe):
            let c = client
            Task { [weak self] in
                let alive = await c?.probe() ?? false
                guard let self, gen == self.generation else { return }
                if !alive { self.lastFailure = Failure(what: .dropped, network: self.network) }
                self.send(.probeFinished(gen, probe: probe, alive: alive))
            }
        case .checkTunnel:
            send(.tunnel(NetworkWatcher.tunnelUp()))
        case .startTimer(let id, let token, let after):
            linkTimers[id]?.cancel()
            if id == .retry { nextRetry = Date().addingTimeInterval(after) }
            if id == .grace, graceID == .invalid {
                graceID = UIApplication.shared.beginBackgroundTask(withName: "herdr.disconnect") { [weak self] in
                    MainActor.assumeIsolated { self?.endGrace() }
                }
            }
            linkTimers[id] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(after))
                guard !Task.isCancelled, let self else { return }
                self.send(.timer(id, token: token))
                if id == .grace { self.endGrace() }
            }
        case .cancelTimer(let id):
            linkTimers.removeValue(forKey: id)?.cancel()
            if id == .retry { nextRetry = nil }
            if id == .grace { endGrace() }
        }
    }

    private func endGrace() {
        guard graceID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(graceID)
        graceID = .invalid
    }

    /// `phase` is what the views know of `link`.
    private func showLinkState() {
        let next: ConnectionPhase
        switch link.state {
        case .idle, .suspended: next = .idle
        case .connected, .probing: next = .connected
        case .dialing: return       // `dial` and its steps set it
        case .offline: next = .failed(message(Failure(what: .noAnswer, network: network)))
        case .waiting, .paused, .needsUser:
            next = .failed(message(lastFailure ?? Failure(what: .dropped, network: network)))
        }
        connectStep = -1
        guard phase != next else { return }
        phase = next
        if next == .connected { settleKeyCalls() }      // the new snapshot may show what became of a key
    }

    private func message(_ f: Failure) -> String {
        guard let m = currentMachine() else { return "Not connected" }
        let at = f.address ?? m.addresses[0]
        return FailureMessage(failure: f.what, name: machineTitle, host: at.host, port: at.port, user: m.user,
                              network: f.network ?? network, retrying: link.retrying, detail: f.detail, otherKeys: f.otherKeys).text
    }

    private func target(for m: MachineConfig) -> ConnectionMachine.Target {
        // `reached` is newer than some installs: there, a pinned key plus a learned home say the same.
        let reached = defaults.string(forKey: "reached." + m.id.uuidString)
        let before = reached == nil && hostKeyFingerprint(m) != nil && defaults.string(forKey: "home." + m.id.uuidString) != nil
        return .init(id: "\(m.id) \(m.user)@\(m.addresses) \(m.usePassword)",
                     known: before || m.addresses.contains { "\($0)" == reached },
                     tailnet: m.addresses.contains { AddressKind($0.host) == .tailnet })
    }

    /// Where the last address that connected on this kind of network is kept.
    private func winnerKey(_ m: MachineConfig) -> String {
        "winner.\(network?.wifi == true ? "wifi" : network?.cellular == true ? "cellular" : "other")." + m.id.uuidString
    }
    private static func winnerKeys(_ id: UUID) -> [String] { ["wifi", "cellular", "other"].map { "winner.\($0)." + id.uuidString } }

    private func dialOrder(_ m: MachineConfig) -> [MachineAddress] {
        let last = defaults.string(forKey: winnerKey(m))
        return AddressRace.order(m.addresses, lastWinner: m.addresses.first { "\($0)" == last }, unlucky: unlucky,
                                 cellularOnly: network?.cellular == true && network?.wifi != true)
    }

    private func dial(_ gen: Int, _ trigger: ConnectionMachine.Trigger) {
        guard let m = currentMachine() else { return }
        closeLink()
        nextRetry = nil
        newKey = nil
        connectStep = 0
        if case .failed = phase, trigger != .user, trigger != .coldLaunch { quietDial = true } else { quietDial = false }
        let place = m.addresses.count > 1 ? machineTitle : m.host
        // Synchronously, so no frame shows the idle/failure screen before the task runs.
        if !quietDial { phase = .connecting(hello != nil ? "Reconnecting to \(place)" : "Opening SSH to \(place)") }
        let order = dialOrder(m)
        attempt = (connectionLog.begin(trigger, order, network: network, machine: m.id), Date())
        loggedThisLaunch = true
        saveLog()
        connectTask = Task { [weak self] in await self?.runConnect(m, order, gen: gen) }
    }

    private func step(_ s: String, _ index: Int, _ gen: Int) -> Bool {
        guard gen == generation, !Task.isCancelled else { return false }
        connectStep = index
        if !quietDial { phase = .connecting(s) }
        return true
    }

    private func runConnect(_ m: MachineConfig, _ order: [MachineAddress], gen: Int) async {
        guard gen == generation, !Task.isCancelled else { return }      // outdated before it began
        let auth: CitadelTransport.Auth
        do {
            if m.usePassword, let pw = KeyStore.password(for: m.id) { auth = .password(pw) } else { auth = .key(try KeyStore.signingKey()) }
        } catch {
            dialFailed(error, gen: gen); return
        }
        let rule: AddressRace.Rule
        // A key can't be stolen by logging in with it. A password can.
        if let known = pins.pin(of: m) ?? trusted[m.id] { rule = .pinned(known) } else if case .password = auth { rule = .askFirst } else { rule = .inOrder }
        let race = RaceTransport(order, rule: rule) { [weak self] address, check in
            Self.leg(to: address, user: m.user, auth: auth, check: check, onOpen: { [weak self] in
                let at = Date()
                Task { @MainActor in self?.loggedIn(gen: gen, at: at) }
            })
        }
        race.onEvent = { [weak self] e in
            let at = Date()
            Task { @MainActor in self?.note(e, gen: gen, at: at) }
        }
        self.race = race
        let c = HerdrClient(transport: race)
        c.onDisconnect = { [weak self] _ in self?.connectionLost(gen: gen) }
        c.onSuspect = { [weak self] in self?.send(.callTimedOut(gen)) }
        client = c
        do {
            let info = try await c.connect()
            guard gen == generation else { c.close(); return }
            mark(.hello, gen: gen)
            // Only now: whatever answered the first time runs herdr-core, so it's no stranger's box.
            // Also with a pin: it may have been forgotten while this attempt ran.
            if let w = race.winner {
                guard pins.save(w.key, for: m, at: w.address) else { throw WrongHostKey(shown: w.key) }
                keyConfirmed = m.id
                trusted[m.id] = nil
            }
            identify(info.coreID, at: m)
            hello = info
            diagnostics = ""

            guard step("Subscribing to events", 2, gen) else { return }
            let sub = try await c.subscribe()
            guard gen == generation else { return }
            wire(sub, gen: gen)
            absorbSnapshot(sub.snapshot)

            guard step("Reading the layout", 3, gen) else { return }
            let d = try await c.docGet(HerdrKit.Layout.docName)
            guard gen == generation else { return }
            applyDoc(d)

            // It may have dropped since that reply, while nobody was waiting for one.
            guard c.isConnected else { throw HerdrError.lost }
            hostKeyMismatch = false
            lastFailure = nil
            unlucky = nil
            defaults.set("\(m.addresses[0])", forKey: "reached." + m.id.uuidString)
            if m.addresses.count > 1, let w = race.winner { defaults.set("\(w.address)", forKey: winnerKey(m)) }
            mark(.ready, gen: gen)
            endAttempt(.connected)
            send(.dialSucceeded(gen))
            Task { [weak self] in await self?.learnHome(gen: gen) }
            reviews.refresh()
        } catch {
            guard gen == generation else { return }
            diagnostics = c.stderrText
            dialFailed(error, gen: gen)
        }
    }

    /// One address of a machine. `check` decides whether to log in there.
    private nonisolated static func leg(to a: MachineAddress, user: String, auth: CitadelTransport.Auth, check: @escaping RaceTransport.KeyCheck,
                                        onOpen: @escaping @Sendable () -> Void) -> ByteTransport {
        #if DEBUG
        if PlainTCPTransport.isOn { return PlainTCPTransport(host: a.host, port: a.port, checkKey: check) }
        #endif
        let t = CitadelTransport(host: a.host, port: a.port, user: user, auth: auth, checkKey: check)
        t.onOpen = onOpen
        return t
    }

    private func loggedIn(gen: Int, at: Date) {
        mark(.login, gen: gen, at: at)
        // SSH is up. Late if the core has already answered: never step back.
        guard connectStep == 0 else { return }
        _ = step("Starting herdr-core", 1, gen)
    }

    private func dialFailed(_ error: Error, gen: Int) {
        guard gen == generation else { return }
        var error = error, at = race?.winner?.address, otherKeys = OtherKeys()
        var silent: (address: MachineAddress, route: Int)?
        if let none = error as? RaceTransport.Failed {
            silent = AnswerProbe.subject(of: none.all).flatMap { a in race?.addresses.firstIndex(of: a).map { (a, $0) } }
            error = none.reason
            at = none.failure.address
            otherKeys = OtherKeys(none.all)
        }
        var what = error is KeyStore.KeyError ? .noKey : ConnectFailure(error)
        let steps = connectionLog.entries.last { $0.id == attempt?.id }?.steps.map(\.step) ?? []
        if what == .other || what == .dropped, let last = steps.last { what = last == .key ? .droppedAtLogin : .dropped }
        var detail = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        if let wrong = error as? WrongHostKey, let m = currentMachine() {
            detail = FailureMessage.changedKey(name: machineTitle, host: at?.host ?? m.host, was: hostKeyFingerprint(m) ?? "none", now: HostKeys.fingerprint(wrong.shown))
        }
        // On screen only: the log keeps to its own words.
        if diagnostics.isEmpty, [.other, .dropped, .droppedAtLogin].contains(what) { diagnostics = detail }
        hostKeyMismatch = what == .hostKeyChanged
        if !hostKeyMismatch, let m = currentMachine(), let key = race?.winner?.key, key == pins.pin(of: m) ?? trusted[m.id] { keyConfirmed = m.id } else { keyConfirmed = nil }
        if let new = error as? UntrustedHostKey, let m = currentMachine() {
            newKey = NewKey(machine: m.id, key: new.shown, address: at ?? m.addresses[0])
        }
        lastFailure = Failure(what: what, detail: detail, network: network, address: at, otherKeys: otherKeys)
        let ended = attempt
        attempt = nil
        // One address was chosen and then failed: the others weren't given a chance.
        let elsewhere = race?.hasOthers == true
        if elsewhere { unlucky = race?.winner?.address }
        send(.dialFailed(gen, retryable: what.retryable, atLogin: what == .droppedAtLogin, elsewhere: elsewhere))
        if what == .droppedAtLogin, link.state == .needsUser {
            lastFailure?.what = .hungUpAtLogin
            showLinkState()
        }
        if let ended {
            connectionLog.end(.failed(what), for: ended.id, after: Date().timeIntervalSince(ended.start),
                              retryIn: nextRetry.map { max(0, $0.timeIntervalSinceNow) })
            saveLog()
            if let silent { probeAnswer(silent.address, silent.route, entry: ended.id) }
        }
    }

    private func connectionLost(gen: Int) {
        // While connecting, runConnect's catch owns the error.
        guard gen == generation, link.state != .dialing else { return }
        lastFailure = Failure(what: .dropped, network: network)
        send(.linkLost(gen))
    }

    /// Closes the connection, or the attempt at one, quietly (no callbacks from it).
    private func closeLink() {
        stopAnswerProbe()
        endAttempt(.abandoned)
        connectTask?.cancel(); connectTask = nil
        teardownClient()
        alertsArmed = false
    }

    // MARK: Connection log

    private func mark(_ step: ConnectionLog.Step, gen: Int, at date: Date = Date()) {
        guard gen == generation, let a = attempt else { return }
        connectionLog.mark(step, for: a.id, after: date.timeIntervalSince(a.start))
    }

    private func note(_ e: RaceTransport.Event, gen: Int, at date: Date) {
        guard gen == generation, let a = attempt else { return }
        let after = date.timeIntervalSince(a.start)
        switch e {
        case .dialling(let i):
            connectionLog.dialled(i, for: a.id, after: after)
            if let to = race?.addresses[i] { logWay(to: to, i, entry: a.id) }
        case .won(let i):       // the machine showed its host key
            connectionLog.ended(i, .won, for: a.id, after: after)
            mark(.key, gen: gen, at: date)
            send(.dialAnswered(gen))
        case .failed(let i, let why): connectionLog.ended(i, .failed(why), for: a.id, after: after)
        }
    }

    private func endAttempt(_ outcome: ConnectionLog.Outcome) {
        guard let a = attempt else { return }
        attempt = nil
        connectionLog.end(outcome, for: a.id, after: Date().timeIntervalSince(a.start))
        saveLog()
    }

    /// How the address is dialled, in kinds: directly or not, by which way out, and what the system's
    /// lookup makes of it. Also when it works: that is how the log shows what the lookup would have
    /// done. Beside the attempt, which doesn't wait for it.
    private func logWay(to address: MachineAddress, _ route: Int, entry: Int) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if let direct = DialTarget.direct(address.host, port: address.port) {
                let from = direct.wayOut()
                Task { @MainActor in self?.connectionLog.dialledDirectly(route, from: from, for: entry); self?.saveLog() }
            }
            // Only an address can be translated, and a name's lookup can take long.
            guard DialTarget.literal(address.host, port: address.port) != nil else { return }
            let found = DialTarget.kinds(of: address.host, port: address.port)
            Task { @MainActor in self?.connectionLog.lookedUp(route, found, for: entry); self?.saveLog() }
        }
    }

    /// Does Network framework get an answer where our sockets got none? Only for the log: the retry
    /// is already scheduled, and ends this.
    private func probeAnswer(_ address: MachineAddress, _ route: Int, entry: Int) {
        stopAnswerProbe()
        guard sceneActive, attempt == nil, let probe = AnswerProbe(address) else { return }
        answerProbe = (probe, route, entry)
        probe.start { [weak self, weak probe] check in
            Task { @MainActor in
                guard let self, let probe, self.answerProbe?.probe === probe else { return }
                self.answerProbe = nil
                self.connectionLog.checked(check, route, for: entry)
                self.saveLog()
            }
        }
    }

    private func stopAnswerProbe() {
        guard let (probe, route, entry) = answerProbe else { return }
        answerProbe = nil
        connectionLog.checked(probe.stop(), route, for: entry)
        saveLog()
    }

    private func saveLog() {
        if let d = try? JSONEncoder().encode(connectionLog) { defaults.set(d, forKey: "connectionLog") }
    }

    private func teardownClient() {
        subscription?.onUpdate = nil; subscription?.onClose = nil; subscription?.onLost = nil
        subscription = nil
        if let c = client { c.onDisconnect = nil; c.close() }
        client = nil
        race = nil
    }

    func clearLiveState() {
        terminals = [:]; doc = LayoutDoc(value: .null, version: 0); spaces = []; hello = nil
        attentionState = AttentionTracker()
    }

    private func learnHome(gen: Int) async {
        guard let c = client,
              let r = try? await c.exec(argv: ["sh", "-c", "printf %s \"$HOME\""], timeout: 10),
              r.code == 0, gen == generation else { return }
        let h = String(decoding: r.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard h.hasPrefix("/"), h != home else { return }
        home = h
        if let id = activeMachineID { defaults.set(h, forKey: "home." + id.uuidString) }
    }

    // MARK: Events

    private func wire(_ sub: EventSubscription, gen: Int) {
        subscription = sub
        sub.onUpdate = { [weak self] u in
            guard let self, gen == self.generation else { return }
            self.apply(u)
        }
        sub.onClose = { [weak self] in
            // The core closed the events channel: subscribe again, then re-read the doc.
            guard let self, gen == self.generation, let c = self.client else { return }
            Task { [weak self] in
                guard let self else { return }
                do {
                    let s = try await c.subscribe()
                    guard gen == self.generation else { s.cancel(); return }
                    self.wire(s, gen: gen)
                    self.absorb(records: s.snapshot, alerts: true)
                    self.refreshDoc()
                    self.reviews.refresh()
                } catch {
                    self.connectionLost(gen: gen)
                }
            }
        }
    }

    /// The first snapshot after connecting: restore saved attention, no alerts.
    private func absorbSnapshot(_ records: [TerminalRecord]) {
        alertsArmed = false
        // In-memory state is newer than what's saved (reconnects); saved state covers launches.
        let saved = attentionState.agents.isEmpty ? loadAttention() : attentionState
        var fresh = AttentionTracker()
        fresh.restore(saved, current: records)
        attentionState = fresh
        absorb(records: records, alerts: false)
        alertsArmed = true
        scheduleAttentionSave()
    }

    private func apply(_ u: EventUpdate) {
        if u.pushed.terminals { absorb(records: u.terminals, alerts: alertsArmed && !u.pushed.missed) }
        if u.pushed.missed || u.pushed.docs.contains(where: { $0.name == HerdrKit.Layout.docName && $0.machine == nil && $0.version != doc.version }) {
            refreshDoc()
        }
        if u.pushed.missed || u.pushed.docs.contains(where: { $0.name == ReviewIndex.docName && $0.machine == nil }) { reviews.refresh() }
    }

    /// Replaces the terminal table (one observable write) and runs the seen
    /// state machine plus alerts for changed words.
    private func absorb(records: [TerminalRecord], alerts: Bool) {
        var next: [String: TerminalRecord] = [:]
        next.reserveCapacity(records.count)
        for r in records where !r.address.isEmpty { next[r.address] = r }
        if next != terminals { terminals = next; settleKeyCalls() }

        var tracker = attentionState
        let places = alerts ? paneIndex() : [:]
        for t in records where t.isLive {
            let known = tracker.agents[t.address] != nil
            let prev = tracker.agents[t.address]?.word
            let looking = isLooking(t.address)
            guard tracker.setWord(t.address, t.statusWord, looking: looking, turn: t.turn) else { continue }
            guard alerts, AttentionTracker.mayAlert(t, placed: places[t.address] != nil, known: known),
                  let alert = AttentionTracker.alert(prev: prev, new: t.statusWord, looking: looking) else { continue }
            raise(alert, for: t.address, place: places[t.address])
        }
        if sceneActive, let v = visibleTerminal { tracker.markSeen([v]) }
        tracker.prune(keeping: Set(records.lazy.filter(\.isLive).map(\.address)))
        if tracker != attentionState {
            attentionState = tracker
            scheduleAttentionSave()
        }
    }

    #if DEBUG
    /// Demo data: `record` changed, as an event would say.
    func demoEvent(_ record: TerminalRecord) {
        let old = Array(terminals.values)
        absorb(records: old, alerts: false)
        absorb(records: old.filter { $0.address != record.address } + [record], alerts: true)
    }
    #endif

    private func isLooking(_ address: String) -> Bool { sceneActive && visibleTerminal == address }

    private func markSeenVisible() {
        if let v = visibleTerminal { markSeen(v) }
    }

    private func raise(_ alert: AttentionTracker.Alert, for address: String, place: HerdrKit.Layout.PaneLocation?) {
        let name = displayName(of: address)
        var body: String?
        if let place, let s = spaces.first(where: { $0.id == place.space }),
           let ti = s.tabs.firstIndex(where: { $0.id == place.tab }) {
            body = "\(spaceName(s)) / \(tabName(s.tabs[ti], index: ti))"
        } else if let machine = AgentAddress(address).machine {
            body = "On \(machine)"
        }
        switch alert {
        case .blocked:
            toast("\(name) needs you", body: body, level: "blocked", address: address, duration: 12)
            Sounds.play("request")
            // RootView plays the warning haptic when its alertingCount rises.
        case .done:
            toast("\(name) finished", body: body, level: "done", address: address, duration: nil)
            Sounds.play("done")
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    // MARK: Doc

    private func applyDoc(_ d: LayoutDoc) {
        guard d != doc else { return }
        // Channel-0 replies can arrive out of order: never roll back within a connection.
        if docGeneration == generation, d.version < doc.version { return }
        docGeneration = generation
        doc = d
        let next = d.spaces
        if next != spaces { spaces = next }
        fixSelection()
    }

    /// Re-reads the doc; overlapping requests coalesce into one follow-up read.
    private func refreshDoc() {
        if docRefresh != nil { docRefreshAgain = true; return }
        let gen = generation
        docRefresh = Task { [weak self] in
            defer { self?.docRefresh = nil }
            repeat {
                guard let self, let c = self.client else { return }
                self.docRefreshAgain = false
                let d = try? await c.docGet(HerdrKit.Layout.docName)
                guard gen == self.generation else { return }
                // A failed read still honours a doc event that arrived meanwhile.
                if let d { self.applyDoc(d) }
            } while self?.docRefreshAgain == true
        }
    }

    /// CAS write of the layout doc: mutate the latest raw JSON, `doc.set` with
    /// its version; on conflict re-read, re-apply once, else give up with a toast.
    private func writeDoc(_ mutate: (JSONValue) throws -> JSONValue) async throws {
        let c = try connectedClient()
        var base = doc
        for attempt in 0..<2 {
            let value = try mutate(base.value)
            do {
                let v = try await c.docSet(HerdrKit.Layout.docName, value: value, version: base.version)
                applyDoc(LayoutDoc(value: value, version: v))
                return
            } catch let e as HerdrError where e.kind == "conflict" {
                base = try await c.docGet(HerdrKit.Layout.docName)
                applyDoc(base)
                if attempt == 1 {
                    toast("Layout changed elsewhere", body: "The other screen's layout is shown.", level: "warning")
                    throw e
                }
            }
        }
    }

    /// Runs the layout write that puts a just-started terminal on screen. If it
    /// fails (conflict twice, space deleted elsewhere, connection dropped), the
    /// terminal would keep running in no tab, where nobody can see or close it:
    /// kill it before passing the error on. Best effort: on a dead connection the
    /// kill can't be sent, and the terminal shows up under Other terminals.
    private func placeOrKill(_ addr: String, _ c: HerdrClient, _ place: () async throws -> Void) async throws {
        do {
            try await place()
        } catch {
            _ = try? await c.call("terminal.kill", ["terminal": .string(addr)], timeout: 15)
            throw error
        }
    }

    /// `terminal.run` with the herdr labels (SPEC §2): agents run inside the
    /// person's shell wrapper so the shell takes over when they exit.
    private func run(_ c: HerdrClient, argv: [String]?, task: String?, cwd: String, space: String, tab: String) async throws -> String {
        var argvOut: [String] = []
        if let argv, !argv.isEmpty {
            argvOut = ["sh", "-c", "\"$@\"; exec \"${SHELL:-sh}\" -i", "sh"] + argv
            if let task, !task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { argvOut.append(task) }
        }
        let r = try await c.call("terminal.run", [
            "argv": .array(argvOut.map { .string($0) }),
            "cwd": .string(cwd.isEmpty ? home : cwd),
            "env": ["TERM": "xterm-256color", "COLORTERM": "truecolor", "TERM_PROGRAM": "herdr"],
            "labels": ["herdr.space": .string(space), "herdr.tab": .string(tab)],
            "keep": true,
        ], timeout: 20)
        guard let addr = r["address"].string, !addr.isEmpty else {
            throw HerdrError(code: -32603, kind: "internal", message: "terminal.run returned no address")
        }
        return addr
    }

    /// The selected tab's first terminal's live folder, else the space folder, else home.
    private func startFolder(for space: SpaceRef) -> String {
        let tab = selectedTabBySpace[space.id].flatMap { id in space.tabs.first { $0.id == id } } ?? space.tabs.first
        // A folder on another machine says nothing about this one.
        if let addr = tab?.panes.compactMap(\.terminal).first, AgentAddress(addr).machine == nil, let cwd = terminals[addr]?.cwd, !cwd.isEmpty { return cwd }
        return space.folder.isEmpty ? home : space.folder
    }

    /// Keeps the selection pointing at things that exist.
    private func fixSelection() {
        guard !spaces.isEmpty else { return }
        if selectedSpaceID == nil || !spaces.contains(where: { $0.id == selectedSpaceID }) {
            selectedSpaceID = spaces.first?.id
        }
        var fixed = selectedTabBySpace
        for s in spaces {
            if let t = fixed[s.id], s.tabs.contains(where: { $0.id == t }) { continue }
            fixed[s.id] = s.tabs.first?.id
        }
        fixed = fixed.filter { k, _ in spaces.contains { $0.id == k } }
        if fixed != selectedTabBySpace { selectedTabBySpace = fixed }
    }

    /// address -> where its first pane is.
    private func paneIndex() -> [String: HerdrKit.Layout.PaneLocation] {
        var out: [String: HerdrKit.Layout.PaneLocation] = [:]
        for (si, s) in spaces.enumerated() {
            for (ti, t) in s.tabs.enumerated() {
                for p in t.panes {
                    if let addr = p.terminal, out[addr] == nil {
                        out[addr] = HerdrKit.Layout.PaneLocation(space: s.id, tab: t.id, pane: p.id, spaceIndex: si, tabIndex: ti)
                    }
                }
            }
        }
        return out
    }

    /// t2 < t10; machine-qualified addresses after local ones.
    static func addressOrder(_ a: String, _ b: String) -> Bool {
        a.localizedStandardCompare(b) == .orderedAscending
    }

    // MARK: Persistence

    private func persistMachines() {
        if Self.isDemoMode { return }
        guard machineList.save(machines) else { return }
        defaults.set(activeMachineID?.uuidString, forKey: "activeMachine")
    }

    private func loadMachines() {
        let active = defaults.string(forKey: "activeMachine").flatMap(UUID.init(uuidString:))
        machines = machineList.load()       // empty on first launch: onboarding asks for a machine
        machinesUnreadable = machineList.isUnreadable
        pins.adopt(machines)
        activeMachineID = machines.first { $0.id == active }?.id ?? machines.first?.id
    }

    private struct ViewState: Codable {
        var space: String?
        var tabs: [String: String]
    }

    private func loadMachineState() {
        guard let id = activeMachineID else { return }
        home = defaults.string(forKey: "home." + id.uuidString) ?? "~"
        restoringView = true
        defer { restoringView = false }
        if let d = defaults.data(forKey: "view." + id.uuidString), let v = try? JSONDecoder().decode(ViewState.self, from: d) {
            selectedSpaceID = v.space
            selectedTabBySpace = v.tabs
        } else {
            selectedSpaceID = nil
            selectedTabBySpace = [:]
        }
    }

    private func persistView() {
        guard !restoringView, let id = activeMachineID,
              let d = try? JSONEncoder().encode(ViewState(space: selectedSpaceID, tabs: selectedTabBySpace)) else { return }
        defaults.set(d, forKey: "view." + id.uuidString)
    }

    private func loadAttention() -> AttentionTracker {
        guard let id = activeMachineID, let d = defaults.data(forKey: "attention." + id.uuidString),
              let t = try? JSONDecoder().decode(AttentionTracker.self, from: d) else { return AttentionTracker() }
        return t
    }

    private func scheduleAttentionSave() {
        guard saveAttentionTask == nil else { return }
        let machine = activeMachineID
        saveAttentionTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            // Cancelled, or the machine changed: this state isn't the current machine's to save.
            guard let self, !Task.isCancelled else { return }
            self.saveAttentionTask = nil
            if self.activeMachineID == machine { self.saveAttentionNow() }
        }
    }

    /// Saves now and drops the pending save (before switching machines).
    private func flushAttentionSave() {
        saveAttentionTask?.cancel(); saveAttentionTask = nil
        saveAttentionNow()
    }

    private func saveAttentionNow() {
        guard let id = activeMachineID, let d = try? JSONEncoder().encode(attentionState) else { return }
        defaults.set(d, forKey: "attention." + id.uuidString)
    }
}
