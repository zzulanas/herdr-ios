import SwiftUI
import UIKit
import HerdrKit

/// The tallest a picture gets inside a card; full screen shows all of it.
private let tallest: CGFloat = 480

private struct PictureKey: Hashable { var name: String, online: Bool, attempt: Int }

/// Loads `name` into `picture`, again when the connection is back or `attempt` changes.
private struct PictureLoading: ViewModifier {
    @Environment(AppStore.self) private var store
    let name: String, place: ReviewLoader.Place, attempt: Int
    @Binding var picture: ReviewStore.Picture

    func body(content: Content) -> some View {
        content.task(id: PictureKey(name: name, online: store.reviews.isOnline(place.core), attempt: attempt)) {
            if picture.image != nil, !picture.isPreview { return }
            await store.reviews.load(name, at: place) { picture = $0 }
        }
    }
}

/// The space of a picture that isn't there: still loading, or why not.
private struct PicturePlaceholder: View {
    @Environment(AppStore.self) private var store
    var error: ReviewLoadError?
    var label: String?
    var retry: @MainActor () -> Void

    var body: some View {
        VStack(spacing: 8) {
            if let label { Text(label).font(HF.ui(12.5, .semibold, relativeTo: .caption)).foregroundStyle(HC.muted) }
            if let error {
                Image(systemName: "photo.badge.exclamationmark").font(.system(size: 24, weight: .light)).foregroundStyle(HC.muted)
                    .accessibilityHidden(true)
                Text(error.picture(on: store.machineTitle)).font(HF.ui(14)).foregroundStyle(HC.muted).multilineTextAlignment(.center)
                if error.isWorthRetrying { Button(action: retry) { Text("Try again").touchLabel() }.buttonStyle(.glass).font(HF.ui(14, .semibold)) }
            } else {
                Spinner(color: HC.working, size: 20).accessibilityLabel("Loading picture")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 180)
        .background(HC.raised, in: .rect(cornerRadius: HM.rowRadius))
        .overlay(RoundedRectangle(cornerRadius: HM.rowRadius).strokeBorder(HC.border, lineWidth: 1))
    }
}

/// Caption, and a word about a picture that is only its small version.
private struct PictureFooter: View {
    @Environment(AppStore.self) private var store
    var caption: String?
    var pictures: [ReviewStore.Picture]
    var retry: @MainActor () -> Void

    var body: some View {
        if let caption {
            Text(caption).font(HF.ui(13, relativeTo: .footnote)).foregroundStyle(HC.muted).fixedSize(horizontal: false, vertical: true)
        }
        if let error = pictures.first(where: { $0.isPreview && $0.error != nil })?.error {
            ReviewNote(symbol: "photo.badge.exclamationmark", text: "Only a small preview", detail: error.picture(on: store.machineTitle),
                       retry: error.worthRetrying(retry))
        }
    }
}

struct ReviewImageBlock: View {
    let place: ReviewLoader.Place, name: String, alt: String?, caption: String?
    var open: (ReviewGallery.Start) -> Void
    @State private var picture = ReviewStore.Picture()
    @State private var attempt = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let image = picture.image {
                Button { open(.init(pages: [.init(name: name, title: nil, alt: alt, caption: caption)])) } label: {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(.rect(cornerRadius: HM.rowRadius))
                        .overlay(RoundedRectangle(cornerRadius: HM.rowRadius).strokeBorder(HC.border, lineWidth: 1))
                        .frame(maxWidth: .infinity, maxHeight: tallest)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(alt ?? "Picture without a description")
                .accessibilityAddTraits(.isImage)
                .accessibilityHint("Opens full screen")
            } else {
                PicturePlaceholder(error: picture.error, label: nil, retry: retry)
            }
            PictureFooter(caption: caption, pictures: [picture], retry: retry)
        }
        .modifier(PictureLoading(name: name, place: place, attempt: attempt, picture: $picture))
    }

    private func retry() { picture.error = nil; attempt += 1 }
}

// MARK: Before and after

