import SwiftUI
import HerdrKit

/// An agent's conversation as native messages, read from its transcript.
/// Holds no terminal attach: nothing here types into or resizes the program
/// except Send, Stop and the blocked card's choices.
struct ChatView: View {
    let address: String
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: ChatModel
    @State private var shownTurns = ChatView.turnPage
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var pinned = true
    @State private var landed = false
    /// How tall the chat is, with the card and the composer.
    @State private var room: CGFloat = 1000

    /// What changes the bottom of the chat.
    private struct BottomKey: Equatable { var revision: Int; var working: Bool; var blocked: Bool }
    static let turnPage = 30

    init(address: String) {
        self.address = address
        _model = State(initialValue: ChatModel(address: address))
    }

    var body: some View {
        let att = store.attention(of: address)
        let rec = store.terminals[address]
        ScrollView {
            // Not Lazy: a LazyVStack bottom-anchored with tall rows loses its rendered
            // rows when a send changes the composer and the last turn at once (the
            // chat went blank until scrolled). Eager rows can't; `shown` caps the cost.
            VStack(alignment: .leading, spacing: 18) {
                content(working: att == .working)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        // Follow the conversation while you're at the bottom; leave you be when you've scrolled up.
        .scrollPosition($position)
        .onScrollGeometryChange(for: Bool.self) { g in
            g.visibleRect.maxY >= g.contentSize.height - 80
        } action: { _, atBottom in
            // Until the chat first lands on its latest turn, keep sending it there: the
            // transcript arrives after the first layout (mid-push from Home), when an
            // earlier scrollTo has nothing to scroll and the eager stack sits at the top.
            if !landed, !model.turns.isEmpty {
                if atBottom { landed = true } else { position.scrollTo(edge: .bottom); return }
            }
            pinned = atBottom
        }
        .onChange(of: BottomKey(revision: model.revision, working: att == .working, blocked: att == .blocked)) { _, _ in
            if pinned { position.scrollTo(edge: .bottom) }
        }
        .scrollEdgeEffectStyle(.hard, for: .top)
        .scrollDismissesKeyboard(.interactively)
        .background(HC.canvas)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if att == .blocked { BlockedCard(address: address, room: room) }
                ChatComposer(address: address, working: att == .working,
                             waiting: AgentSend.isWaitingOnChoice(rec?.statusWord))
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
        // As high as the room there is, not as what's in it: a tall card would make its own room.
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .bottom)
        // Without the keyboard, or the card would change its layout with it.
        .background {
            Color.clear.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 }.ignoresSafeArea(.keyboard)
        }
        .onAppear { model.start(store: store) }
        .onDisappear { model.stop() }
        .onChange(of: rec?.statusWord) { _, _ in model.nudge() }
        .onChange(of: rec?.turn) { _, _ in model.nudge() }
        .onChange(of: rec?.title) { _, _ in model.nudge() }
        .onChange(of: store.phase) { _, p in if p == .connected { model.nudge() } }
        .onChange(of: scenePhase) { _, p in if p == .active { model.nudge() } }
    }

