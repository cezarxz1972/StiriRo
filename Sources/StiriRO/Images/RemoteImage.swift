import StiriCore
import SwiftUI

/// Loads an image through `ImagePipeline`, downsampled to the exact on-screen pixel size.
/// Fills its frame (crop), and shows a branded placeholder while loading.
struct RemoteImage: View {
    let url: URL?
    var source: NewsSource?
    /// When `url` is nil, the article page whose `og:image` should be used instead.
    var articleURL: URL?

    @Environment(\.displayScale) private var displayScale
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let pixelBucketState = State<Int>(initialValue: 0)
    private var pixelBucket: Int {
        get { pixelBucketState.wrappedValue }
        nonmutating set { pixelBucketState.wrappedValue = newValue }
    }
    @Environment(\.isAppIdle) private var isAppIdle
    private let loadedState = State<DecodedImage?>(initialValue: nil)
    private var loaded: DecodedImage? {
        get { loadedState.wrappedValue }
        nonmutating set { loadedState.wrappedValue = newValue }
    }
    private let resolvedURLState = State<URL?>(initialValue: nil)
    private var resolvedURL: URL? {
        get { resolvedURLState.wrappedValue }
        nonmutating set { resolvedURLState.wrappedValue = newValue }
    }

    private var effectiveURL: URL? { url ?? resolvedURL }

    var body: some View {
        let image = loaded ?? cachedImage
        let scale = displayScale
        Color.clear
            .overlay {
                ZStack {
                    ImagePlaceholder(source: source)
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
            .task(id: ResolveKey(articleURL: articleURL, idle: isAppIdle)) {
                guard !isAppIdle, url == nil, let articleURL, resolvedURL == nil else { return }
                resolvedURL = await ArticleImageResolver.shared.imageURL(forArticle: articleURL)
            }
            .task(id: LoadKey(url: effectiveURL, bucket: pixelBucket, idle: isAppIdle)) {
                // Idle (minimized / hidden): the load is cancelled and starts again on restore;
                // an image already shown stays.
                guard !isAppIdle, let url = effectiveURL, pixelBucket > 0 else { return }
                if let cached = ImagePipeline.shared.cachedImage(for: url, maxPixelSize: pixelBucket) {
                    loaded = cached
                    return
                }
                let image = await ImagePipeline.shared.image(for: url, maxPixelSize: pixelBucket)
                guard !Task.isCancelled else { return }
                withAnimation(Motion.reduced) { loaded = image }
            }
            .accessibilityHidden(true)
    }

    private var cachedImage: DecodedImage? {
        guard let url = effectiveURL, pixelBucket > 0 else { return nil }
        return ImagePipeline.shared.cachedImage(for: url, maxPixelSize: pixelBucket)
    }

    private struct ResolveKey: Equatable {
        let articleURL: URL?
        let idle: Bool
    }

    private struct LoadKey: Equatable {
        let url: URL?
        let bucket: Int
        let idle: Bool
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