struct ReviewCompare: View {
    let place: ReviewLoader.Place, before: String, after: String, caption: String?
    var open: (ReviewGallery.Start) -> Void
    @State private var old = ReviewStore.Picture()
    @State private var new = ReviewStore.Picture()
    @State private var attempt = 0
    /// How much of the picture is "before", from the left.
    @State private var split: CGFloat = 0.5

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let a = old.image, let b = new.image {
                CompareSlider(before: a, after: b, caption: caption, split: $split)
                    .overlay(alignment: .bottomTrailing) { fullScreen }
                    .frame(maxWidth: .infinity)
            } else if old.error != nil || new.error != nil {
                // One of them is missing: a slider would pass off the other as the whole story.
                half("Before", before, old)
                half("After", after, new)
            } else {
                PicturePlaceholder(retry: retry)
            }
            PictureFooter(caption: caption, pictures: [old, new], retry: retry)
        }
        .modifier(PictureLoading(name: before, place: place, attempt: attempt, picture: $old))
        .modifier(PictureLoading(name: after, place: place, attempt: attempt, picture: $new))
    }

    private func retry() { old.error = nil; new.error = nil; attempt += 1 }

    @ViewBuilder private func half(_ label: String, _ name: String, _ picture: ReviewStore.Picture) -> some View {
        if let image = picture.image {
            Button { open(.init(pages: [.init(name: name, title: label, alt: nil, caption: caption)])) } label: {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                    .overlay(alignment: .topLeading) { CompareTag(text: label) }
                    .clipShape(.rect(cornerRadius: HM.rowRadius))
                    .frame(maxWidth: .infinity, maxHeight: tallest)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(label) picture\(caption.map { ", \($0)" } ?? "")")
            .accessibilityAddTraits(.isImage)
            .accessibilityHint("Opens full screen")
        } else {
            PicturePlaceholder(error: picture.error, label: label, retry: retry)
        }
    }

    private var fullScreen: some View {
        Button {
            // Starts with the one that shows more.
            open(.init(pages: [.init(name: before, title: "Before", alt: nil, caption: caption),
                               .init(name: after, title: "After", alt: nil, caption: caption)], page: split > 0.5 ? 0 : 1))
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 32, height: 32).background(.black.opacity(0.62), in: .circle)
                .frame(width: 48, height: 48).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Before and after, full screen")
    }
}

private struct CompareTag: View {
    var text: String
    var body: some View {
        Text(text).font(HF.ui(12, .semibold, relativeTo: .caption)).foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.black.opacity(0.62), in: .capsule)
            .padding(8)
            .fixedSize()
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)     // both fit on a narrow picture
    }
}

/// "Before" on the left of the line, "after" on the right. Drag the line, or tap to swap.
/// Only the line takes drags, so the card still scrolls from anywhere else.
private struct CompareSlider: View {
    let before: UIImage, after: UIImage, caption: String?
    @Binding var split: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Both at the same width; the frame is as tall as the taller one.
    private var ratio: CGFloat { min(before.size.width / before.size.height, after.size.width / after.size.height) }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width, x = width * split
            ZStack(alignment: .topLeading) {
                picture(after, geo.size)
                picture(before, geo.size).mask(alignment: .leading) { Rectangle().frame(width: x) }
                HStack {
                    CompareTag(text: "Before").opacity(split > 0.25 ? 1 : 0)
                    Spacer(minLength: 0)
                    CompareTag(text: "After").opacity(split < 0.75 ? 1 : 0)
                }
                Rectangle().fill(.white).frame(width: 2, height: geo.size.height)
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .offset(x: min(max(x - 1, 0), width - 2))
                Circle().fill(.white).frame(width: 32, height: 32)
                    .shadow(color: .black.opacity(0.35), radius: 3)
                    .overlay { Image(systemName: "chevron.left.chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(.black) }
                    .frame(width: 44, height: geo.size.height)
                    .contentShape(.rect)
                    .offset(x: min(max(x, 22), width - 22) - 22)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("compare")).onChanged {
                        split = min(max($0.location.x / width, 0), 1)
                    })
            }
            .contentShape(.rect)
            .onTapGesture(perform: swap)
            .coordinateSpace(.named("compare"))
        }
        .aspectRatio(ratio, contentMode: .fit)
        .frame(maxWidth: tallest * ratio)       // by its width, so the border fits the picture
        .clipShape(.rect(cornerRadius: HM.rowRadius))
        .overlay(RoundedRectangle(cornerRadius: HM.rowRadius).strokeBorder(HC.border, lineWidth: 1).allowsHitTesting(false))
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("compare")
        .accessibilityLabel("Before and after\(caption.map { ", \($0)" } ?? "")")
        .accessibilityValue(value)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: split = max(0, split - 0.25)
            case .decrement: split = min(1, split + 0.25)
            @unknown default: break
            }
        }
        .accessibilityAction(named: "Swap before and after", swap)
    }

    private var value: String {
        switch split {
        case 0: "Showing after"
        case 1: "Showing before"
        default: "\(Int(((1 - split) * 100).rounded())) percent after"
        }
    }

    private func swap() {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { split = split > 0.5 ? 0 : 1 }
    }

    private func picture(_ image: UIImage, _ size: CGSize) -> some View {
        Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(HC.raised)
    }
}

// MARK: Full screen

struct ReviewGallery: View {
    struct Page: Hashable { var name: String, title: String?, alt: String?, caption: String? }
    struct Start { var pages: [Page]; var page = 0 }

    let place: ReviewLoader.Place, pages: [Page]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var page: Int

    init(place: ReviewLoader.Place, start: Start) {
        self.place = place
        pages = start.pages
        _page = State(initialValue: start.page)
    }