    @ViewBuilder private func content(working: Bool) -> some View {
        switch model.phase {
        case .loading where model.turns.isEmpty:
            HStack(spacing: 10) { ProgressView(); Text("Reading the conversation…").foregroundStyle(HC.muted) }
                .font(HF.ui(14)).frame(maxWidth: .infinity).padding(.top, 60)
        case .unavailable(let why):
            emptyState("text.bubble", why, hint: "Switch to Terminal to see the screen.")
        case .failed(let why) where model.turns.isEmpty:
            emptyState("exclamationmark.triangle", "Couldn't read the conversation", hint: why)
        default:
            if model.hasEarlier, shownTurns >= model.turns.count {
                Label("Earlier messages are in the terminal's history", systemImage: "clock.arrow.circlepath")
                    .font(HF.ui(12.5)).foregroundStyle(HC.dim).frame(maxWidth: .infinity)
            }
            let shown = model.turns.suffix(shownTurns)
            if shown.count < model.turns.count {
                Button { shownTurns += Self.turnPage } label: {
                    Label("Show \(min(Self.turnPage, model.turns.count - shown.count)) earlier", systemImage: "chevron.up")
                        .font(HF.ui(13, .medium)).foregroundStyle(HC.dim)
                        .frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            ForEach(shown) { turn in
                TurnView(turn: turn, isLast: turn.id == model.turns.last?.id, working: working)
            }
            if working { WorkingRow(since: model.turns.last?.startedAt) }
            if model.stale {
                Label("Couldn't refresh. This may be out of date; retrying.", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                    .font(HF.ui(12.5)).foregroundStyle(HC.dim).frame(maxWidth: .infinity)
            }
        }
    }

    private func emptyState(_ symbol: String, _ title: String, hint: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 28, weight: .light)).foregroundStyle(HC.dim)
            Text(title).font(HF.ui(15, .medium)).foregroundStyle(HC.fg).multilineTextAlignment(.center)
            Text(hint).font(HF.ui(13)).foregroundStyle(HC.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.top, 80).padding(.horizontal, 24)
    }
}

// MARK: Turn

private struct TurnView: View {
    let turn: ChatTurn
    let isLast: Bool
    let working: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if turn.compacted {
                divider("Conversation compacted")
            }
            switch turn.prompt {
            case .user(let s): UserBubble(text: s)
            case .mixed(let parts):
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    switch part {
                    case .person(let s): UserBubble(text: s)
                    case .agent(let m): AgentBubble(message: m)
                    }
                }
            case .note(let s): Chip(symbol: "bell", text: s)
            case .command(let s): Chip(symbol: "command", text: s, mono: true)
            case nil: EmptyView()
            }
            let running = isLast && turn.durationMs == nil && working
            let (folded, final) = split(running: running)
            if !folded.isEmpty {
                if running {
                    steps(folded, running: true)
                } else {
                    FoldRow(expanded: $expanded, durationMs: turn.durationMs,
                            count: folded.reduce(0) { $0 + max($1.toolCount, 1) })
                    if expanded { steps(folded, running: false) }
                }
            }
            if let final { ChatMarkdown(text: final).padding(.top, 2) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Finished turns show only their last answer; the work folds above it.
    private func split(running: Bool) -> ([ChatStep], String?) {
        if running { return (turn.steps, nil) }
        if case .text(_, let s)? = turn.steps.last { return (Array(turn.steps.dropLast()), s) }
        return (turn.steps, nil)
    }

    private func steps(_ s: [ChatStep], running: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(s) { step in
                switch step {
                case .text(_, let t): ChatMarkdown(text: t, size: 14.5, color: HC.muted)
                case .tools(_, let calls): ToolGroup(calls: calls, running: running)
                }
            }
        }
        .padding(.leading, 10)
        .overlay(alignment: .leading) { HC.border.frame(width: 1.5) }
    }

    private func divider(_ text: String) -> some View {
        HStack(spacing: 10) {
            HC.border.frame(height: 1)
            Text(text).font(HF.ui(11.5, .medium)).foregroundStyle(HC.dim).multilineTextAlignment(.center).layoutPriority(1)
            HC.border.frame(height: 1)
        }
    }
}

/// A notification or command. A long one shows two lines until tapped.
private struct Chip: View {
    let symbol: String
    let text: String
    var mono = false
    @State private var open = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if text.count > (typeSize.isAccessibilitySize ? 20 : 60) {
            Button { withAnimation(.smooth(duration: 0.2)) { open.toggle() } } label: { label(lines: open ? nil : 2) }
                .buttonStyle(.plain)
                .accessibilityHint(open ? "Shows less" : "Shows all of it")
        } else {
            label(lines: nil)
        }
    }

    private func label(lines: Int?) -> some View {
        Label(text, systemImage: symbol)
            .font(mono ? HF.mono(12.5) : HF.ui(12.5))
            .foregroundStyle(HC.muted)
            .lineLimit(lines)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(HC.raised, in: .rect(cornerRadius: 16))
            .frame(maxWidth: .infinity)
    }
}

private struct UserBubble: View {
    let text: String
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        HStack {
            Spacer(minLength: typeSize.isAccessibilitySize ? 12 : 48)
            ChatMarkdown.styled(text, size: 15.5)
                .foregroundStyle(HC.fg)
                .textSelection(.enabled)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(HC.accent.opacity(0.16), in: .rect(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(HC.accent.opacity(0.25), lineWidth: 1))
        }
    }
}

