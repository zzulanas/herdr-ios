import SwiftUI
import UIKit
import HerdrKit

/// At the bottom of a card: Approve, Comment and Terminal, then what became of the answer.
struct ReviewAnswerBar: View {
    let place: ReviewLoader.Place
    /// Nil while it isn't loaded: nothing to answer yet.
    var card: ReviewCard?
    var gone: Bool
    /// The card's terminal, if it's still there.
    var agent: String?
    @Environment(AppStore.self) private var store
    @Environment(Navigator.self) private var nav
    @Environment(ReviewPresenter.self) private var presenter
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var writing = false
    @State private var copied = false
    @FocusState private var focused: Bool

    private var reviews: ReviewStore { store.reviews }
    private var reply: ReviewReply? { reviews.replies[place] }
    private var online: Bool { reviews.isOnline(place.core) }
    private var draft: String { reviews.replies.draft(at: place) }
    private var saving: Bool { reply?.stage == .saving }

    var body: some View {
        content
            .frame(maxWidth: 700)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 6)
            // Bigger than this, the bar would cover the card.
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .onChange(of: reply?.stage) { _, stage in
                if stage == .saved || stage == .notFirst { writing = false }
                if let status { AccessibilityNotification.Announcement([status.title, status.detail].compactMap { $0 }.joined(separator: ". ")).post() }
            }
    }

    @ViewBuilder private var content: some View {
        if let status {
            statusPanel(status)
        } else if card != nil, !gone {
            VStack(spacing: 8) {
                if let line = hint { note(line.text, isError: line.isError) }
                if writing { composer } else { buttons }
            }
        } else if agent != nil {
            terminalButton(wide: true)
        }
    }

    // MARK: Before an answer

    private var hint: (text: String, isError: Bool)? {
        if case .notSaved(let why) = reply?.stage { return ("Not saved: \(why).", true) }
        if writing, let why = ReviewReplies.problem(with: draft) { return ("Can't be saved: \(why).", true) }
        if !online { return ("You can answer when \(store.machineTitle) is connected.\(draft.isEmpty ? "" : " Your comment is kept.")", false) }
        return nil
    }

    private func note(_ s: String, isError: Bool) -> some View {
        Text(s).font(HF.ui(13, .medium, relativeTo: .footnote)).foregroundStyle(isError ? HC.fg : HC.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button { if let card { reviews.answer(card, at: place, .approve) } } label: {
                HStack(spacing: 7) {
                    if saving { ProgressView().controlSize(.small).tint(HC.fg) } else { Image(systemName: "checkmark") }
                    Text(saving ? "Saving…" : "Approve").lineLimit(1).minimumScaleFactor(0.7)
                }
                .font(HF.ui(16, .semibold)).foregroundStyle(ink(canAnswer))
                .frame(maxWidth: .infinity, minHeight: 50)
                .contentShape(.capsule)
            }
            .buttonStyle(UnfadedButton())
            .glassEffect(.regular.tint(fill(canAnswer)).interactive(), in: .capsule)
            .disabled(!canAnswer)
            .accessibilityHint("Saves your approval and tells the agent. It does nothing else.")
            side("Comment", "text.bubble") { writing = true; focused = true }
                .disabled(saving)
            if agent != nil { terminalButton(wide: false) }
        }
    }

    private var canAnswer: Bool { online && !saving }

    /// "Saving…" is there to be read, and the glass under it is lighter than its tint: grey was 3.5:1 there.
    private func ink(_ enabled: Bool) -> Color { enabled ? HC.accentFg : saving ? HC.fg : HC.muted }
    private func fill(_ enabled: Bool) -> Color { HC.accent.opacity(enabled ? 1 : 0.2) }

    private func side(_ title: String, _ symbol: String, wide: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Group {
                if typeSize.isAccessibilitySize, !wide { Image(systemName: symbol).frame(minWidth: 26) }
                else { Text(title).lineLimit(1).minimumScaleFactor(0.7) }
            }
            .font(HF.ui(16, .semibold)).foregroundStyle(HC.fg)
            .padding(.horizontal, 14)
            .frame(maxWidth: wide ? .infinity : nil, minHeight: 50)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel(title)
    }

    @ViewBuilder private func terminalButton(wide: Bool) -> some View {
        if let agent {
            side("Terminal", "terminal", wide: wide) { nav.path.append(.terminal(agent)) }
                .accessibilityIdentifier("review-terminal")      // the agent's screen has a "Terminal" too
        }
    }

    /// Return makes a new line here: a comment can be long, and it can't be taken back.
    private var composer: some View {
        let text = Binding { draft } set: { reviews.replies.setDraft($0, at: place) }
        let ready = canAnswer && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && ReviewReplies.problem(with: draft) == nil
        return HStack(alignment: .bottom, spacing: 8) {
            Button { writing = false; focused = false } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(HC.fg).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain).contentShape(.circle)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Close comment")
            TextField("Comment", text: text, prompt: .placeholder("Comment", onGlass: true), axis: .vertical)
                .font(HF.ui(15.5))
                .lineLimit(1...6)
                .focused($focused)
                .disabled(saving)
                .accessibilityIdentifier("review-comment")
                .padding(.horizontal, 16).padding(.vertical, 12)
                .glassEffect(.regular, in: .rect(cornerRadius: 22))
            Button { if let card { reviews.answer(card, at: place, .comment) } } label: {
                Group {
                    if saving { ProgressView().controlSize(.small).tint(HC.fg) }
                    else { Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold)) }
                }
                .foregroundStyle(ink(ready)).frame(width: 44, height: 44)
            }
            .buttonStyle(UnfadedButton()).contentShape(.circle)
            .glassEffect(.regular.tint(fill(ready)).interactive(), in: .circle)
            .disabled(!ready)
            .accessibilityLabel("Send comment")
            .accessibilityIdentifier("review-send")
        }
    }

    // MARK: After it

    private struct Status {
        var symbol: String, title: String
        var detail: String?
        /// The comment that is saved. Untrusted like the card: shown as plain text, already checked and
        /// limited in length by `ReviewAnswer`.
        var quote: String?
        /// The person's own comment, which isn't saved anywhere else.
        var dropped: String?
        var busy = false
        var again: (title: String, run: () -> Void)?
    }

    private var status: Status? {
        guard let reply else { return answeredElsewhere }
        let done = reply.verdict == .approve ? "Approved" : "Comment saved"
        let symbol = reply.verdict == .approve ? "checkmark.circle.fill" : "text.bubble.fill"
        switch reply.stage {
        case .saving: return nil
        case .notSaved: return answeredElsewhere
        case .saveUnknown:
            return Status(symbol: "questionmark.circle", title: "This may not be saved",
                          detail: "There was no answer from \(store.machineTitle). Trying again is safe: it can't be saved twice.",
                          again: card.map { card in ("Try again", { reviews.saveAgain(card, at: place) }) })
        case .notFirst:
            var s = answeredElsewhere ?? Status(symbol: "checkmark.circle", title: "Already answered")
            s.detail = "Another answer was there first, so your \(reply.verdict == .approve ? "approval" : "comment") wasn't saved or sent."
            s.dropped = reply.verdict == .comment ? reply.text : nil
            return s
        case .saved, .telling:
            return Status(symbol: symbol, title: done, detail: "Saved. Telling the agent…", busy: true)
        case .told:
            return Status(symbol: symbol, title: done, detail: reply.verdict == .approve ? "The agent has been told." : "The agent has been told to read your comment.")
        case .maybeTold:
            return Status(symbol: symbol, title: done,
                          detail: "Saved. The agent may or may not have been told, and the message may still arrive. Check its terminal: this isn't sent a second time.")
        case .notTold(let why):
            return Status(symbol: symbol, title: done, detail: "Saved; the agent hasn't been told yet. \(text(why))",
                          again: why.isWorthRetrying ? card.map { card in ("Tell the agent", { reviews.tell(card, at: place) }) } : nil)
        }
    }

    private var answeredElsewhere: Status? {
        guard reviews.isAnswered(place) else { return nil }
        guard let answer = reviews.answers[place] ?? nil else { return Status(symbol: "checkmark.circle", title: "Already answered") }
        let since = herdrSince(Date(timeIntervalSince1970: Double(answer.at))).map { "Answered \($0) ago. This app can't see whether the agent was told." }
        return switch answer.verdict {
        case .approve: Status(symbol: "checkmark.circle.fill", title: "Approved", detail: since, quote: answer.text.isEmpty ? nil : answer.text)
        case .comment: Status(symbol: "text.bubble.fill", title: "Commented", detail: since, quote: answer.text)
        }
    }

    private func text(_ why: ReviewReply.Reason) -> String {
        switch why {
        case .waitingOnChoice: "It's waiting on a choice in its terminal. Answer that first."
        case .offline: "\(store.machineTitle) isn't connected."
        case .interrupted: "The app didn't get to that."
        case .refused(let why): "\(why)."
        case .agent(.noTerminal): "The review doesn't say which terminal it's in."
        case .agent(.gone): "Its terminal isn't there any more."
        case .agent(.ended): "It isn't running any more."
        case .agent(.startedLater): "What runs in its terminal now started after this review, so it may be another agent."
        case .agent(.noStatus): "It doesn't report whether it's waiting on a choice, and a message could answer one."
        case .agent(.cannotTell): "The app couldn't check that the same agent is still in its terminal."
        }
    }

    private func label(_ s: String) -> some View {
        Text(s).font(HF.ui(13, .semibold, relativeTo: .footnote)).foregroundStyle(HC.muted).fixedSize(horizontal: false, vertical: true)
    }
    private func comment(_ s: String, _ title: String, alone: Bool) -> some View {
        // Few enough for two comments to fit upright at the largest text size.
        let lines = typeSize.isAccessibilitySize ? (alone ? 3 : 2) : (alone ? 8 : 5)
        return ReviewComment(text: s, lines: lines) {
            presenter.comment = .init(title: title, text: s, core: place.core)
        }
    }

    /// Its text scrolls when there's no room for all of it, as on a phone on its side; the buttons stay in view.
    private func statusPanel(_ s: Status) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            UpToItsContent {
                ScrollView { statusText(s) }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollIndicatorsFlash(onAppear: true)
                    .accessibilityIdentifier("review-status")
            }
            if s.again != nil || agent != nil {
                HStack(spacing: 8) {
                    if let again = s.again {
                        Button(action: again.run) {
                            Text(again.title).font(HF.ui(16, .semibold)).foregroundStyle(ink(online)).lineLimit(1).minimumScaleFactor(0.7)
                                .frame(maxWidth: .infinity, minHeight: 46).contentShape(.capsule)
                        }
                        .buttonStyle(UnfadedButton())
                        .background(fill(online), in: .capsule)
                        .disabled(!online)
                    }
                    terminalButton(wide: s.again == nil)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }

    private func statusText(_ s: Status) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: s.symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(HC.accent).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.title).font(HF.ui(16, .semibold)).foregroundStyle(HC.fg)
                    if let detail = s.detail { Text(detail).font(HF.ui(13.5, relativeTo: .footnote)).foregroundStyle(HC.muted) }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if s.busy { ProgressView().controlSize(.small) }
            }
            .accessibilityElement(children: .combine)
            if let quote = s.quote {
                VStack(alignment: .leading, spacing: 3) {
                    if s.dropped != nil { label("The saved comment:") }
                    comment(quote, "Saved comment", alone: s.dropped == nil)
                }
            }
            if let dropped = s.dropped {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        label("Your comment, not saved:")
                        Spacer(minLength: 0)
                        Button { UIPasteboard.general.string = dropped; copied = true } label: {
                            Text(copied ? "Copied" : "Copy").font(HF.ui(13.5, .semibold, relativeTo: .footnote)).foregroundStyle(HC.accent)
                                .frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(copied ? "Copied your comment" : "Copy your comment")
                    }
                    comment(dropped, "Not saved", alone: s.quote == nil)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A scroll view as high as what's in it, or as the room there is if that's less.
private struct UpToItsContent: SwiftUI.Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let content = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? content.width, height: min(content.height, proposal.height ?? .infinity))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
