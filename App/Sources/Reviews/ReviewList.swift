import SwiftUI
import HerdrKit

/// Home's "To review": the newest cards that wait for an answer. Nothing when there are none.
struct ToReviewSection: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        if let core = store.reviews.core {
            switch store.reviews.list {
            case .index(let index):
                let shelf = ReviewShelf(index)
                if !shelf.rows.isEmpty {
                    SectionLabel(title: "To review", count: shelf.waiting, tint: HC.accent)
                    ReviewRows(entries: shelf.rows, core: core)
                    if shelf.hasMore { AllReviewsButton(tint: HC.accent) }
                }
            case .unreadable(let why):
                SectionLabel(title: "To review")
                ReviewNote(symbol: "exclamationmark.triangle", text: "This version can't read the reviews on \(store.machineTitle).", detail: why)
            case nil:
                EmptyView()
            }
        }
    }
}

/// The way to answered cards when nothing waits: one quiet row at the end of Home's lists.
struct PastReviewsRow: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        if ReviewShelf(store.reviews.index).onlyAnswered { AllReviewsButton(tint: HC.muted).padding(.top, 12) }
    }
}

private struct AllReviewsButton: View {
    @Environment(Navigator.self) private var nav
    var tint: Color

    var body: some View {
        Button { nav.open(.reviews) } label: {
            HStack(spacing: 6) {
                Text("All reviews").font(HF.ui(14.5, .medium))
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                Spacer()
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

struct ReviewRows: View {
    @Environment(Navigator.self) private var nav
    var entries: [ReviewIndex.Entry]
    var core: String

    var body: some View {
        CardList(items: entries, insetSeparator: 70) { entry in
            let place = ReviewLoader.Place(core: core, card: entry.id)
            Button { nav.open(.review(place)) } label: { ReviewRow(entry: entry, place: place) }
                .buttonStyle(RowButtonStyle(selected: nav.selection == .review(place)))
        }
    }
}

private struct ReviewRow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    var entry: ReviewIndex.Entry
    var place: ReviewLoader.Place
    @State private var picture: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize { thumbnail }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(HF.ui(15.5, .medium)).foregroundStyle(HC.fg)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                Text(subtitle).font(HF.ui(12.5, relativeTo: .caption)).foregroundStyle(HC.muted)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(HC.dim)
        }
        .multilineTextAlignment(.leading)
        .padding(.vertical, 8)
        .frame(minHeight: 60)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .task(id: store.reviews.isOnline(place.core)) {
            if picture == nil { picture = await store.reviews.rowPicture(place) }
        }
    }

    private var thumbnail: some View {
        ZStack {
            HC.raised
            if let picture {
                Image(uiImage: picture).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: entry.kind.symbol).font(.system(size: 17)).foregroundStyle(HC.muted)
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(.rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(HC.border, lineWidth: 1))
        .accessibilityHidden(true)
    }

    private var subtitle: String {
        var parts = [entry.kind.title]
        if let agent = store.reviewAgent(entry.terminal, created: entry.created, core: place.core) { parts.append(store.displayName(of: agent)) }
        if let since = herdrSince(Date(timeIntervalSince1970: Double(entry.created))) { parts.append(since) }
        return parts.joined(separator: " · ")
    }
}

/// Every card on the list, also the answered ones.
struct ReviewList: View {
    @Environment(AppStore.self) private var store
    @Environment(Navigator.self) private var nav

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
        }
        .background(HC.canvas)
        // As on Home: below the list, so it doesn't move the rows under a finger.
        .safeAreaInset(edge: .bottom) {
            ConnectionBanner().padding(.horizontal, 16).frame(maxWidth: 560)
                .animation(.smooth(duration: 0.25), value: store.phase)
        }
        .refreshable { await store.refresh() }
        .navigationTitle("Reviews")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Looks like a `CardList`, but each row is the lazy stack's own child: there can be 100, and
    /// each loads its card and picture when it's made.
    private func rows(_ entries: [ReviewIndex.Entry], _ core: String) -> some View {
        ForEach(entries) { entry in
            let place = ReviewLoader.Place(core: core, card: entry.id)
            let first = entry.id == entries.first?.id, last = entry.id == entries.last?.id
            let card = RoundedRectangle(cornerRadius: HM.cardRadius)
            // Pushed, also on iPad, so Back returns to this list.
            Button { nav.path.append(.review(place)) } label: { ReviewRow(entry: entry, place: place) }
                .buttonStyle(RowButtonStyle())
                .padding(.horizontal, 14)
                .overlay(alignment: .bottom) {
                    if !last { Rectangle().fill(HC.border).frame(height: HM.hairline).padding(.leading, 70) }
                }
                // The part of one tall card that is behind this row.
                .background {
                    card.fill(HC.background).overlay(card.strokeBorder(HC.border, lineWidth: 1))
                        .padding(.top, first ? 0 : -2 * HM.cardRadius).padding(.bottom, last ? 0 : -2 * HM.cardRadius)
                }
                .clipped()
        }
    }

    @ViewBuilder private var content: some View {
        switch store.reviews.list {
        case .index(let index):
            let waiting = index.cards.filter { $0.state == .waiting }, answered = index.cards.filter { $0.state == .answered }
            if index.cards.isEmpty {
                ReviewMessage(symbol: "tray", title: "No reviews",
                              text: "When an agent on \(store.machineTitle) publishes its work for review, it shows up here.")
            }
            if let core = store.reviews.core {
                if !waiting.isEmpty {
                    SectionLabel(title: "To review", count: waiting.count, tint: HC.accent)
                    rows(waiting, core)
                }
                if !answered.isEmpty {
                    SectionLabel(title: "Answered", count: answered.count)
                    rows(answered, core)
                }
            }
            if !index.problems.isEmpty {
                ReviewNote(symbol: "exclamationmark.triangle",
                           text: index.problems.count == 1 ? "1 review can't be read and isn't listed." : "\(index.problems.count) reviews can't be read and aren't listed.",
                           detail: index.problems.first)
                    .padding(.top, 18)
            }
        case .unreadable(let why):
            ReviewMessage(symbol: "exclamationmark.triangle", title: "This version can't read these reviews", text: why)
        case nil:
            // First: a read cut off by a lost connection failed too, and trying again needs a connection.
            if store.phase == .connected, store.reviews.core == nil {
                ReviewMessage(symbol: "tray", title: "No reviews", text: "\(store.machineTitle) doesn't say which machine it is. Updating herdr-core there may help.")
            } else if store.phase != .connected {
                ReviewMessage(symbol: "bolt.horizontal.circle", title: "Not connected", text: "The reviews load when \(store.machineTitle) is connected.")
            } else if let why = store.reviews.failure {
                ReviewMessage(symbol: "exclamationmark.triangle", title: "Couldn't load the reviews", text: why, action: ("Try again", { store.reviews.refresh() }))
            } else {
                ReviewMessage(title: "Loading the reviews…")
            }
        }
    }
}

/// A whole screen's worth of "nothing to show, because". Without a symbol: still working on it.
struct ReviewMessage: View {
    var symbol: String?
    var title: String
    var text: String?
    var action: (title: String, run: @MainActor () -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 32, weight: .light)).foregroundStyle(HC.muted).accessibilityHidden(true)
            } else {
                Spinner(color: HC.working, size: 22).accessibilityHidden(true)
            }
            Text(title).font(HF.ui(17, .medium)).foregroundStyle(HC.fg)
            if let text { Text(text).font(HF.ui(14.5)).foregroundStyle(HC.muted) }
            if let action {
                Button(action: action.run) { Text(action.title).touchLabel() }.buttonStyle(.glass).font(HF.ui(15, .medium))
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }
}

/// A line that explains something, in a card.
struct ReviewNote: View {
    var symbol: String
    var text: String
    var detail: String?
    var retry: (@MainActor () -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(HC.muted).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(text).font(HF.ui(14, .medium)).foregroundStyle(HC.fg)
                if let detail { Text(detail).font(HF.ui(12.5, relativeTo: .caption)).foregroundStyle(HC.muted) }
                if let retry {
                    Button(action: retry) {
                        Text("Try again").font(HF.ui(14, .semibold)).foregroundStyle(HC.accent)
                            .frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .herdrCard()
    }
}
