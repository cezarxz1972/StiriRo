import AVFoundation
import Observation
import StiriCore

/// Owns one AVPlayer for a direct MP4/HLS stream. Created only after the user presses play,
/// and fully released by `tearDown()` when the reader closes or switches article.
@Observable
@MainActor
final class StreamPlayerController {
    enum State: Equatable {
        case idle
        case playing
        case failed
    }

    private(set) var player: AVPlayer?
    private(set) var state: State = .idle
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?

    func play(_ url: URL, referer: URL) {
        tearDown()
        // Some CDNs check the referring page; send it like a browser would.
        let headers = ["Referer": referer.absoluteString, "User-Agent": HTTPClient.userAgent]
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        // Keep the decode buffer small: this is a reader, not a TV app.
        item.preferredForwardBufferDuration = 8
        let player = AVPlayer(playerItem: item)
        player.preventsDisplaySleepDuringVideoPlayback = true
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let failed = item.status == .failed
            Task { @MainActor in
                if failed { self?.state = .failed }
            }
        }
        self.player = player
        state = .playing
        player.play()
    }

    /// Stops playback and drops the player, item and buffers.
    func tearDown() {
        statusObservation?.invalidate()
        statusObservation = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        if state != .failed { state = .idle }
    }
}
