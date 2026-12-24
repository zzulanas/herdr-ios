import SwiftUI
import UIKit
import HerdrKit

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("terminalFontSize") private var fontSize = 13.0
    @State private var editing: MachineConfig?
    @State private var confirmForget: MachineConfig?
    @State private var confirmRemove: MachineConfig?
    @State private var showNotifierSetup = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(store.machines) { m in
                        Button { editing = m } label: { HStack(spacing: 12) {
                            Image(systemName: "server.rack").font(.system(size: 17)).foregroundStyle(HC.muted).frame(width: 22).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.label).font(HF.ui(15.5, .medium)).foregroundStyle(HC.fg)
                                Text(verbatim: m.places).font(HF.mono(11.5)).foregroundStyle(HC.dim)
                            }
                            Spacer()
                            if m.id == store.activeMachine?.id { ConnectionDot(phase: store.phase) }
                        }.contentShape(.rect) }
                        .accessibilityHint("Edits the machine")
                        .swipeActions {
                            // Without the role when it asks first: that one takes the row away at once.
                            let asks = store.pushesOutlive(m)
                            Button("Remove", role: asks ? nil : .destructive) { if asks { confirmRemove = m } else { store.removeMachine(m.id) } }
                                .tint(HC.blockedUnderWhite)
                            if m.id != store.activeMachine?.id || store.phase != .connected {
                                Button("Connect") { store.connect(to: m) }.tint(HC.accentUnderWhite)
                            }
                        }
                    }
                    Button { editing = MachineConfig(label: "", host: "", user: "") } label: {
                        // Not a Label: at the largest text that wraps under its icon.
                        HStack(spacing: 12) {
                            Image(systemName: "plus").font(.system(size: 17)).frame(width: 22).accessibilityHidden(true)
                            Text("Add machine")
                        }
                    }
                    if store.phase == .connected {
                        Button(role: .destructive) { store.disconnect() } label: { Text.destructive("Disconnect") }
                    } else if store.activeMachine != nil {
                        Button("Reconnect") { store.reconnect() }
                    }
                    if let m = store.activeMachine, let fp = store.hostKeyFingerprint(m) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Host key").font(HF.ui(13, .medium)).foregroundStyle(HC.muted)
                            Text(fp).font(HF.mono(11)).foregroundStyle(HC.fg).textSelection(.enabled)
                        }
                        ForEach(store.connectionLog.otherKeys(of: m.id), id: \.self) { host in
                            Text("\(host) showed another host key. No login was sent there, but someone may be intercepting connections to it.")
                                .font(HF.ui(13)).foregroundStyle(HC.blocked)
                        }
                        if store.mayForgetHostKey(m) { Button(role: .destructive) { confirmForget = m } label: { Text.destructive("Forget host key") } }
                    }
                    NavigationLink("Connection log") { ConnectionLogScreen() }
                } header: { Text.formNote("Machines") }
                .confirmationDialog("Forget the host key?", isPresented: Binding(get: { confirmForget != nil }, set: { if !$0 { confirmForget = nil } }),
                                    titleVisibility: .visible, presenting: confirmForget) { m in
                    Button("Forget", role: .destructive) { store.forgetHostKey(m); if store.phase != .connected { store.reconnect() } }
                } message: { m in
                    Text("Only after \(m.label) was reinstalled. The next key it presents will be trusted and pinned.")
                }

                NotificationSection(showSetup: $showNotifierSetup)

                Section {
                    Picker("Theme", selection: $appearance) {
                        Text("System").tag("system")
                        Text("Graphite (dark)").tag("dark")
                        Text("Paper (light)").tag("light")
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Stepper(value: $fontSize, in: 9...20, step: 1) {
                            SideBySide(spacing: 4) {
                                Text("Terminal text").frame(maxWidth: .infinity, alignment: .leading)
                                Text("\(Int(fontSize)) pt").foregroundStyle(HC.muted).monospacedDigit()
                            }
                        }
                        Text("The quick brown fox → 0123 {}[]")
                            .font(HF.mono(fontSize))
                            .foregroundStyle(HC.fg)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                    }
                    Text("Terminals mirror the desktop's size and scale down to fit (min 7 pt). Pinch to zoom; use Fit to phone in a terminal's menu to resize the program instead.")
                        .font(HF.ui(12.5)).foregroundStyle(HC.dim)
                } header: { Text.formNote("Appearance") }

                ModSettingsView()

                Section {
                    about("Herdr for iOS", appVersion)
                    if let h = store.hello {
                        about("Core", h.coreName)
                        about("herdr-core", h.version)
                        about("Core id", String(h.coreID.prefix(12)))
                    } else {
                        about("Core", "Not connected")
                    }
                    NavigationLink("Licenses") { LicensesView() }
                } header: { Text.formNote("About") }
            }
            .scrollContentBackground(.hidden)
            .background(HC.canvas)
            .font(HF.ui(15.5))
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() }.herdrProminent() }
            }
            .alert("Remove \(confirmRemove?.label ?? "")?", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }),
                   presenting: confirmRemove) { m in
                Button("Remove", role: .destructive) { store.removeMachine(m.id) }
                Button("Cancel", role: .cancel) {}
            } message: { m in
                Text(AppStore.pushesGoOn(m.label))
            }
            .sheet(isPresented: $showNotifierSetup) { NotifierSetup() }
            .sheet(item: $editing) { m in
                NavigationStack {
                    ScrollView { MachineForm(machine: m).padding(16) }
                        .background(HC.canvas)
                        .navigationTitle(m.host.isEmpty ? "Add machine" : m.label)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { editing = nil } } }
                }
            }
        }
        .presentationDragIndicator(.visible)
    }

    private func about(_ title: String, _ value: String) -> some View {
        LabeledContent(title) { Text(value).foregroundStyle(HC.muted) }
    }

    private var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }
}

