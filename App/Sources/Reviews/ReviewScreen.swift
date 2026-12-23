import SwiftUI
import HerdrKit

/// One card: what was done, what the agent asks, and what there is to see.
struct ReviewScreen: View {
    let place: ReviewLoader.Place
    @Environment(AppStore.self) private var store
    @Environment(Navigator.self) private var nav
    @Environment(ReviewPresenter.self) private var presenter
    @Environment(\.openURL) private var openURL
    @State private var card: ReviewCard?
    @State private var error: ReviewLoadError?
    /// The machine doesn't have it any more, though this phone does.
    @State private var gone = false
    @State private var attempt = 0

    /// What makes it worth loading again.
    private struct LoadKey: Hashable { var online: Bool, listed: Bool, attempt: Int }

    var body: some View {
        let entry = store.reviews.entry(place)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let card {
                    header(card, answered: entry?.state == .answered)
                    if let ask = card.ask { question(ask, answered: entry?.state == .answered) }
                    else if entry?.state == .waiting, let agent { whereToAnswer(agent, asked: false) }
                    ForEach(Array(card.blocks.enumerated()), id: \.offset) { _, block in self.block(block) }
                    if !card.links.isEmpty { links(card.links) }
                } else {
                    unavailable(entry)
                }
            }
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(HC.canvas)
        .navigationTitle((card?.kind ?? entry?.kind)?.title ?? "Review")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { if let agent { openAgent(agent) } }
        .task(id: LoadKey(online: store.reviews.isOnline(place.core), listed: entry != nil, attempt: attempt)) { await load() }
        .onAppear { store.reviews.opened(place) }
        .onDisappear {
            // Not when it's only covered, as by its agent: Back returns to it.
            let covered = store.reviews.core == place.core && (nav.selection == .review(place) || nav.path.contains(.review(place)))
            if !covered { store.reviews.left(place, gone: gone) }
        }
    }

    private func show(_ start: ReviewGallery.Start) { presenter.picture = ReviewPresenter.Picture(place: place, start: start) }

    private func load() async {
        do {
            let loaded = try await store.reviews.card(place)
            if card != loaded { card = loaded }
            error = nil
            gone = await store.reviews.isGone(place)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            self.error = error as? ReviewLoadError ?? .failed(error.localizedDescription)
        }
    }

    // MARK: Parts

    private func header(_ card: ReviewCard, answered: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(meta(card, answered: answered)).font(HF.ui(13, .medium, relativeTo: .footnote)).foregroundStyle(HC.muted)
            Text(card.title).font(HF.ui(25, .bold, relativeTo: .title)).foregroundStyle(HC.fg)
                .accessibilityAddTraits(.isHeader)
            Text(card.summary).font(HF.ui(16.5)).foregroundStyle(HC.fg).lineSpacing(2)
            if gone {
                ReviewNote(symbol: "trash", text: "This review was deleted on \(store.machineTitle).",
                           detail: "Pictures that weren't loaded before can't be shown.")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }

    private func meta(_ card: ReviewCard, answered: Bool) -> String {
        var parts: [String] = answered ? ["Answered"] : []
        if let agent { parts.append(store.displayName(of: agent)) }
        if let since = herdrSince(Date(timeIntervalSince1970: Double(card.created))) { parts.append("\(since) ago") }
        return parts.joined(separator: " · ")
    }

    private func whereToAnswer(_ address: String, asked: Bool) -> some View {
        Text(!isAgent(address) ? "The agent isn't running any more. Its terminal is still open."
             : asked ? "Answer in the agent's terminal." : "Reply in the agent's terminal.").font(HF.ui(13, relativeTo: .footnote)).foregroundStyle(HC.muted)
    }

    private func question(_ ask: String, answered: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("The agent asks").font(HF.ui(12.5, .semibold, relativeTo: .footnote)).foregroundStyle(HC.accent)
            Text(ask).font(HF.ui(17, .semibold)).foregroundStyle(HC.fg)
            if agent == nil, isOnline {
                Text("Its terminal isn't there any more.").font(HF.ui(13, relativeTo: .footnote)).foregroundStyle(HC.muted)
            } else if let agent, !answered {
                whereToAnswer(agent, asked: true)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(HC.accent.opacity(0.1), in: .rect(cornerRadius: HM.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: HM.cardRadius).strokeBorder(HC.accent.opacity(0.35), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func block(_ block: ReviewCard.Block) -> some View {
        switch block {
        case .compare(let before, let after, let caption):
            ReviewCompare(place: place, before: before, after: after, caption: caption, open: show)
        case .image(let src, let alt, let caption):
            ReviewImageBlock(place: place, name: src, alt: alt, caption: caption, open: show)
        case .facts(let facts):
            ReviewFacts(facts: facts)
        case .text(let md):
            // Its images aren't loaded: the inline text only keeps their descriptions.
            ChatMarkdown(text: md)
                .environment(\.openURL, OpenURLAction { url in
                    if ReviewCard.Link.host(of: url.absoluteString) != nil { presenter.link = ReviewPresenter.Link(url: url, core: place.core) }
                    else { store.toast("Link not opened", body: "Only plain https links open from a review.", level: "error") }
                    return .handled
                })
        }
    }

    private func links(_ links: [ReviewCard.Link]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(links.enumerated()), id: \.offset) { i, link in
                if i > 0 { Rectangle().fill(HC.border).frame(height: HM.hairline).padding(.leading, 42) }
                Button { openURL(link.url) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "link").font(.system(size: 14, weight: .medium)).foregroundStyle(HC.muted).frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(link.title).font(HF.ui(15.5, .medium)).foregroundStyle(HC.fg)
                            Text(link.host).font(HF.ui(12.5, relativeTo: .caption)).foregroundStyle(HC.muted)
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 6)
                        Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(HC.muted)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .frame(minHeight: 52)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isLink)
                .accessibilityLabel("\(link.title), opens \(link.host)")
            }
        }
        .herdrCard()
    }

    // MARK: Nothing to show

    @ViewBuilder private func unavailable(_ entry: ReviewIndex.Entry?) -> some View {
        if let entry {
            Text(entry.title).font(HF.ui(25, .bold, relativeTo: .title)).foregroundStyle(HC.fg)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
        }
        let machine = store.machineTitle
        let again: (title: String, run: @MainActor () -> Void) = ("Try again", { error = nil; attempt += 1 })
        switch error {
        case nil:
            ReviewMessage(title: "Loading the review…")
        case .offline:
            ReviewMessage(symbol: "bolt.horizontal.circle", title: "Not on this phone yet",
                          text: "The review loads when \(machine) is connected. Reviews you have opened before also open offline.",
                          action: ("Connect", { store.reconnect() }))
        case .deleted, .missing:
            ReviewMessage(symbol: "trash", title: "This review was deleted", text: "It isn't on \(machine) any more.")
        case .unreadable(let why):
            ReviewMessage(symbol: "exclamationmark.triangle", title: "This version can't show this review", text: why)
        case .tooBig:
            ReviewMessage(symbol: "exclamationmark.triangle", title: "This review is too big to show")
        case .cut:
            ReviewMessage(symbol: "exclamationmark.triangle", title: "Couldn't load the review", text: "Only a part of it arrived.", action: again)
        case .failed(let why):
            ReviewMessage(symbol: "exclamationmark.triangle", title: "Couldn't load the review", text: why, action: again)
        }
    }

    // MARK: The agent

    private var isOnline: Bool { store.reviews.isOnline(place.core) }

    private var agent: String? {
        if let card { return store.reviewAgent(card.terminal, created: card.created, core: place.core) }
        return store.reviews.entry(place).flatMap { store.reviewAgent($0.terminal, created: $0.created, core: place.core) }
    }

    /// Its terminal stays when an agent exits, with a shell in it.
    private func isAgent(_ address: String) -> Bool { ProgramCatalog.info(store.programKey(of: address))?.isAgent ?? false }

    private func openAgent(_ address: String) -> some View {
        Button { nav.path.append(.terminal(address)) } label: {
            Text(isAgent(address) ? "Open agent" : "Open terminal").font(HF.ui(16, .semibold)).foregroundStyle(HC.accentFg)
                .frame(maxWidth: 420, minHeight: 50)
        }
        .buttonStyle(.plain)
        .contentShape(.capsule)
        .glassEffect(.regular.tint(HC.accent).interactive(), in: .capsule)
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }
}

/// Label and value per line; one above the other at accessibility sizes.
private struct ReviewFacts: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var facts: [ReviewCard.Fact]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(facts.enumerated()), id: \.offset) { i, fact in
                if i > 0 { Rectangle().fill(HC.border).frame(height: HM.hairline).padding(.leading, 14) }
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 14))
                layout {
                    Text(fact.label).foregroundStyle(HC.muted)
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    Text(fact.value).font(HF.ui(14.5, .medium)).foregroundStyle(HC.fg).monospacedDigit()
                        .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                }
                .font(HF.ui(14.5))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .accessibilityElement(children: .combine)
            }
        }
        .herdrCard()
    }
}
