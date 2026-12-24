import SwiftUI
import HerdrKit

// MARK: Onboarding

struct OnboardingView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 12) {
                        Image("HerdrMark").resizable().frame(width: 64, height: 64)
                            .clipShape(.rect(cornerRadius: 15))
                        Text("Herdr").font(HF.ui(30, .semibold, relativeTo: .largeTitle)).foregroundStyle(HC.fg)
                        Text("Your agents and terminals, from your pocket.\nConnect to a machine running herdr-core.")
                            .font(HF.ui(15)).foregroundStyle(HC.muted).multilineTextAlignment(.center)
                    }
                    .padding(.top, 24)

                    if store.machinesUnreadable {
                        Label("This version of Herdr can't read your saved machines. A copy stays on this phone. Updating Herdr may bring them back; adding a machine here starts a new list.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(HF.ui(14)).foregroundStyle(HC.blocked)
                            .accessibilityIdentifier("machines-unreadable")
                    }

                    MachineForm(machine: store.machines.first ?? MachineConfig(), isFirstRun: true)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 40)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(HC.canvas)
        }
    }
}

/// Add / edit a machine. Shows the app's public key with a copyable install line.
struct MachineForm: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var machine: MachineConfig
    var isFirstRun = false
    /// Tells the presenter that closing the form would lose something.
    var edited: Binding<Bool> = .constant(false)
    @State private var original: MachineConfig?
    @State private var password = ""
    @State private var portText = ""
    /// The second address: a host, or host:port when its port isn't the first one's.
    @State private var other = ""
    @State private var badPort = false
    @State private var badOther = false
    @State private var copied: String?
    @State private var confirmForget = false
    @State private var forgotten = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var labelWidth = 84.0
    @ScaledMetric(relativeTo: .body) private var wideLabelWidth = 108.0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(title: "Machine")
            VStack(spacing: 0) {
                field("Name", text: $machine.label, prompt: "my-box")
                divider
                field("Host", text: $machine.host, prompt: "box.example.com or 100.64.0.10", keyboard: .URL)
                divider
                field("Other address", text: $other, prompt: "Optional", keyboard: .URL, wide: true)
                divider
                field("Port", text: $portText, prompt: "22", keyboard: .numberPad)
                divider
                field("User", text: $machine.user, prompt: "username")
                divider
                Toggle(isOn: $machine.usePassword.animation(.smooth)) {
                    Text("Use a password").font(HF.ui(15.5)).foregroundStyle(HC.fg)
                }
                .padding(.horizontal, 14).frame(minHeight: HM.rowHeight)
                if machine.usePassword {
                    divider
                    SideBySide(spacing: 8) {
                        fieldLabel("Password")
                        SecureField("Password", text: $password, prompt: .placeholder("Stored in the Keychain"))
                            .font(HF.ui(15.5)).textContentType(.password).accessibilityLabel("Password")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 6).frame(minHeight: HM.rowHeight)
                }
            }
            .herdrCard()

            Text("If the machine has another address, for example one at home and one over Tailscale, Herdr uses whichever answers.")
                .font(HF.ui(12.5)).foregroundStyle(HC.dim)
                .padding(.top, 10).padding(.horizontal, 6)

            if !machine.usePassword { keySection }
            hostKeySection

            if badPort || badOther {
                Label(badPort ? "Port must be a number from 1 to 65535." : "The other address must be a host, or host:port.", systemImage: "exclamationmark.triangle.fill")
                    .font(HF.ui(14)).foregroundStyle(HC.blocked)
                    .padding(.top, 18).padding(.horizontal, 6)
            }

            Button(action: connect) {
                Text(isFirstRun ? "Connect" : "Save and connect")
                    .font(HF.ui(16.5, .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .herdrProminent()
            .controlSize(.large)
            .disabled(machine.host.trimmingCharacters(in: .whitespaces).isEmpty || machine.user.isEmpty)
            .padding(.top, 22)
        }
        .onAppear { portText = String(machine.port); other = otherText(of: machine); original = machine }
        .onChange(of: portText) { badPort = false }
        .onChange(of: other) { badOther = false }
        .onChange(of: hasEdits) { _, e in edited.wrappedValue = e }
    }

    private var hasEdits: Bool {
        guard let original else { return false }
        return machine != original || portText != String(original.port) || other != otherText(of: original) || !password.isEmpty
    }

    private func otherText(of m: MachineConfig) -> String { m.otherAddresses.first?.text(besidePort: m.port) ?? "" }

    @ViewBuilder private var keySection: some View {
        let key = store.publicKeyLine()
        SectionLabel(title: "This device's key")
        VStack(alignment: .leading, spacing: 12) {
            Text("Add this line to ~/.ssh/authorized_keys on \(machine.label.isEmpty ? "the machine" : machine.label):")
                .font(HF.ui(14)).foregroundStyle(HC.muted)
            Text(key.isEmpty ? "Generating key…" : key)
                .font(HF.mono(11.5))
                .foregroundStyle(HC.fg)
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(HC.canvas, in: .rect(cornerRadius: 8))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { copyButtons(key); Spacer(minLength: 0); shareButton(key) }
                VStack(alignment: .leading, spacing: 10) { copyButtons(key); shareButton(key) }
            }
            .buttonStyle(.glass)
            .font(HF.ui(14, .medium))
            .disabled(key.isEmpty)
            Text("The command appends the key with the right permissions:")
                .font(HF.ui(12.5)).foregroundStyle(HC.dim)
            Text(installLine(key.isEmpty ? "ssh-ed25519 AAAA… herdr-ios" : key))
                .font(HF.mono(10.5)).foregroundStyle(HC.muted).textSelection(.enabled)
        }
        .padding(14)
        .herdrCard()
    }

    /// The way out after a reinstall, also when Herdr goes on trying because another machine
    /// answered at a home address. Not when the machine has just shown this very key.
    @ViewBuilder private var hostKeySection: some View {
        if forgotten {
            Text("Host key forgotten. The next key it presents will be pinned.")
                .font(HF.ui(13)).foregroundStyle(HC.muted)
                .padding(.top, 18).padding(.horizontal, 6)
        } else if store.mayForgetHostKey(machine), let pinned = store.hostKeyFingerprint(machine) {
            SectionLabel(title: "Host key")
            VStack(alignment: .leading, spacing: 12) {
                Text(pinned).font(HF.mono(11.5)).foregroundStyle(HC.fg).textSelection(.enabled)
                Button(role: .destructive) { confirmForget = true } label: { Label("Forget host key", systemImage: "key.slash").touchLabel() }
                    .buttonStyle(.glass)
                    .font(HF.ui(14, .medium))
                    .accessibilityIdentifier("form-forget-host-key")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .herdrCard()
            .confirmationDialog("Forget \(original?.label ?? machine.label)'s host key?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget", role: .destructive) { store.forgetHostKey(machine); forgotten = true }
            } message: {
                Text("Only do this if \(original?.label ?? machine.label) was reinstalled; the next key it presents will be trusted. Otherwise someone may be intercepting the connection.")
            }
        }
    }

    @ViewBuilder private func copyButtons(_ key: String) -> some View {
        Button { copy(key, as: "key") } label: {
            Label(copied == "key" ? "Copied" : "Copy key", systemImage: copied == "key" ? "checkmark" : "doc.on.doc").touchLabel()
        }
        Button { copy(installLine(key), as: "line") } label: {
            Label(copied == "line" ? "Copied" : "Copy command", systemImage: copied == "line" ? "checkmark" : "terminal").touchLabel()
        }
    }

    private func shareButton(_ key: String) -> some View {
        ShareLink(item: key) { Image(systemName: "square.and.arrow.up").touchLabel().accessibilityLabel("Share key") }
    }

    private func installLine(_ key: String) -> String {
        "mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '\(key)' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
    }

    private func copy(_ s: String, as tag: String) {
        UIPasteboard.general.string = s
        withAnimation { copied = tag }
        Task { try? await Task.sleep(for: .seconds(2)); withAnimation { if copied == tag { copied = nil } } }
    }

    private func connect() {
        let port = portText.trimmingCharacters(in: .whitespaces)
        guard let number = port.isEmpty ? 22 : Int(port), (1...65535).contains(number) else { badPort = true; return }
        var m = machine
        m.host = m.host.trimmingCharacters(in: .whitespaces)
        m.user = m.user.trimmingCharacters(in: .whitespaces)
        if m.label.trimmingCharacters(in: .whitespaces).isEmpty { m.label = m.host }
        m.port = number
        let text = other.trimmingCharacters(in: .whitespaces)
        // Left as it was, it keeps its port when the first address gets another one.
        let same = original.flatMap { text == otherText(of: $0) ? $0.otherAddresses.first : nil }
        let second = same ?? MachineAddress(text, defaultPort: number)
        guard text.isEmpty || second != nil else { badOther = true; return }
        m.otherAddresses = (second.map { [$0] } ?? []) + m.otherAddresses.dropFirst()
        store.saveMachine(m, password: m.usePassword && !password.isEmpty ? password : nil)
        store.connect(to: m)
        dismiss()
    }

    private var divider: some View {
        Rectangle().fill(HC.border).frame(height: HM.hairline).padding(.leading, 14)
    }

    private func field(_ label: String, text: Binding<String>, prompt: String, keyboard: UIKeyboardType = .default, wide: Bool = false) -> some View {
        SideBySide(spacing: 8) {
            fieldLabel(label, wide: wide)
            TextField(label, text: text, prompt: .placeholder(prompt))
                .font(HF.ui(15.5))
                .foregroundStyle(HC.fg)
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel(label)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(minHeight: HM.rowHeight)
    }

    private func fieldLabel(_ s: String, wide: Bool = false) -> some View {
        Text(s).font(HF.ui(15.5)).foregroundStyle(HC.muted)
            .frame(width: typeSize.isAccessibilitySize ? nil : wide ? wideLabelWidth : labelWidth, alignment: .leading)
            .accessibilityHidden(true)          // the field says it
    }
}

