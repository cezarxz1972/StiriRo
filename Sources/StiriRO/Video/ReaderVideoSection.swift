import StiriCore
import SwiftUI

/// Video block at the top of the reader. Shows only a poster until the user presses play
/// (no preload, no autoplay); then a native AVPlayerView for MP4/HLS streams, or the outlet's
/// embed player otherwise. Every failure ends in an inline fallback card, never a crash or an
/// endless spinner, and leaving the article stops playback and releases the player.
///
/// The player controller is created only when the user presses play and lives in `State`, so
/// SwiftUI re-renders (author enrichment, feed refreshes, layout passes) never recreate it,
/// never reassign `AVPlayerView.player` and never replace the item. The parent keys this view
/// by article (`.id(article.id)`), so another article always gets a fresh section.
struct ReaderVideoSection: View {
    let video: ArticleVideo
    let article: Article
    var posterURL: URL?
    /// Switches the reader into "Mod web curat" (the article page in a clean web view).
    var onCleanWebMode: () -> Void = {}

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
    /// nil until play is pressed; dropped (with its AVPlayer) when playback stops.
    private let controllerState = State<StreamPlayerController?>(initialValue: nil)
    private var controller: StreamPlayerController? {
        get { controllerState.wrappedValue }
        nonmutating set { controllerState.wrappedValue = newValue }
    }
    /// The native stream failed and the outlet's web player took over (status line only).
    private let fellBackState = State<Bool>(initialValue: false)
    private var fellBack: Bool {
        get { fellBackState.wrappedValue }
        nonmutating set { fellBackState.wrappedValue = newValue }
    }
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
                    if let player = controller?.player {
                        StreamPlayerView(player: player)
                    }
                    if controller?.state == .loading {
                        loadingOverlay
                    }
                    if controller?.state == .stalled {
                        stalledBanner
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

            quickActionBar
        }
        .onChange(of: controller?.state) { _, state in
            // A stream that refuses to play (every candidate failed) falls back to the outlet's
            // embed player, then to the card. A stall keeps the player and shows the banner.
            guard state == .failed, mode == .stream else { return }
            switchToWebPlayer()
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
            stopPlayback()
            mode = .poster
        }
        .onDisappear {
            stopPlayback()
            mode = .poster
        }
    }

    /// Always attached under the player (poster, playback, stall, error): a status line and the
    /// two escape hatches, so a publisher that blocks embedded playback never strands the user.
    private var quickActionBar: some View {
        let status = currentStatus
        let targets = VideoFallback.browserTargets(video: safeVideo, articleURL: article.url)
        return HStack(spacing: 8) {
            Label("Video", systemImage: "play.rectangle.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.accent)
            if status != .ready {
                Label(status.label, systemImage: status.isProblem ? "exclamationmark.triangle.fill" : "dot.radiowaves.left.and.right")
                    .font(.footnote)
                    .foregroundStyle(status.isProblem ? AnyShapeStyle(Color.orange) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
                    .lineLimit(1)
                    .accessibilityLabel("Stare video: \(status.label)")
            } else if let title = video.title, !title.isEmpty {
                Text(title)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Mod web curat", systemImage: "globe") {
                // Tear the native player down before the web view takes over.
                stopPlayback()
                mode = .poster
                onCleanWebMode()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Pagina originală într-un mod web fără reclame, cu playerul sursei")
            if let direct = targets.directVideo {
                Menu("Deschide în Safari", systemImage: "safari") {
                    Button("Articolul") { openInBrowser(targets.primary) }
                    Button("Doar videoclipul") { openInBrowser(direct) }
                } primaryAction: {
                    openInBrowser(targets.primary)
                }
                .menuStyle(.button)
                .controlSize(.small)
                .fixedSize()
                .help("Deschide articolul în Safari (meniul: doar fișierul video)")
            } else {
                Button(openOnSiteTitle, systemImage: "safari") { openInBrowser(targets.primary) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Dacă sursa blochează redarea în aplicație")
            }
        }
    }

    private func openInBrowser(_ url: URL) {
        stopPlayback()
        mode = .poster
        model.openURLInSafari(url)
    }

    private var currentStatus: VideoFallback.Status {
        switch mode {
        case .poster: .ready
        case .resolving: .resolving
        case .stream:
            switch controller?.state {
            case .some(.stalled): .buffering
            case .some(.failed): .switchingToWeb
            case .some(.playing): .playing
            default: .loading
            }
        case .embed, .observatorEmbed:
            embedLoad == .loading ? (fellBack ? .switchingToWeb : .webLoading) : .webPlaying
        case .unavailable: .blocked
        }
    }

    /// Pauses, removes observers, empties and releases the AVPlayer (no buffers kept).
    private func stopPlayback() {
        resolveTask?.cancel()
        resolveTask = nil
        controller?.reset()
        controller = nil
    }

    /// The outlet's own player in a web view (Observator: the ad-free host page), or the card.
    private func switchToWebPlayer() {
        stopPlayback()
        fellBack = true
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

    /// One click to the outlet's own page, by its address: "Deschide video pe stirileprotv.ro".
    private var openOnSiteTitle: String { "Deschide video pe \(article.url.host()?.replacing("www.", with: "") ?? "site")" }

    private var hasWebPlayer: Bool { observatorGUID != nil || safeVideo?.embedURL != nil }

    /// Shown over a stream that stopped advancing and has no other stream to try. The player
    /// stays: if it recovers on its own the banner disappears.
    private var stalledBanner: some View {
        VStack {
            Spacer()
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                Text("Videoclipul s-a blocat.")
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 8)
                if hasWebPlayer {
                    Button("Încearcă player web", systemImage: "play.rectangle", action: switchToWebPlayer)
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                }
                Button("Mod web curat", systemImage: "globe") {
                    stopPlayback()
                    mode = .poster
                    onCleanWebMode()
                }
                .buttonStyle(.bordered)
                Button(openOnSiteTitle, systemImage: "safari") { openInBrowser(article.url) }
                    .buttonStyle(.bordered)
            }
            .font(.callout)
            .foregroundStyle(.white)
            .padding(10)
            .background(.black.opacity(0.75), in: .rect(cornerRadius: Theme.innerRadius))
            .padding(10)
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
                    .glassSurface(in: .circle, interactive: true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Redă videoclipul")
    }

    private var loadingOverlay: some View {
        VStack(spacing: 10) {
            Spinner(.regular).tint(.white)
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
                Text("Dacă playerul Observator rămâne blocat, un blocant de reclame din sistem sau din rețea (de exemplu un filtru DNS) îi poate opri redarea. „Mod web curat” lasă să se încarce scriptul de care are nevoie playerul; altfel, deschide-l în Safari.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            HStack(spacing: 10) {
                Button("Mod web curat", systemImage: "globe") {
                    stopPlayback()
                    mode = .poster
                    onCleanWebMode()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                Button(openOnSiteTitle, systemImage: "safari") { openInBrowser(article.url) }
                    .buttonStyle(.bordered)
            }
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
        stopPlayback()
        fellBack = false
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
            // Best stream first (Digi24: the 720p rendition), alternates after it, each with
            // the outlet's Referer and a Safari User-Agent (see `StreamPlayback.headers`).
            let player = StreamPlayerController()
            player.play(video.streamCandidates, articleURL: article.url)
            if player.state == .failed {
                if video.embedURL != nil { switchToWebPlayer() } else { mode = .unavailable }
            } else {
                controller = player
                mode = .stream
            }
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
                let player = StreamPlayerController()
                player.play([stream], articleURL: ObservatorVideo.referer, headers: ObservatorVideo.requestHeaders)
                if player.state != .failed {
                    controller = player
                    mode = .stream
                    return
                }
                player.reset()
            }
            embedLoad = .loading
            mode = .observatorEmbed(guid)
        }
    }
}
