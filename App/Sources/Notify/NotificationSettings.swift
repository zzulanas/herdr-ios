import SwiftUI
import UniformTypeIdentifiers
import HerdrKit

/// Settings → Notifications: permission, this phone's registration, and the
/// notifier on the box (install with your APNs key, test, status).
/// The setup sheet is presented by the Form this sits in: a modifier on a
/// Section lands on each of its rows, and rows presenting one sheet together
/// close it, and Settings, right away.
struct NotificationSection: View {
    @Environment(AppStore.self) private var store
    @State private var push = Push.shared
    @State private var check = NotifierCheck()
    private var notifier: NotifierCheck.State { check.state }
    @Binding var showSetup: Bool
    @State private var testing = false
    @State private var confirmUpdate = false
    @State private var updating = false
    /// With the core it happened on: the machine may change meanwhile.
    @State private var updateError: (core: String?, text: String)?

    private var isInstalled: Bool { [.noKey, .stopped, .running].contains(notifier) }

    var body: some View {
        Section {
            row("Permission", value: permissionText, ok: push.authorization == .authorized)
                .task(id: store.phase) {        // on one row: on the Section it would run for each
                    await push.refreshAuthorization()
                    if store.phase == .connected { await push.upload(to: store) }
                }
            row("This phone", value: push.registered(on: store.activeMachine) ? "Registered on \(store.machineTitle)" : (push.token == nil ? "No push token yet" : "Not registered"),
                ok: push.registered(on: store.activeMachine))
            row("Notifier on \(store.machineTitle)", value: notifierText, ok: notifier == .running)
                .onChange(of: store.phase == .connected, initial: true) { check.start(store) }
            if isInstalled {
                row("Notifier version", value: check.version?.description ?? "Unknown", ok: false)
                if updating || NotifierVersion.offersUpdate(installed: check.version, bundled: NotifierInstaller.bundled) {
                    Button { confirmUpdate = true } label: {
                        HStack { Text("Update on \(store.machineTitle)…"); if updating { Spacer(); ProgressView() } }
                    }
                    .disabled(updating || store.phase != .connected)
                    .confirmationDialog("Update the notifier on \(store.machineTitle)?", isPresented: $confirmUpdate, titleVisibility: .visible) {
                        Button("Update") { update() }
                    } message: {
                        Text("Replaces the script with version \(NotifierInstaller.bundled?.description ?? "") and restarts it. Your key and settings stay.")
                    }
                }
                if let updateError, updateError.core == store.hello?.coreID {
                    Label(updateError.text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(HC.blocked).font(HF.ui(13.5))
                }
            }
            if push.authorization == .denied {
                Button("Allow in iOS Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                }
            } else if push.authorization == .notDetermined {
                Button("Allow notifications") { Task { await push.requestIfNeeded(); await push.upload(to: store) } }
            }
            if notifier == .checkFailed {
                Button("Check again") { check.start(store) }
            }
            Button(notifier == .running ? "Reinstall on \(store.machineTitle)…" : "Set up on \(store.machineTitle)…") { showSetup = true }
                .disabled(store.phase != .connected)
                .onChange(of: showSetup) { _, open in if !open { check.start(store) } }
            if notifier == .running {
                Button { test() } label: {
                    HStack { Text("Send a test notification"); if testing { Spacer(); ProgressView() } }
                }
                .disabled(testing || !push.registered(on: store.activeMachine))
            }
        } header: {
            Text.formNote("Notifications")
        } footer: {
            Text.formNote("\(store.machineTitle) sends the notifications: it pushes to Apple directly when an agent needs you or finishes, so they arrive even when Herdr is closed.")
        }
    }

    private var permissionText: String {
        switch push.authorization {
        case .authorized, .provisional, .ephemeral: "Allowed"
        case .denied: "Off"
        default: "Not asked"
        }
    }

    private var notifierText: String {
        switch notifier {
        case .unknown: store.phase == .connected ? "Checking…" : "Not connected"
        case .checkFailed: "Couldn't check"
        case .notInstalled: "Not set up"
        case .noKey: "Needs an APNs key"
        case .stopped: "Installed, not running"
        case .running: "Running"
        }
    }

    private func row(_ title: String, value: String, ok: Bool) -> some View {
        SideBySide(spacing: 4) {
            Text(title).font(HF.ui(15.5)).foregroundStyle(HC.fg).frame(maxWidth: .infinity, alignment: .leading)
            Text(value).font(HF.ui(14)).foregroundStyle(ok ? HC.done : HC.muted).multilineTextAlignment(.trailing)
        }
    }

    private func update() {
        updating = true
        updateError = nil
        let box = NotifierInstaller(store: store), core = store.hello?.coreID
        Task {
            do {
                try await box.putScript()
                try await box.restart()
            } catch {
                updateError = (core, "Update failed: \(error.localizedDescription)")
            }
            await check.start(store)?.value
            updating = false
        }
    }

    private func test() {
        testing = true
        Task {
            await push.upload(to: store, force: true)
            let r = try? await store.exec(argv: ["sh", "-c", #"python3 "$HOME/.config/herdr-ios/herdr-notify.py" --test"#], cwd: nil, on: nil, timeout: 30, input: nil)
            testing = false
            if r?.code == 0 {
                store.toast("Test sent", body: "It should arrive in a few seconds. Lock the phone to see it as a notification.", level: "success")
            } else {
                let err = r.map { String(decoding: $0.stderr + $0.stdout, as: UTF8.self) } ?? "Not connected"
                store.toast("Test failed", body: String(err.suffix(200)), level: "error")
            }
        }
    }
}

/// Asks the box whether the notifier runs there. It owns its task, so no row coming or
/// going can end a check, and it waits for nothing else. One at a time: only a check that
/// a newer one replaced ends without a result.
@MainActor @Observable
final class NotifierCheck {
    enum State: Equatable { case unknown, checkFailed, notInstalled, noKey, stopped, running }
    /// `unknown` while connected means a check is running.
    private(set) var state = State.unknown
    /// The installed script's; nil when it has none (from before 2.0.0). Read by the same check.
    private(set) var version: NotifierVersion?
    @ObservationIgnored private var task: Task<Void, Never>?

    @discardableResult
    func start(_ store: AppStore) -> Task<Void, Never>? {
        task?.cancel()
        task = nil
        if state == .checkFailed || store.phase != .connected { state = .unknown }
        guard store.phase == .connected else { return nil }
        task = Task { [weak self] in
            let (result, version) = await Self.ask(store)
            guard !Task.isCancelled else { return }
            self?.version = version
            self?.state = store.phase == .connected ? result : .unknown
        }
        return task
    }

    private static func ask(_ store: AppStore) async -> (State, NotifierVersion?) {
        // The version is read, never asked for: a script from before 2.0.0 ignores --version and runs.
        // `[h]` and `$n.py` keep pgrep from finding this very shell by its command line.
        let script = #"d="$HOME/.config/herdr-ios"; n=herdr-notify; [ -f "$d/$n.py" ] || { echo none; exit 0; }; if [ ! -f "$d/apns.json" ]; then echo nokey; elif systemctl --user is-active --quiet herdr-notify 2>/dev/null || pgrep -f "[h]erdr-notify\.py" >/dev/null; then echo running; else echo stopped; fi; grep '^VERSION' "$d/$n.py" || :"#
        guard let r = try? await store.exec(argv: ["sh", "-c", script], cwd: nil, on: nil, timeout: 10, input: nil),
              r.code == 0, !r.timedOut else { return (.checkFailed, nil) }
        let out = String(decoding: r.stdout, as: UTF8.self)
        let state: State = switch out.split(whereSeparator: \.isNewline).first {
        case "running": .running
        case "stopped": .stopped
        case "nokey": .noKey
        default: .notInstalled
        }
        return (state, NotifierVersion(script: out))
    }
}

/// Installs herdr-notify on the box with the person's APNs key.
struct NotifierSetup: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var keyID = APNsKeyID()
    @State private var teamID = Push.shared.teamID ?? ""
    @State private var keyPEM: String?
    @State private var keyName: String?
    @State private var picking = false
    @State private var step: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { picking = true } label: {
                        HStack {
                            Label(keyName ?? "Choose AuthKey_….p8", systemImage: "key")
                            Spacer()
                            if keyPEM != nil { Image(systemName: "checkmark").foregroundStyle(HC.done) }
                        }
                    }
                    TextField("Key ID", text: $keyID.text, prompt: .placeholder("Key ID"))
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .font(HF.mono(15))
                    TextField("Team ID", text: $teamID, prompt: .placeholder("Team ID"))
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .font(HF.mono(15))
                } header: {
                    Text.formNote("APNs key")
                } footer: {
                    Text.formNote("Create one at developer.apple.com → Certificates, IDs & Profiles → Keys, with Apple Push Notifications service enabled. It's stored only on \(store.machineTitle) (~/.config/herdr-ios, readable by you alone).")
                }
                Section {
                    Button { install() } label: {
                        HStack {
                            Text("Install on \(store.machineTitle)")
                            if let step { Spacer(); Text(step).foregroundStyle(HC.muted); ProgressView() }
                        }
                    }
                    .disabled(!canInstall)
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(HC.blocked).font(HF.ui(13.5))
                    }
                } footer: {
                    Text.formNote("Copies herdr-notify (a short Python script) to \(store.machineTitle), runs it as a systemd user service, and sends a test notification.")
                }
            }
            .navigationTitle("Notifications")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } } }
            .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(filenameExtension: "p8") ?? .data, .data]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let text = try? String(contentsOf: url, encoding: .utf8), text.contains("BEGIN PRIVATE KEY") else {
                    error = "That file isn't an APNs .p8 key."; return
                }
                keyPEM = text; keyName = url.lastPathComponent; error = nil
                keyID.choseFile(named: url.lastPathComponent)
            }
        }
    }

    private var canInstall: Bool {
        step == nil && keyPEM != nil && keyID.text.count == 10 && teamID.count == 10 && store.phase == .connected
    }

    private func install() {
        guard let keyPEM else { return }
        let box = NotifierInstaller(store: store)
        error = nil
        let apns: [String: Any] = ["key_id": keyID.text, "team_id": teamID, "bundle_id": Bundle.main.bundleIdentifier ?? "",
                                   "key_path": "~/.config/herdr-ios/AuthKey.p8"]
        let unit = """
        [Unit]
        Description=Herdr for iOS push notifications
        After=network-online.target

        [Service]
        ExecStart=/usr/bin/env python3 %h/.config/herdr-ios/herdr-notify.py
        Restart=always
        RestartSec=5

        [Install]
        WantedBy=default.target

        """
        Task {
            do {
                step = "Key"
                try await box.put("AuthKey.p8", Data(keyPEM.utf8), mode: "600")
                step = "Config"
                try await box.put("apns.json", try JSONSerialization.data(withJSONObject: apns, options: [.prettyPrinted, .sortedKeys]), mode: "600")
                step = "Script"
                try await box.putScript()
                step = "Service"
                try await box.sh(#"mkdir -p "$HOME/.config/systemd/user" && cat > "$HOME/.config/systemd/user/herdr-notify.service""#, input: Data(unit.utf8))
                try await box.restart()
                step = "Test"
                await Push.shared.upload(to: store, force: true)
                try await box.sh(#"python3 "$HOME/.config/herdr-ios/herdr-notify.py" --test"#)
                step = nil
                store.toast("Notifications are on", body: "A test notification is on its way.", level: "success")
                dismiss()
            } catch {
                self.error = "\(step ?? "Install") failed: \(error.localizedDescription)"
                step = nil
            }
        }
    }
}

/// Puts the notifier's files on the connected box. All steps go to the box it was made for.
@MainActor
struct NotifierInstaller {
    let store: AppStore
    let core: String?
    init(store: AppStore) { self.store = store; core = store.hello?.coreID }

    static let script: Data? = Bundle.main.url(forResource: "herdr-notify", withExtension: "py").flatMap { try? Data(contentsOf: $0) }
    /// The version this app would install; nil if its script doesn't say.
    static var bundled: NotifierVersion? {
        #if DEBUG
        if AppStore.isDemo, let v = ProcessInfo.processInfo.environment["HERDR_DEBUG_NOTIFIER_BUNDLED"] { return NotifierVersion(script: v) }
        #endif
        return script.flatMap { NotifierVersion(script: String(decoding: $0, as: UTF8.self)) }
    }

    func putScript() async throws {
        guard let script = Self.script else { throw HerdrError(message: "The notifier script is missing from the app") }
        try await put("herdr-notify.py", script, mode: "755")
    }

    /// The `[h]` and `$n.py` keep pkill from finding this very shell by its command line.
    func restart() async throws {
        try await sh(#"if systemctl --user show-environment >/dev/null 2>&1; then systemctl --user daemon-reload && systemctl --user enable herdr-notify >/dev/null 2>&1; systemctl --user restart herdr-notify; else n=herdr-notify; pkill -f "[h]erdr-notify\.py"; nohup python3 "$HOME/.config/herdr-ios/$n.py" >"$HOME/.config/herdr-ios/notify.log" 2>&1 & fi"#)
    }

    func put(_ name: String, _ data: Data, mode: String) async throws {
        try await sh(#"d="$HOME/.config/herdr-ios"; mkdir -p "$d" && chmod 700 "$d" && (umask 077; cat > "$d/$1.new") && chmod "$2" "$d/$1.new" && mv -f "$d/$1.new" "$d/$1""#, args: [name, mode], input: data)
    }

    func sh(_ script: String, args: [String] = [], input: Data? = nil) async throws {
        guard store.hello?.coreID == core else { throw HerdrError(message: "Another machine is connected now") }
        let r = try await store.exec(argv: ["sh", "-c", script, "sh"] + args, cwd: nil, on: nil, timeout: 30, input: input)
        guard r.code == 0 else {
            let msg = String(decoding: r.stderr + r.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw HerdrError(message: msg.isEmpty ? "exit \(r.code.map(String.init) ?? "signal")" : String(msg.suffix(300)))
        }
    }
}