struct LicensesView: View {
    private struct Entry: Identifiable { var id: String { title }; var title: String; var text: String }

    private var entries: [Entry] {
        func file(_ name: String, _ ext: String) -> String? {
            Bundle.main.url(forResource: name, withExtension: ext).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        }
        func asset(_ name: String) -> String? {
            NSDataAsset(name: name).flatMap { String(data: $0.data, encoding: .utf8) }
        }
        return [
            file("OFL", "txt").map { Entry(title: "Geist (SIL OFL 1.1)", text: $0) },
            file("OFL-JetBrainsMono", "txt").map { Entry(title: "JetBrains Mono (SIL OFL 1.1)", text: $0) },
            file("LICENSE-SymbolsNerdFont", "txt").map { Entry(title: "Symbols Nerd Font (MIT)", text: $0) },
            asset("License-Lucide").map { Entry(title: "Lucide icons (ISC)", text: $0) },
            asset("License-LobeHub").map { Entry(title: "LobeHub icons (MIT)", text: $0) },
            Entry(title: "Brand marks", text: "Brand icons from Simple Icons (CC0 1.0). Agent and brand marks are trademarks of their owners."),
            Entry(title: "SwiftTerm (MIT)", text: "SwiftTerm by Miguel de Icaza. https://github.com/migueldeicaza/SwiftTerm"),
            Entry(title: "Citadel (MIT)", text: "Citadel by Orlandos. https://github.com/orlandos-nl/Citadel"),
        ].compactMap { $0 }
    }

    var body: some View {
        List(entries) { e in
            NavigationLink(e.title) {
                ScrollView {
                    Text(e.text).font(HF.mono(11.5)).foregroundStyle(HC.muted).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                }
                .background(HC.canvas)
                .navigationTitle(e.title)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .scrollContentBackground(.hidden)
        .background(HC.canvas)
        .navigationTitle("Licenses")
    }
}