    var body: some View {
        TabView(selection: $page) {
            ForEach(pages.indices, id: \.self) { i in GalleryPage(place: place, page: pages[i]).tag(i).ignoresSafeArea() }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .ignoresSafeArea()
        .background(.black)
        .overlay(alignment: .top) {
            HStack {
                if pages.count > 1 {
                    Picker("Picture", selection: $page.animation()) {
                        ForEach(pages.indices, id: \.self) { Text(pages[$0].title ?? "\($0 + 1)").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 220)
                    .background(.black.opacity(0.62), in: .capsule)     // readable on a light picture too
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .contentShape(.circle)
                .background(.black.opacity(0.62), in: .circle)
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, 16)
        }
        .overlay(alignment: .bottom) {
            if let caption = pages[page].caption {
                Text(caption).font(HF.ui(14, .medium)).foregroundStyle(.white).multilineTextAlignment(.center)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : nil)      // the card has all of it; here it would cover the picture
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.black.opacity(0.62), in: .rect(cornerRadius: HM.chipRadius))
                    .padding(.horizontal, 16)
                    .allowsHitTesting(false)
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

private struct GalleryPage: View {
    @Environment(AppStore.self) private var store
    let place: ReviewLoader.Place, page: ReviewGallery.Page
    @State private var image: UIImage?
    /// Shown when the picture itself can't be.
    @State private var preview: UIImage?
    @State private var error: ReviewLoadError?
    @State private var attempt = 0

    var body: some View {
        ZStack {
            Color.black
            if let shown = image ?? preview {
                ZoomableImage(image: shown, label: [page.title, page.alt ?? page.caption].compactMap { $0 }.joined(separator: ", "))
                    .overlay(alignment: .top) { if image == nil, let error { previewNote(error) } }
            } else {
                PicturePlaceholder(error: error, retry: { error = nil; attempt += 1 }).padding(24)
            }
        }
        .task(id: PictureKey(name: page.name, online: store.reviews.isOnline(place.core), attempt: attempt)) {
            guard image == nil else { return }
            do {
                image = try await store.reviews.picture(page.name, at: place, size: .full, priority: .tapped)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                preview = await store.reviews.preview(page.name, at: place)
                self.error = error as? ReviewLoadError ?? .failed(error.localizedDescription)
            }
        }
    }

    /// Below the bar with Close, which the page reaches under.
    private func previewNote(_ error: ReviewLoadError) -> some View {
        ReviewNote(symbol: "photo.badge.exclamationmark", text: "Only a small preview", detail: error.picture(on: store.machineTitle),
                   retry: error.worthRetrying { self.error = nil; attempt += 1 })
            .padding(.horizontal, 16)
            .padding(.top, 120)
    }
}

/// Pinch to zoom, double-tap to zoom in and out.
private struct ZoomableImage: UIViewRepresentable {
    var image: UIImage
    var label: String

    func makeUIView(context: Context) -> ZoomView { ZoomView() }
    func updateUIView(_ view: ZoomView, context: Context) { view.show(image, label: label.isEmpty ? "Picture without a description" : label) }
}

private final class ZoomView: UIScrollView, UIScrollViewDelegate {
    private let picture = UIImageView()
    private var laidOut = CGSize.zero

    init() {
        super.init(frame: .zero)
        delegate = self
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        picture.contentMode = .scaleAspectFit
        picture.isUserInteractionEnabled = true
        picture.isAccessibilityElement = true
        picture.accessibilityTraits = .image
        picture.accessibilityIdentifier = "zoomed-picture"
        addSubview(picture)
        let twice = UITapGestureRecognizer(target: self, action: #selector(toggle))
        twice.numberOfTapsRequired = 2
        addGestureRecognizer(twice)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ image: UIImage, label: String) {
        picture.accessibilityLabel = label
        guard picture.image !== image else { return }
        picture.image = image
        laidOut = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Also runs while scrolling: only a new size (rotation) starts over.
        guard bounds.size != laidOut, bounds.width > 0, bounds.height > 0,
              let size = picture.image?.size, size.width > 0, size.height > 0 else { return }
        laidOut = bounds.size
        let fit = min(bounds.width / size.width, bounds.height / size.height)
        let fill = max(bounds.width / size.width, bounds.height / size.height)
        minimumZoomScale = 1
        zoomScale = 1
        picture.frame = CGRect(x: 0, y: 0, width: size.width * fit, height: size.height * fit)
        contentSize = picture.frame.size
        // A long screenshot has to be readable: at least twice the size that fills the screen.
        maximumZoomScale = max(4, 2 * fill / fit)
        center()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

    private func center() {
        let x = max(0, (bounds.width - picture.frame.width) / 2), y = max(0, (bounds.height - picture.frame.height) / 2)
        contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    @objc private func toggle(_ tap: UITapGestureRecognizer) {
        if zoomScale > 1.01 { setZoomScale(1, animated: true); return }
        let scale = min(maximumZoomScale, max(2.5, max(bounds.width / picture.frame.width, bounds.height / picture.frame.height)))
        let point = tap.location(in: picture), size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }
}