/// A message from another agent: on the other side from yours, with the name it gave.
private struct AgentBubble: View {
    let message: AgentMessage
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Label { Text(verbatim: "From \(message.from)") } icon: { Image(systemName: "person.2").accessibilityHidden(true) }
                    .font(HF.ui(12.5, .medium)).foregroundStyle(HC.muted)
                    .accessibilityIdentifier("agent-message-from")
                ChatMarkdown(text: message.text, size: 14.5)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(HC.raised, in: .rect(cornerRadius: 18))
            Spacer(minLength: typeSize.isAccessibilitySize ? 0 : 24)
        }
    }
}

private struct FoldRow: View {
    @Binding var expanded: Bool
    let durationMs: Int?
    let count: Int
    var body: some View {
        Button { withAnimation(.smooth(duration: 0.25)) { expanded.toggle() } } label: {
            HStack(spacing: 7) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .bold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                let worked = Text(durationMs.map { "Worked for \(ToolStyle.duration(ms: $0))" } ?? "Worked").font(HF.ui(13, .medium))
                Text("\(worked) · \(count) step\(count == 1 ? "" : "s")").font(HF.ui(13)).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .foregroundStyle(HC.dim)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.vertical, -10)        // 44 pt to touch, in the gaps around it
        .accessibilityHint(expanded ? "Hides the steps" : "Shows the steps")
    }
}

private struct WorkingRow: View {
    let since: Date?
    var body: some View {
        HStack(spacing: 8) {
            StatusMark(attention: .working, compact: true)
            if let since {
                Text(timerInterval: since...Date.distantFuture, countsDown: false)
                    .font(HF.mono(12.5)).foregroundStyle(HC.working)
                    .monospacedDigit()
                    .fixedSize()
                Text("working").font(HF.ui(13)).foregroundStyle(HC.working)
            } else {
                Text("Working…").font(HF.ui(13)).foregroundStyle(HC.working)
            }
        }
    }
}

// MARK: Tools

private struct ToolGroup: View {
    let calls: [ToolCall]
    let running: Bool
    @State private var showAll = false
    private let visible = 4

    var body: some View {
        let shown = showAll || calls.count <= visible + 1 ? calls[...] : calls.suffix(visible)
        VStack(alignment: .leading, spacing: 0) {
            if shown.count < calls.count {
                Button { withAnimation(.smooth(duration: 0.2)) { showAll = true } } label: {
                    Text("\(calls.count - shown.count) earlier step\(calls.count - shown.count == 1 ? "" : "s")")
                        .font(HF.ui(12.5)).foregroundStyle(HC.dim)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            ForEach(shown) { ToolRow(call: $0, running: running) }
        }
    }
}

private struct ToolRow: View {
    let call: ToolCall
    let running: Bool
    @State private var open = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.smooth(duration: 0.2)) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: ToolStyle.symbol(call.name))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HC.muted)
                        .frame(width: 18)
                    SideBySide(spacing: typeSize.isAccessibilitySize ? 2 : 8) {
                        Text(ToolStyle.title(call.name))
                            .font(HF.ui(13.5, .semibold)).foregroundStyle(HC.fg)
                            .lineLimit(open ? nil : 1).layoutPriority(1)
                        Text(call.summary)
                            .font(HF.ui(13)).foregroundStyle(HC.muted)
                            .lineLimit(open ? nil : 1).truncationMode(.middle)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    status
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(ToolStyle.title(call.name)), \(call.summary)\(call.isError ? ", failed" : "")")
            .accessibilityHint(open ? "Hides the details" : "Shows the details")
            if open {
                if !call.detail.isEmpty { code(call.detail) }
                if let out = call.output, !out.isEmpty { code(out, error: call.isError) }
            }
        }
    }

    @ViewBuilder private var status: some View {
        if call.output == nil {
            if running { ProgressView().controlSize(.mini) }
        } else if call.isError {
            Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(HC.blocked)
        }
    }

    private func code(_ s: String, error: Bool = false) -> some View {
        ScrollView([.horizontal, .vertical]) {
            Text(s)
                .font(HF.mono(11.5))
                .foregroundStyle(error ? HC.blocked : HC.muted)
                .textSelection(.enabled)
                .padding(10)
        }
        .scrollIndicators(.hidden)
        .frame(maxWidth: .infinity, maxHeight: 220, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background(HC.background, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(HC.border, lineWidth: 1))
        .padding(.leading, 26)
    }
}

// MARK: Markdown (ModMarkdown + tables)

