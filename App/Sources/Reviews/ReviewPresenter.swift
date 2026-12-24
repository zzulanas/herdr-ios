import SwiftUI
import HerdrKit

/// What a review shows over the whole app: a picture, a long comment, or the question before a link opens.
/// Presented by the root view, one per window, because the card and `MainView` go away when the
/// machine changes, and what they present can stay up without them.
@MainActor @Observable
final class ReviewPresenter {
    struct Picture: Identifiable { var id = UUID(); var place: ReviewLoader.Place, start: ReviewGallery.Start }
    struct Comment: Identifiable { var id = UUID(); var title: String, text: String, core: String }
    struct Link { var url: URL, core: String }

    var picture: Picture?
    var comment: Comment?
    var link: Link?

    func close() { picture = nil; comment = nil; link = nil }
    /// Another machine is active now, or none.
    func close(unless core: String?) {
        if let picture, picture.place.core != core { self.picture = nil }
        if let comment, comment.core != core { self.comment = nil }
        if let link, link.core != core { self.link = nil }
    }
}

struct ReviewPresenting: ViewModifier {
    @Environment(AppStore.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var presenter = ReviewPresenter()

    func body(content: Content) -> some View {
        content
            .environment(presenter)
            .fullScreenCover(item: $presenter.picture) { ReviewGallery(place: $0.place, start: $0.start) }
            .sheet(item: $presenter.comment) { ReviewCommentSheet(title: $0.title, text: $0.text) }
            .alert("Open \(presenter.link.flatMap { ReviewCard.Link.host(of: $0.url.absoluteString) } ?? "link")?",
                   isPresented: Binding { presenter.link != nil } set: { if !$0 { presenter.link = nil } }, presenting: presenter.link) { link in
                Button("Open") { openURL(link.url) }
                Button("Cancel", role: .cancel) {}
            } message: { Text($0.url.absoluteString) }
            // A tapped push or alert: what it leads to must not be under a picture.
            .onChange(of: store.taps) { presenter.close() }
            .onChange(of: store.reviews.core) { _, core in presenter.close(unless: core) }
    }
}

/// A comment, cut after some lines. If that hides any of it, a button opens the whole text: half
/// an answer can read like the opposite.
struct ReviewComment: View {
    var text: String, lines: Int
    var open: () -> Void
    @State private var shown: CGFloat = 0
    @State private var whole: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Always its full number of lines: with room to spare, it could be measured with two and drawn with one.
            words.lineLimit(lines).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
                .background(alignment: .topLeading) {
                    words.fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { whole = $0 }
                        .hidden()
                }
            if whole > shown + 1 {
                Button(action: open) {
                    Text("Show all").font(HF.ui(13.5, .semibold, relativeTo: .footnote)).foregroundStyle(HC.accent)
                        .frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show the whole comment")
            }
        }
    }

    // Plain text: someone else may have written it.
    private var words: some View { Text(verbatim: text).font(HF.ui(14.5)).foregroundStyle(HC.fg) }
}

private struct ReviewCommentSheet: View {
    var title: String, text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(verbatim: text).font(HF.ui(16.5)).foregroundStyle(HC.fg).lineSpacing(2).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 700, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(16)
                    .accessibilityIdentifier("whole-comment")
            }
            .background(HC.canvas)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
