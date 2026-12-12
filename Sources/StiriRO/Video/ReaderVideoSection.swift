import AVKit
import StiriCore
import SwiftUI

/// Video block at the top of the reader. Shows only a poster until the user presses play
/// (no preload, no autoplay); then a native AVPlayer for MP4/HLS streams, or the outlet's
/// embed player otherwise. Leaving the article stops playback and releases the player.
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
    private let controllerState = State<StreamPlayerController>(initialValue: StreamPlayerController())
    private var controller: StreamPlayerController { controllerState.wrappedValue }

    private enum Mode: Equatable {
        case poster
        case stream
        case embed(URL)
        case unavailable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                switch mode {
                case .poster:
                    poster
                case .stream:
                    if let player = controller.player {
                        VideoPlayer(player: player)
                    }
                case .embed(let url):
                    EmbedPlayerView(url: url)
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
            // A stream that refuses to play falls back to the outlet's embed player.
            guard state == .failed else { return }
            controller.tearDown()
            mode = video.embedURL.map(Mode.embed) ?? .unavailable
        }
        .onDisappear {
            controller.tearDown()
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

    private var unavailable: some View {
        VStack(spacing: 10) {
            Image(systemName: "play.slash")
                .font(.title)
            Text("Videoclipul nu poate fi redat în aplicație.")
            Button("Deschide în Safari") { model.openInSafari(article) }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
        }
        .foregroundStyle(.white)
    }

    private func start() {
        switch video.kind {
        case .stream:
            controller.play(video.url, referer: article.url)
            mode = .stream
        case .embed:
            mode = .embed(video.url)
        }
    }
}