struct ChatMarkdown: View {
    let text: String
    var size: Double = 15.5
    var color: Color = HC.fg

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.chunks(text).enumerated()), id: \.offset) { _, c in
                switch c {
                case .table(let rows): table(rows)
                case .markdown(let md):
                    ForEach(Array(ModMarkdown.blocks(md).enumerated()), id: \.offset) { _, b in block(b) }
                }
            }
        }
        .font(HF.ui(size))
        .foregroundStyle(color)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func block(_ b: ModMarkdown.Block) -> some View {
        switch b {
        case .heading(let level, let s):
            Self.styled(s, size: size + max(0, 4 - Double(level)) * 1.5, weight: .semibold)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        case .item(let marker, let indent, let s):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(marker).foregroundStyle(HC.dim)
                Self.styled(s, size: size).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 14)
        case .code(let s):
            ScrollView(.horizontal) {
                Text(s).font(HF.mono(size - 3)).padding(10)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HC.background, in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(HC.border, lineWidth: 1))
        case .quote(let s):
            Self.styled(s, size: size)
                .foregroundStyle(HC.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { HC.border.frame(width: 2) }
        case .rule:
            HC.border.frame(height: 1).padding(.vertical, 4)
        case .paragraph(let s):
            Self.styled(s, size: size).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func table(_ rows: [[String]]) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Self.styled(cell, size: size - 2, weight: i == 0 ? .semibold : .regular)
                                .foregroundStyle(i == 0 ? HC.fg : HC.muted)
                                .frame(maxWidth: 260, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if i == 0 { HC.border.frame(height: 1).gridCellUnsizedAxes(.horizontal) }
                }
            }
            .padding(12)
        }
        .scrollIndicators(.hidden)
        .background(HC.background, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(HC.border, lineWidth: 1))
    }

    enum Chunk { case markdown(String), table([[String]]) }

    private static var styledCache: [String: Text] = [:]

    /// Inline markdown as Text segments with explicit fonts: the UI face is a
    /// custom variable font, and SwiftUI doesn't map markdown's bold/italic
    /// intents onto it, so each run gets its weight, face and color directly.
    static func styled(_ s: String, size: Double, weight: Font.Weight = .regular) -> Text {
        let key = "\(size)|\(weight)|\(s)"
        if let t = styledCache[key] { return t }
        let a = InlineText.capped(ModMarkdown.inline(s))
        var out = Text("")
        for run in a.runs {
            let piece = AttributedString(a[run.range])
            let intent = run.inlinePresentationIntent ?? []
            var t: Text
            if intent.contains(.code) {
                t = Text(piece).font(HF.mono(size - 1.5)).foregroundColor(HC.fg)
            } else {
                let f = HF.ui(size, intent.contains(.stronglyEmphasized) ? .semibold : weight, italic: intent.contains(.emphasized))
                t = Text(piece).font(f)
                if run.link != nil { t = t.foregroundColor(HC.accent) }
            }
            out = Text("\(out)\(t)")
        }
        if styledCache.count > 1024 { styledCache.removeAll() }
        styledCache[key] = out
        return out
    }

    /// Pipe tables ("| a | b |" with a "|---|" rule) come out; the rest is markdown.
    static func chunks(_ text: String) -> [Chunk] {
        var out: [Chunk] = []
        var md: [String] = [], tbl: [String] = []
        var inFence = false
        func flushMD() { if !md.isEmpty { out.append(.markdown(md.joined(separator: "\n"))); md = [] } }
        func flushTable() {
            guard !tbl.isEmpty else { return }
            let rows = tbl.filter { !$0.replacingOccurrences(of: " ", with: "").allSatisfy { "|-:".contains($0) } }
                .map { line in
                    line.trimmingCharacters(in: .whitespaces)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                        .components(separatedBy: "|")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                }
            if tbl.count >= 2 { flushMD(); out.append(.table(rows)) } else { md += tbl }
            tbl = []
        }
        for line in text.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") { inFence.toggle() }
            if !inFence, t.hasPrefix("|"), t.count > 1 { tbl.append(line); continue }
            flushTable()
            md.append(line)
        }
        flushTable(); flushMD()
        return out
    }
}

// MARK: Blocked card

