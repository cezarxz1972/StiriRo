import Foundation

/// Escape hatches for stubborn video players: which page "Mod web curat" opens and with which
/// blocker, what "Deschide în Safari" opens, and the Romanian status line under the player.
public enum VideoFallback {
    /// Content-blocker profile for the clean web mode.
    public enum Blocking: Sendable, Hashable {
        /// Ads, trackers and overlays blocked, ad-like elements hidden.
        case full
        /// Trackers blocked but the player's ad SDK allowed and nothing hidden: Observator's Antena
        /// player swaps in an "adblocker detected" clip when Google IMA cannot load.
        case playerSafe
    }

    /// Players known to refuse playback behind a full ad blocker.
    public static func blocking(for source: NewsSource?, hasVideo: Bool) -> Blocking {
        source == .observator && hasVideo ? .playerSafe : .full
    }

    /// The page "Mod web curat" opens: the article itself, where the outlet's own player runs
    /// first-party (embed pages often refuse to play outside their parent page).
    public static func cleanWebURL(articleURL: URL) -> URL {
        articleURL
    }

    /// What "Deschide în Safari" opens in one click (the article), plus a direct video file the
    /// browser can play on its own, when there is one that needs no signed token or Referer.
    public static func browserTargets(video: ArticleVideo?, articleURL: URL) -> (primary: URL, directVideo: URL?) {
        guard let video, video.kind == .stream, video.url.scheme?.lowercased() == "https",
              !ObservatorVideo.isObservator(video.url), NewsSource(articleURL: articleURL) != .observator else {
            return (articleURL, nil)
        }
        let path = video.url.path().lowercased()
        let playable = path.hasSuffix(".mp4") || path.hasSuffix(".m3u8") || path.hasSuffix(".mov")
        // Signed / expiring URLs break when reopened elsewhere.
        let query = video.url.query()?.lowercased() ?? ""
        let signed = ["token", "signature", "expires", "sig=", "hdnts", "hash="].contains(where: query.contains)
        return (articleURL, playable && !signed ? video.url : nil)
    }

    /// Player phase shown as a short Romanian status line (never a silent black box).
    public enum Status: Sendable, Equatable {
        case ready
        case resolving
        case loading
        case buffering
        case playing
        case switchingToWeb
        case webLoading
        case webPlaying
        case blocked

        public var label: String {
            switch self {
            case .ready: "Gata de redare"
            case .resolving: "Se caută fluxul video…"
            case .loading: "Se încarcă…"
            case .buffering: "Se reîncarcă (buffering)…"
            case .playing: "Se redă"
            case .switchingToWeb: "Trec la playerul web…"
            case .webLoading: "Se încarcă playerul web…"
            case .webPlaying: "Player web"
            case .blocked: "Blocat de site sau de rețea"
            }
        }

        /// Shown with a warning tint.
        public var isProblem: Bool { self == .buffering || self == .blocked || self == .switchingToWeb }
    }
}
