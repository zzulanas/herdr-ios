import SwiftUI
import HerdrKit

/// The recent connection attempts, in full. Not selectable: only Copy masks addresses.
struct ConnectionLogView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Text(store.connectionLog.text(header: Self.header, masked: false))
            .font(HF.mono(11.5)).foregroundStyle(HC.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("connection-log")
    }

    static var header: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?", b = info?["CFBundleVersion"] as? String ?? "?"
        return "Herdr \(v) (\(b)), iOS \(UIDevice.current.systemVersion)"
    }
}

/// Copies the log with addresses masked: it may end up in a public issue.
struct CopyLogButton: View {
    @Environment(AppStore.self) private var store
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = store.connectionLog.text(header: ConnectionLogView.header, masked: true)
            withAnimation { copied = true }
            Task { try? await Task.sleep(for: .seconds(2)); withAnimation { copied = false } }
        } label: {
            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc").touchLabel()
        }
        .accessibilityHint("Copies the log without addresses")
    }
}

/// Settings → Connection log.
struct ConnectionLogScreen: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("The last \(ConnectionLog.limit) attempts, kept on this phone. Copy leaves out addresses.")
                    .font(HF.ui(13)).foregroundStyle(HC.muted)
                if store.connectionLog.entries.isEmpty {
                    Text("No attempts yet").font(HF.ui(15)).foregroundStyle(HC.muted)
                } else {
                    ConnectionLogView().padding(14).herdrCard()
                }
            }
            .padding(16)
        }
        .background(HC.canvas)
        .navigationTitle("Connection log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { CopyLogButton().disabled(store.connectionLog.entries.isEmpty) } }
    }
}

/// What Herdr will do about a failed connection, under the message.
struct RetryStatus: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        switch store.link.state {
        case .dialing:
            HStack(spacing: 8) { Spinner(color: HC.working, size: 12); Text("Trying again…") }.modifier(Note())
        case .waiting(.some):
            if let at = store.nextRetry {
                TimelineView(.periodic(from: .now, by: 1)) { t in
                    Text("Trying again in \(max(1, Int(at.timeIntervalSince(t.date).rounded(.up)))) s").monospacedDigit()
                }
                .modifier(Note())
            }
        case .paused(.gaveUp):
            Text("Stopped trying for now. Herdr tries again when the network changes or you come back to the app.").modifier(Note())
        default:
            EmptyView()
        }
    }

    private struct Note: ViewModifier {
        func body(content: Content) -> some View {
            content.font(HF.ui(14, .medium)).foregroundStyle(HC.fg).multilineTextAlignment(.center)
                .accessibilityIdentifier("retry-status")
        }
    }
}