/// The agent's own dialog (permission or question), read from its screen, as
/// buttons. A tap re-reads the screen and sends the option's number key only if
/// the same dialog is still up; it never resends.
///
/// This narrows the race but can't close it. The core holds a key until nobody
/// has typed at the desk for about 3 s, however long that takes, then types it
/// into whatever is showing. So an answer given at the desk between our check and
/// that moment can leave our key for the next dialog. If our call gives up first,
/// the key may still be held, and no card offers buttons (`PendingInput.KeyCall`).
/// Only a "send if the screen still matches" call in the core would close it.
///
/// The rules live in HerdrKit's `AnswerCard`; this draws it and runs the reads.
private struct BlockedCard: View {
    let address: String
    /// The height the card shares with the chat and the composer.
    let room: CGFloat
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Large text or a phone on its side: the whole card scrolls, instead of its parts.
    private var tight: Bool { typeSize.isAccessibilitySize || room < 420 }
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("agentViewMode") private var mode = "chat"
    @State private var state = AnswerCard(waitsToBeShown: true)
    /// How much of each option shows, by its key. Only read by a tap, so scrolling draws nothing again.
    @State private var reach = Reaches()
    private struct Reach: Equatable { var inView: Bool, next: Double? }
    private final class Reaches { var of: [String: Reach] = [:] }
    /// Always with the store's current key call, which outlives this view.
    private var card: AnswerCard {
        get { var c = state; c.keyCall = store.keyCall(for: address); return c }
        nonmutating set { state = newValue }
    }

    private struct WatchKey: Equatable { var address: String; var connected: Bool; var active: Bool }

    var body: some View {
        let waiting = AgentSend.isWaitingOnChoice(store.terminals[address]?.statusWord)
        let showing = card.showing
        ScrollViewReader { scroller in
            // Leaves room for the card's own edges, "More below" (higher in large text) and the composer.
            let rest: CGFloat = typeSize.isAccessibilitySize ? 180 : 160
            CappedScroll(maxHeight: tight ? max(120, min(room * 0.62, room - rest)) : nil, name: "card") {
                parts(scroller).onAppear { card.questionShown(showing) }
            }
            // A new question starts at its top, never scrolled down to its options.
            .id(showing)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(HC.blocked.opacity(0.12)), in: .rect(cornerRadius: 22))
        // Read as one group, top to bottom: question, details, options, the way to the terminal.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Question")
        .task(id: WatchKey(address: address, connected: store.phase == .connected, active: scenePhase == .active)) {
            card.restart()
            guard store.phase == .connected, scenePhase == .active else { return }
            await watch()
        }
        .task(id: card.nextChange) {
            guard let due = card.nextChange else { return }
            try? await Task.sleep(for: .seconds(max(0, due - card.now) + 0.02))
            if !Task.isCancelled { card.refresh() }
        }
        .onChange(of: waiting) { _, w in if !w { card.stoppedWaiting() } }
    }

