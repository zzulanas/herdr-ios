import SwiftUI
import HerdrKit

/// What a review shows over the whole app: a picture, or the question before a link opens.
/// Presented by the root view, one per window, because the card and `MainView` go away when the
/// machine changes, and what they present can stay up without them.
@MainActor @Observable
final class ReviewPresenter {
    struct Picture: Identifiable { var id = UUID(); var place: ReviewLoader.Place, start: ReviewGallery.Start }
    struct Link { var url: URL, core: String }

    var picture: Picture?
    var link: Link?

    func close() { picture = nil; link = nil }
    /// Another machine is active now, or none.
    func close(unless core: String?) {
        if let picture, picture.place.core != core { self.picture = nil }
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