// MARK: Connecting

struct ConnectingView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize

    private static let steps = ["Opening SSH", "Starting herdr-core", "Subscribing to events", "Reading the layout"]

    var body: some View {
        // Scrolls only when it doesn't fit: large text, or a phone on its side.
        ViewThatFits(in: .vertical) {
            page
            ScrollView { page }
        }
    }

    private var page: some View {
        VStack(spacing: 26) {
            Spacer()
            Image("HerdrMark").resizable().frame(width: 54, height: 54).clipShape(.rect(cornerRadius: 13))
            VStack(spacing: 6) {
                Text("Connecting to \(store.machineTitle)")
                    .font(HF.ui(19, .semibold)).foregroundStyle(HC.fg).multilineTextAlignment(.center)
                if let m = store.activeMachine {
                    Text(verbatim: m.places).font(HF.mono(12.5)).foregroundStyle(HC.dim).multilineTextAlignment(.center)
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { i, step in
                    HStack(spacing: 12) {
                        stepMark(i)
                        Text(step).font(HF.ui(15)).foregroundStyle(i <= currentIndex ? HC.fg : HC.dim)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(step)
                    .accessibilityValue(i < currentIndex ? "Done" : i == currentIndex ? "In progress" : "Not started")
                }
                if currentIndex < 0, case .connecting(let s) = store.phase {
                    HStack(spacing: 12) { Spinner(color: HC.working, size: 14); Text(s).font(HF.ui(15)).foregroundStyle(HC.fg) }
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility4)     // the last size breaks "Subscribing"
            .padding(18)
            .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : 320, alignment: .leading)
            .herdrCard()
            Spacer()
            Button { store.disconnect() } label: { Text("Cancel").touchLabel() }
                .buttonStyle(.glass)
                .font(HF.ui(15, .medium))
                .padding(.bottom, 24)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
    }

    private var currentIndex: Int {
        if store.phase == .connected { return Self.steps.count }
        return store.connectStep
    }

    @ViewBuilder private func stepMark(_ i: Int) -> some View {
        if i < currentIndex {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(HC.connected).font(.system(size: 15))
                .frame(width: 16)
        } else if i == currentIndex {
            Spinner(color: HC.working, size: 14).frame(width: 16)
        } else {
            Circle().strokeBorder(HC.idle, lineWidth: 1.5).frame(width: 10, height: 10).frame(width: 16)
        }
    }
}

// MARK: Failure

/// A machine's first host key, to compare with what the machine itself says.
private struct TrustCard: View {
    var key: AppStore.NewKey

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Host key at \(key.address.host)").font(HF.ui(13, .medium)).foregroundStyle(HC.muted)
            Text(key.fingerprint).font(HF.mono(13)).foregroundStyle(HC.fg).textSelection(.enabled)
                .accessibilityIdentifier("new-host-key")
            Text("To see it on the machine, run there:").font(HF.ui(13)).foregroundStyle(HC.muted).padding(.top, 4)
            Text(verbatim: "for f in /etc/ssh/ssh_host_*.pub; do ssh-keygen -lf $f; done")
                .font(HF.mono(11.5)).foregroundStyle(HC.fg).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .herdrCard()
    }
}

struct FailureView: View {
    @Environment(AppStore.self) private var store
    /// Shows the machine form. RootView presents it: saving reconnects, which takes this
    /// view off screen, and a sheet whose presenter is going away can stay up for good.
    @Binding var editing: Bool
    @State private var confirmForget = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "bolt.horizontal.circle")
                    .font(.system(size: 44, weight: .light)).foregroundStyle(HC.blocked)
                    .padding(.top, 60)
                Text(store.newKey != nil ? "Is this \(store.machineTitle)?" : store.phase == .idle ? "Not connected to \(store.machineTitle)" : "Couldn't connect to \(store.machineTitle)")
                    .font(HF.ui(20, .semibold)).foregroundStyle(HC.fg)
                    .multilineTextAlignment(.center)
                if case .failed(let msg) = store.phase {
                    Text(msg).font(HF.ui(15)).foregroundStyle(HC.muted).multilineTextAlignment(.center)
                }
                if let m = store.activeMachine {
                    Text(verbatim: m.places).font(HF.mono(12.5)).foregroundStyle(HC.dim).multilineTextAlignment(.center)
                }
                RetryStatus()
                if let k = store.newKey { TrustCard(key: k) }
                GlassEffectContainer {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { mainButtons }
                        VStack(spacing: 12) { mainButtons }
                    }
                    .font(HF.ui(15.5, .semibold))
                    .controlSize(.large)
                }
                .padding(.top, 6)
                if let k = store.newKey, store.activeMachine?.addresses.count ?? 1 > 1 {
                    Button { store.tryOtherAddress(than: k) } label: { Text("Try the other address").touchLabel() }
                        .buttonStyle(.glass)
                        .font(HF.ui(15, .medium))
                }
                // A tapped push can lead here from a machine that works: this is the way back.
                ForEach(store.machines.filter { $0.id != store.activeMachine?.id }) { m in
                    Button { store.connect(to: m) } label: { Label("Connect to \(m.label)", systemImage: "arrow.left.arrow.right").touchLabel() }
                        .buttonStyle(.glass)
                        .font(HF.ui(15, .medium))
                }
                if store.hostKeyMismatch, let m = store.activeMachine {
                    Button(role: .destructive) { confirmForget = true } label: {
                        Label("Forget host key", systemImage: "key.slash").touchLabel()
                    }
                    .buttonStyle(.glass)
                    .font(HF.ui(15, .medium))
                    .confirmationDialog("Forget \(m.label)'s host key?", isPresented: $confirmForget, titleVisibility: .visible) {
                        Button("Forget and reconnect", role: .destructive) {
                            store.forgetHostKey(m)
                            store.reconnect()
                        }
                    } message: {
                        Text("Pinned: \(store.hostKeyFingerprint(m) ?? "none"). Only do this if \(m.label) was reinstalled; the next key it presents will be trusted.")
                    }
                }
                diagnostics
                if store.link.state == .paused(.neverConnected) {
                    Text("Check that the host is reachable (e.g. Tailscale is on), the key is in authorized_keys, and herdr-core is installed in ~/.local/bin.")
                        .font(HF.ui(13)).foregroundStyle(HC.dim).multilineTextAlignment(.center)
                        .padding(.top, 6)
                }
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var mainButtons: some View {
        Button { editing = true } label: { Label("Edit machine", systemImage: "server.rack") }
            .buttonStyle(.glass)
        if let k = store.newKey {
            Button { store.trust(k) } label: { Label("Trust", systemImage: "checkmark.shield").padding(.horizontal, 8) }
                .herdrProminent()
        } else {
            Button { store.reconnect() } label: {
                Label(store.phase == .idle ? "Connect" : "Retry", systemImage: "arrow.clockwise").padding(.horizontal, 8)
            }
            .herdrProminent()
        }
    }

    @ViewBuilder private var diagnostics: some View {
        if !store.diagnostics.isEmpty || !store.connectionLog.entries.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SideBySide {
                    Text("Diagnostics").herdrSectionHeader().frame(maxWidth: .infinity, alignment: .leading)
                    if !store.connectionLog.entries.isEmpty {
                        CopyLogButton().buttonStyle(.glass).font(HF.ui(13, .medium))
                    }
                }
                if !store.diagnostics.isEmpty {
                    Text(store.diagnostics)
                        .font(HF.mono(11.5)).foregroundStyle(HC.fg)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !store.connectionLog.entries.isEmpty { ConnectionLogView() }
            }
            .padding(14)
            .herdrCard()
        }
    }
}
