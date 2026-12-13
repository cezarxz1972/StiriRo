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

    private enum Mode: Equatable {
        case poster
        case stream
        case embed(URL)
        case unavailable
    }

    /// Normalized URLs (protocol-relative, entity-escaped and relative inputs fixed), or nil.
    private var safeVideo: ArticleVideo? { VideoURLNormalizer.sanitized(video, base: article.url) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                switch mode {
                case .poster:
                    poster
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
            if let embed = safeVideo?.embedURL {
                embedLoad = .loading
                mode = .embed(embed)
            } else {
                mode = .unavailable
            }
        }
        .onChange(of: embedLoad) { _, state in
            if state == .failed, case .embed = mode { mode = .unavailable }
        }
        .onChange(of: video) { _, _ in
            // Switching article in place: drop the old player before showing the new poster.
            controller.reset()
            mode = .poster
        }
        .onDisappear {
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
        controller.reset()
        guard let video = safeVideo else {
            mode = .unavailable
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
}