    private func parts(_ scroller: ScrollViewProxy) -> some View {
        let rec = store.terminals[address]
        let waiting = AgentSend.isWaitingOnChoice(rec?.statusWord)
        let asked = waiting ? card.dialog : nil
        // The agent's own words only when the screen says nothing: they can lag behind it.
        let about = asked?.detail ?? AgentDialog.visible(rec?.statusMessage ?? "")
        return VStack(alignment: .leading, spacing: 10) {
            iconLabel(asked.flatMap { $0.question.isEmpty ? nil : $0.question } ?? "\(store.displayName(of: address)) needs you",
                      "hand.raised.fill")
                .font(HF.ui(14.5, .semibold))
                .foregroundStyle(HC.fg)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("dialog-question")
            if waiting, let note = card.note {
                iconLabel(Self.text(note), "arrow.triangle.2.circlepath")
                    .font(HF.ui(13)).foregroundStyle(HC.blocked)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("dialog-note")
            }
            if !about.isEmpty { detail(about).id(asked) }
            let choices = waiting ? card.choices : []
            if let asked, !choices.isEmpty {
                CappedScroll(maxHeight: tight ? nil : 300, name: "options") {
                    VStack(spacing: 8) {
                        ForEach(choices, id: \.key) { option($0, in: asked, scroller) }
                    }
                }
                .id(asked)
            }
            if !waiting {
                terminalLink("It stopped with an error. Send it a message, or look in Terminal.")
            } else if card.unanswered {
                terminalLink("No reply to your answer; it may still arrive. Check in Terminal.")
            } else if card.otherKeyOut {
                terminalLink("Your last answer is still on its way.")
            } else if !card.current, asked == nil {
                Text("Reading the screen…").font(HF.ui(13)).foregroundStyle(HC.muted)
            } else if choices.isEmpty {
                terminalLink(asked?.takingText == true ? "It's waiting for typed text." : "This one can't be answered here.")
            } else if let other = asked?.options.first(where: \.needsText) {
                terminalLink("To answer in words (“\(other.label)”), use Terminal.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func text(_ n: AnswerCard.Note) -> String {
        switch n {
        case .newQuestion: "This is a new question."
        case .changedNothingSent: "The question changed, so nothing was sent."
        case .uncheckedNothingSent: "Couldn't check the screen, so nothing was sent."
        case .answerNotShown: "Your answer hasn't shown up yet."
        }
    }

    /// A label whose icon says nothing the text doesn't, so VoiceOver skips it.
    private func iconLabel(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isStaticText)
    }

    private func terminalLink(_ why: String) -> some View {
        SideBySide {
            Text(why).font(HF.ui(13)).foregroundStyle(HC.muted).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { withAnimation(.smooth(duration: 0.25)) { mode = "terminal" } } label: {
                Text("Open Terminal").font(HF.ui(13, .semibold)).foregroundStyle(HC.accent)
                    .fixedSize().frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private func detail(_ s: String) -> some View {
        CappedScroll(maxHeight: tight ? nil : 150, name: "detail") {
            Text(s)
                .font(HF.mono(12))
                .foregroundStyle(HC.muted)
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("dialog-detail")
        }
        .background(HC.background, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(HC.border, lineWidth: 1))
    }

    private func option(_ o: AgentDialog.Option, in shown: AgentDialog, _ scroller: ScrollViewProxy) -> some View {
        Button {
            let r = reach.of[o.key]
            if r?.inView == true { choose(o.key, in: shown); return }
            // A thumb on the sliver above "More below" must not approve anything: show it first.
            card.optionsMoved()
            // VoiceOver has read all of it, so it goes straight to the end of a tall one.
            let spoken = UIAccessibility.isVoiceOverRunning
            let stop = r?.next.map { UnitPoint(x: 0.5, y: spoken ? 1 : $0) }
            withAnimation(.smooth(duration: 0.25)) { scroller.scrollTo(o.key, anchor: stop) }
            if spoken {
                var say = AttributedString("Now in view. Double-tap again to answer.")
                say.accessibilitySpeechAnnouncementPriority = .high     // over "dimmed", which it is for a second
                AccessibilityNotification.Announcement(say).post()
            }
        } label: {
            HStack(spacing: 10) {
                Text(o.key).font(HF.mono(13, .semibold)).foregroundStyle(HC.dim).frame(minWidth: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(o.label).font(HF.ui(14.5)).foregroundStyle(HC.fg)
                    if !o.detail.isEmpty { Text(o.detail).font(HF.ui(12.5)).foregroundStyle(HC.muted) }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)   // the whole label, always
                Spacer(minLength: 0)
                if card.pendingKey == o.key { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: 44)
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(UnfadedButton())       // the chosen one stays readable while it's sent
        .background(HC.raised, in: .rect(cornerRadius: 12))
        .opacity(card.canAnswer || card.pendingKey == o.key ? 1 : 0.5)
        .disabled(!card.canAnswer)
        .onGeometryChange(for: Reach.self) { g in
            // Without a scroll view around it, nothing cuts it off.
            guard let part = g.bounds(of: .scrollView) else { return Reach(inView: true, next: nil) }
            let option = 0...Double(g.size.height), visible = Double(part.minY)...Double(part.maxY)
            return Reach(inView: AnswerCard.inView(option: option, visible: visible), next: AnswerCard.nextStop(option: option, visible: visible))
        } action: { reach.of[o.key] = $0 }
        .accessibilityLabel("\(o.key), \(o.label)\(o.detail.isEmpty ? "" : ", \(o.detail)")")
        .accessibilityIdentifier("dialog-option-\(o.key)")
    }

    private func watch() async {
        while !Task.isCancelled {
            let text = try? await store.read(address, lines: 0)
            if Task.isCancelled { return }
            if let text {
                card.read(text)
                if let d = card.dialog { store.dialogShowing(d, on: address) }
            } else { card.readFailed() }
            try? await Task.sleep(for: .seconds(1.5))
        }
    }

    private func choose(_ key: String, in shown: AgentDialog) {
        guard let tap = card.tapped(key, on: shown, request: store.terminals[address]?.statusMessage ?? "") else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task {
            #if DEBUG
            store.demoBeforeAnswer()
            #endif
            let screen = try? await store.read(address, lines: 0)
            guard let key = card.checked(tap, screen: screen, record: store.terminals[address]),
                  store.answer(shown, with: key, on: address) else {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                return
            }
        }
    }
}

/// As tall as its content up to `maxHeight`; past that it scrolls, with a line
/// under it that says "More below" for as long as anything is hidden there.
/// Without a `maxHeight` it's just the content.
private struct CappedScroll<Content: View>: View {
    let maxHeight: CGFloat?
    let name: String
    @ViewBuilder let content: Content
    private struct Fit: Equatable { var scrolls = false; var more = false }
    @State private var fit = Fit()

    var body: some View {
        if let maxHeight { scroll(maxHeight) } else { content }
    }

    private func scroll(_ maxHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) { content }
                .defaultScrollAnchor(.top)
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicatorsFlash(onAppear: true)
                .onScrollGeometryChange(for: Fit.self) { g in
                    Fit(scrolls: g.contentSize.height > g.containerSize.height + 1,
                        more: g.contentSize.height > g.visibleRect.maxY + 4)
                } action: { _, f in fit = f }
                .frame(maxHeight: maxHeight)
                .fixedSize(horizontal: false, vertical: true)
            // Stays in place at the end, so nothing under it moves while you scroll.
            if fit.scrolls {
                Label(fit.more ? "More below" : "End", systemImage: fit.more ? "chevron.down" : "checkmark")
                    .font(HF.ui(12, .semibold))
                    .foregroundStyle(fit.more ? HC.blocked : HC.dim)
                    .frame(maxWidth: .infinity).padding(.vertical, 5)
                    .overlay(alignment: .top) { HC.border.frame(height: 1) }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("\(name)-\(fit.more ? "more" : "end")")
            }
        }
    }
}

// MARK: Composer

private struct ChatComposer: View {
    let address: String
    let working: Bool
    /// The agent has a dialog up: the core refuses text, so don't offer to send any.
    let waiting: Bool
    @Environment(AppStore.self) private var store
    @FocusState private var focused: Bool

    var body: some View {
        let draft = store.draft(for: address), sending = store.isSendingDraft(for: address)
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(spacing: 6) {
            if waiting {
                Text("Answer the question before sending a message.")
                    .font(HF.ui(12.5)).foregroundStyle(HC.muted)
                    .accessibilityIdentifier("composer-reason")
            }
            GlassEffectContainer(spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    let prompt = "Message \(store.displayName(of: address))"
                    TextField(prompt, text: Binding { store.draft(for: address) } set: { store.setDraft($0, for: address) },
                              prompt: .placeholder(prompt, onGlass: true), axis: .vertical)
                        .font(HF.ui(15.5))
                        .lineLimit(1...6)
                        .focused($focused)
                        .accessibilityIdentifier("composer")
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
                        .disabled(waiting)
                        .opacity(waiting ? 0.55 : 1)
                    if working && draft.isEmpty {
                        Button(action: stop) {
                            Image(systemName: "stop.fill").font(.system(size: 15, weight: .bold)).frame(width: 46, height: 46)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(HC.blocked)
                        .contentShape(.circle)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel("Stop")
                    } else {
                        Button(action: send) {
                            Group {
                                if sending { ProgressView().tint(HC.accentFg) }
                                else { Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold)).opacity(empty ? 0.55 : 1) }
                            }
                            .frame(width: 46, height: 46)
                        }
                        .buttonStyle(UnfadedButton())       // the spinner stays visible
                        .foregroundStyle(HC.accentFg)
                        .contentShape(.circle)
                        .glassEffect(.regular.tint(HC.accent.opacity(waiting ? 0.25 : 1)).interactive(), in: .circle)
                        .disabled(waiting || sending || empty)
                        .opacity(waiting ? 0.4 : 1)
                        .accessibilityLabel("Send")
                    }
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .onAppear {
            #if DEBUG
            // UI tests: a ready draft, so Send can be tapped with no keyboard up.
            if let d = ProcessInfo.processInfo.environment["HERDR_DEBUG_DRAFT"], !store.hasDraft(for: address) {
                store.setDraft(d, for: address)
            }
            #endif
        }
    }

    private func send() {
        if !waiting { store.submitDraft(address) }
    }

    /// Claude Code stops its turn on Esc.
    private func stop() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task {
            do { try await store.keys(address, ["esc"]) }
            catch { store.toast("Couldn't stop", body: error.localizedDescription, level: "error") }
        }
    }
}
