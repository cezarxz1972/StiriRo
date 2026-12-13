import AVFoundation
import Foundation
import Observation
import StiriCore

/// Owns one AVPlayer for a direct MP4/HLS stream. Created only after the user presses play,
/// and fully released by `tearDown()` when the reader closes or switches article.
///
/// Swift 6 safety: AVFoundation delivers KVO and notifications on arbitrary threads. The
/// observation closures are created in `nonisolated` helpers so they are NOT main-actor
/// isolated (a main-actor closure called off-main traps with `dispatch_assert_queue_fail`);
/// they only hop to the main actor with a `Task`.
@Observable
@MainActor
final class StreamPlayerController {
    enum State: Equatable {
        case idle
        case loading
        case playing
        case failed
    }

    private(set) var player: AVPlayer?
    private(set) var state: State = .idle
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var failureToken: (any NSObjectProtocol)?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    /// Bumped on every play/tearDown so late callbacks from an old item are ignored.
    @ObservationIgnored private var generation = 0

    /// `headers` adds to (and overrides) the default Referer / User-Agent, e.g. the Observator
    /// CDN's `Origin`.
    func play(_ url: URL, referer: URL, headers extra: [String: String] = [:]) {
        tearDown()
        guard let safeURL = VideoURLNormalizer.normalize(url.absoluteString, relativeTo: referer) else {
            state = .failed
            return
        }
        generation += 1
        let current = generation
        // Some CDNs check the referring page; send it like a browser would.
        let headers = ["Referer": referer.absoluteString, "User-Agent": HTTPClient.userAgent]
            .merging(extra) { _, new in new }
        let asset = AVURLAsset(url: safeURL, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        // Keep the decode buffer small: this is a reader, not a TV app.
        item.preferredForwardBufferDuration = 8
        let player = AVPlayer(playerItem: item)
        player.preventsDisplaySleepDuringVideoPlayback = true

        let report: @Sendable (AVPlayerItem.Status) -> Void = { [weak self] status in
            Task { @MainActor in self?.handle(status, generation: current) }
        }
        statusObservation = Self.observeStatus(of: item, report: report)
        failureToken = Self.observeFailure(of: item) { report(.failed) }

        self.player = player
        state = .loading
        player.play()

        // A stream that never becomes ready (blocked CDN, captive portal) must not spin forever.
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            self?.handleTimeout(generation: current)
        }
    }

    /// Stops playback and drops the player, item, observers and buffers. Safe to call repeatedly.
    func tearDown() {
        generation += 1
        watchdog?.cancel()
        watchdog = nil
        statusObservation?.invalidate()
        statusObservation = nil
        if let failureToken { NotificationCenter.default.removeObserver(failureToken) }
        failureToken = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        if state != .failed { state = .idle }
    }

    func reset() {
        tearDown()
        state = .idle
    }

    private func handle(_ status: AVPlayerItem.Status, generation: Int) {
        guard generation == self.generation else { return }
        switch status {
        case .readyToPlay:
            watchdog?.cancel()
            state = .playing
        case .failed:
            state = .failed
        default:
            break
        }
    }

    private func handleTimeout(generation: Int) {
        guard generation == self.generation, state == .loading else { return }
        state = .failed
    }

    private nonisolated static func observeStatus(
        of item: AVPlayerItem,
        report: @escaping @Sendable (AVPlayerItem.Status) -> Void
    ) -> NSKeyValueObservation {
        item.observe(\.status, options: [.initial, .new]) { item, _ in
            report(item.status)
        }
    }

    private nonisolated static func observeFailure(
        of item: AVPlayerItem,
        onFailure: @escaping @Sendable () -> Void
    ) -> any NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: nil
        ) { _ in onFailure() }
    }
}
