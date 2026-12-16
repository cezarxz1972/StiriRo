import Foundation
import WebKit

/// Pauses every live player and web view when NewsRo goes idle (minimized, hidden, occluded,
/// closed, Mac asleep), so AVFoundation and WebKit release decoders, network buffering and
/// display / system sleep assertions at once. Holds everything weakly.
///
/// Playback is never resumed automatically on restore (the user presses play); web views get
/// media un-suspended and a load that was cut short by the pause is started again.
@MainActor
final class MediaIdleController {
    static let shared = MediaIdleController()

    private let players = NSHashTable<StreamPlayerController>.weakObjects()
    private let webViews = NSHashTable<WKWebView>.weakObjects()
    private(set) var isIdle = false

    func register(_ player: StreamPlayerController) {
        players.add(player)
        if isIdle { player.suspendForIdle() }
    }

    func register(_ webView: WKWebView) {
        webViews.add(webView)
    }

    func unregister(_ webView: WKWebView) {
        webViews.remove(webView)
    }

    func suspend() {
        guard !isIdle else { return }
        isIdle = true
        for player in players.allObjects { player.suspendForIdle() }
        for webView in webViews.allObjects {
            (webView.navigationDelegate as? EmbedCoordinator)?.suspendForIdle(webView)
            webView.pauseAllMediaPlayback()
            webView.setAllMediaPlaybackSuspended(true)
        }
    }

    func resume() {
        guard isIdle else { return }
        isIdle = false
        for player in players.allObjects { player.resumeAfterIdle() }
        for webView in webViews.allObjects {
            webView.setAllMediaPlaybackSuspended(false)
            (webView.navigationDelegate as? EmbedCoordinator)?.resumeAfterIdle(webView)
        }
    }
}
