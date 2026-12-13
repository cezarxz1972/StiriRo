import StiriCore
import SwiftUI

/// Video block at the top of the reader. Shows only a poster until the user presses play
/// (no preload, no autoplay); then a native AVPlayerView for MP4/HLS streams, or the outlet's
/// embed player otherwise. Every failure ends in an inline fallback card, never a crash or an
/// endless spinner, and leaving the article stops playback and releases the player.
struct ReaderVideoSection: View {
    let video: ArticleVideo
    let article: Article
    var posterURL: URL?

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let modeState = State<Mode>(initialValue: .poster)
    private var mode: Mode {
        get { modeState.wrappedValue }
        nonmutating set { modeState.wrappedValue = newValue }
    }
    private let embedLoadState = State<EmbedLoadState>(initialValue: .loading)
    private var embedLoad: EmbedLoadState {
        get { embedLoadState.wrappedValue }
        nonmutating set { embedLoadState.wrappedValue = newValue }
    }
    private let controllerState = State<StreamPlayerController>(initialValue: StreamPlayerController())
    private var controller: StreamPlayerController { controllerState.wrappedValue }
    private let resolveTaskState = State<Task<Void, Never>?>(initialValue: nil)
    private var resolveTask: Task<Void, Never>? {
        get { resolveTaskState.wrappedValue }
        nonmutating set { resolveTaskState.wrappedValue = newValue }
    }

    private enum Mode: Equatable {
        case poster
        /// Fetching Observator's signed stream URL after the user pressed play.
        case resolving
        case stream
        case embed(URL)
        /// Observator's ad-free player script hosted locally (stream resolution failed).
        case observatorEmbed(String)
        case unavailable
    }

    /// Observator (Antena) video id, when this is an Observator player.
    private var observatorGUID: String? {
        ObservatorVideo.guid(from: video.url) ?? video.embedURL.flatMap(ObservatorVideo.guid(from:))
    }

    /// Normalized URLs (protocol-relative, entity-escaped and relative inputs fixed), or nil.
    private var safeVideo: ArticleVideo? { VideoURLNormalizer.sanitized(video, base: article.url) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                switch mode {
                case .poster:
                    poster
                case .resolving:
                    Color.black
                    loadingOverlay
                case .stream:
                    if let player = controller.player {
                        StreamPlayerView(player: player)
                    }
                    if controller.state == .loading {
                        loadingOverlay
                    }
                case .embed(let url):
                    EmbedPlayerView(url: url) { state in embedLoad = state }
                    if embedLoad == .loading {
                        loadingOverlay
                    }
                case .observatorEmbed(let guid):
                    if let page = ObservatorVideo.embedPageURL(guid: guid) {
                        EmbedPlayerView(url: page, observatorGUID: guid) { state in embedLoad = state }
                    }
                    if embedLoad == .loading {
                        loadingOverlay
                    }
                case .unavailable:
                    unavailable
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .background(.black)
            .clipShape(.rect(cornerRadius: Theme.cornerRadius))
            .animation(Motion.standard(reduceMotion: reduceMotion), value: mode)

            HStack(spacing: 8) {
                Label("Video", systemImage: "play.rectangle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                if let title = video.title, !title.isEmpty {
                    Text(title)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button("Deschide în Safari", systemImage: "safari") {
                    model.openInSafari(article)
                }
                .buttonStyle(.borderless)
                .font(.footnote)
                .help("Dacă sursa blochează redarea în aplicație")
            }
        }
        .onChange(of: controller.state) { _, state in
            // A stream that refuses to play falls back to the outlet's embed player, then to the card.
            guard state == .failed, mode == .stream else { return }
            controller.reset()
            if let guid = observatorGUID {
                embedLoad = .loading
                mode = .observatorEmbed(guid)
            } else if let embed = safeVideo?.embedURL {
                embedLoad = .loading
                mode = .embed(embed)
            } else {
                mode = .unavailable
            }
        }
        .onChange(of: embedLoad) { _, state in
            guard state == .failed else { return }
            switch mode {
            case .embed, .observatorEmbed: mode = .unavailable
            default: break
            }
        }
        .onChange(of: video) { _, _ in
            // Switching article in place: drop the old player before showing the new poster.
            resolveTask?.cancel()
            resolveTask = nil
            controller.reset()
            mode = .poster
        }
        .onDisappear {
            resolveTask?.cancel()
            resolveTask = nil
            controller.reset()
            mode = .poster
        }
    }

    private var poster: some View {
        Button(action: start) {
            ZStack {
                RemoteImage(url: video.posterURL ?? posterURL, source: article.source)
                LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .center, endPoint: .bottom)
                Image(systemName: "play.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 76, height: 76)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Redă videoclipul")
    }

    private var loadingOverlay: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.regular).tint(.white)
            Text("Se încarcă videoclipul…")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.85))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.55))
        .allowsHitTesting(false)
    }

    private var unavailable: some View {
        VStack(spacing: 12) {
            Image(systemName: "play.slash")
                .font(.title)
            Text("Videoclipul nu poate fi redat în aplicație.")
                .font(.callout)
            if observatorGUID != nil {
                Text("Dacă playerul Observator rămâne blocat, un blocant de reclame din sistem sau din rețea (de exemplu un filtru DNS) îi poate opri redarea. Îl poți deschide în Safari.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            Button("Deschide videoclipul în Safari", systemImage: "safari") { model.openInSafari(article) }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
            Button("Încearcă din nou") { start() }
                .buttonStyle(.borderless)
                .foregroundStyle(.white.opacity(0.8))
        }
        .foregroundStyle(.white)
        .padding()
    }

    /// Runs on the main actor (SwiftUI button action). Never force-unwraps: a video whose URLs
    /// cannot be made safe goes straight to the fallback card.
    private func start() {
        resolveTask?.cancel()
        resolveTask = nil
        controller.reset()
        guard let video = safeVideo else {
            mode = .unavailable
            return
        }
        if let guid = observatorGUID {
            startObservator(guid: guid)
            return
        }
        switch video.kind {
        case .stream:
            controller.play(video.url, referer: article.url)
            mode = controller.state == .failed ? .unavailable : .stream
        case .embed:
            embedLoad = .loading
            mode = .embed(video.url)
        }
    }

    /// Observator: resolve the signed HLS stream now (it expires) and play it natively, with the
    /// Referer/Origin the Antena CDN expects. No ads, no IMA, no web view. If that fails, host
    /// the ad-free player script with the player-safe rules; if that fails too, the fallback card.
    private func startObservator(guid: String) {
        mode = .resolving
        resolveTask = Task {
            let stream = await ObservatorStreamResolver().resolve(guid: guid)
            guard !Task.isCancelled, mode == .resolving else { return }
            if let stream {
                controller.play(stream, referer: ObservatorVideo.referer, headers: ObservatorVideo.requestHeaders)
                if controller.state != .failed {
                    mode = .stream
                    return
                }
                controller.reset()
            }
            embedLoad = .loading
            mode = .observatorEmbed(guid)
        }
    }
}
