import StiriCore
import SwiftUI

/// Loads an image through `ImagePipeline`, downsampled to the exact on-screen pixel size.
/// Fills its frame (crop), and shows a branded placeholder while loading.
struct RemoteImage: View {
    let url: URL?
    var source: NewsSource?
    /// The article page whose own image is used when `url` is nil or does not load.
    var articleURL: URL?
    /// Shown when there is no `url` and the page has no picture either.
    var fallbackURL: URL?

    @Environment(\.displayScale) private var displayScale
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let pixelBucketState = State<Int>(initialValue: 0)
    private var pixelBucket: Int {
        get { pixelBucketState.wrappedValue }
        nonmutating set { pixelBucketState.wrappedValue = newValue }
    }
    @Environment(\.isAppIdle) private var isAppIdle
    @Environment(\.pictureRetry) private var pictureRetry
    /// What the picture on screen was loaded for. A view given another article or another picture
    /// shows the placeholder at once, never what it showed before.
    private struct Address: Equatable, Sendable {
        var url: URL?
        var article: URL?
    }
    private var address: Address { Address(url: url, article: articleURL) }
    private let loadedState = State<PictureSlot<Address, DecodedImage>>(initialValue: PictureSlot())
    /// The page image standing in for a missing or broken thumbnail, with the page it belongs to.
    private struct Resolved: Equatable {
        var address: Address
        var image: URL
    }
    private let resolvedState = State<Resolved?>(initialValue: nil)
    private var resolved: Resolved? {
        get { resolvedState.wrappedValue }
        nonmutating set { resolvedState.wrappedValue = newValue }
    }

    private var effectiveURL: URL? {
        if let resolved, resolved.address == address { return resolved.image }
        return url
    }

    var body: some View {
        let image = loadedState.wrappedValue.picture(for: address) ?? cachedImage
        let scale = displayScale
        Color.clear
            .overlay {
                ZStack {
                    // Gone once the picture is there: nothing is drawn under it while scrolling.
                    if image == nil { ImagePlaceholder(source: source) }
                    if let image {
                        Image(decorative: image.cgImage, scale: displayScale)
                            .resizable()
                            .scaledToFill()
                            .transition(.opacity)
                    }
                }
            }
            .clipped()
            .onGeometryChange(for: Int.self) { proxy in
                ImagePipeline.bucket(Int((max(proxy.size.width, proxy.size.height * 1.6) * scale).rounded()))
            } action: { bucket in
                pixelBucket = bucket
            }
            .task(id: LoadKey(url: url, articleURL: articleURL, fallbackURL: fallbackURL, bucket: pixelBucket, idle: isAppIdle, retry: pictureRetry)) {
                // Idle (minimized / hidden): nothing new starts, and it starts again on restore;
                // an image already shown stays.
                guard !isAppIdle, pixelBucket > 0 else { return }
                await load()
            }
            // Lazy stacks keep the state of rows scrolled away, which would hold every picture seen so
            // far. The capped cache keeps the recent ones; `task` loads the picture again on return.
            .onDisappear { loadedState.wrappedValue.clear() }
            .accessibilityHidden(true)
    }

    /// The given thumbnail, else (none given, or it failed) the article page's own image.
    private func load() async {
        let start = ContinuousClock.now
        if let target = effectiveURL {
            if let cached = ImagePipeline.shared.cachedImage(for: target, maxPixelSize: pixelBucket) {
                loadedState.wrappedValue.fill(cached, for: address)
                return
            }
            if let image = await ImagePipeline.shared.image(for: target, maxPixelSize: pixelBucket) {
                show(image, askedAt: start)
                return
            }
        }
        guard !Task.isCancelled else { return }
        if let articleURL, resolved?.address != address,
           let found = await ArticleImageResolver.shared.imageURL(forArticle: articleURL, replacing: url) {
            let image = await ImagePipeline.shared.image(for: found, maxPixelSize: pixelBucket)
            guard !Task.isCancelled else { return }
            if let image {
                resolved = Resolved(address: address, image: found)
                show(image, askedAt: start)
                return
            }
        }
        guard !Task.isCancelled else { return }
        if url == nil, let fallbackURL, let image = await ImagePipeline.shared.image(for: fallbackURL, maxPixelSize: pixelBucket) {
            show(image, askedAt: start)
            return
        }
        guard !Task.isCancelled else { return }
        loadedState.wrappedValue.clear()
    }

    /// A picture that took a while fades in; one that was on disk is simply there, so scrolling back
    /// (or onto pictures fetched ahead) runs no animation.
    private func show(_ image: DecodedImage, askedAt start: ContinuousClock.Instant) {
        guard !Task.isCancelled else { return }
        if start.duration(to: .now) < .milliseconds(120) || ScrollActivity.shared.isScrolling {
            loadedState.wrappedValue.fill(image, for: address)
        } else {
            withAnimation(Motion.reduced) { loadedState.wrappedValue.fill(image, for: address) }
        }
    }

    private var cachedImage: DecodedImage? {
        guard let url = effectiveURL, pixelBucket > 0 else { return nil }
        return ImagePipeline.shared.cachedImage(for: url, maxPixelSize: pixelBucket)
    }

    private struct LoadKey: Equatable {
        let url: URL?
        let articleURL: URL?
        let fallbackURL: URL?
        let bucket: Int
        let idle: Bool
        /// Pictures already here come straight from memory.
        let retry: Int
    }
}

/// Soft brand-tinted gradient with the outlet's own mark, shown while a photo loads.
struct ImagePlaceholder: View {
    var source: NewsSource?

    var body: some View {
        let tint = source.map(Theme.brand) ?? .gray
        LinearGradient(
            colors: [tint.opacity(0.35), tint.opacity(0.12)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay {
            if let source {
                SourceMark(source: source, size: 44)
                    .opacity(0.55)
            }
        }
    }
}
