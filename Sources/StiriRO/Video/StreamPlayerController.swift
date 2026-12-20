import AVFoundation
import Foundation
import Observation
import os
import StiriCore

/// Owns one AVPlayer for a direct MP4/HLS stream. Created only after the user presses play,
/// and fully released by `tearDown()` when the reader closes or switches article.
///
/// Never freezes silently:
/// - every request carries the outlet's Referer and a Safari User-Agent (`StreamPlayback.headers`);
/// - `AVURLAssetPreferPreciseDurationAndTimingKey` is off, so AVFoundation never scans a whole MP4;
/// - item status, `timeControlStatus`, stalls, failures and the error log are observed;
/// - a `StallDetector` samples the position once a second while playback is wanted: a stream that
///   does not advance for 4 s (15 s before the first frame) or fails moves to the next candidate
///   URL once, at the same position; when none is left the state becomes `.stalled` (a banner
///   offers the web player and Safari) or `.failed`.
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
        /// Stuck with no stream left to try; the player stays (it may still recover).
        case stalled
        case failed
    }

    private(set) var player: AVPlayer?
    private(set) var state: State = .idle
    /// The candidate currently playing (0 = the extractor's preferred stream).
    private(set) var candidateIndex = 0

    @ObservationIgnored private var candidates: [URL] = []
    @ObservationIgnored private var articleURL: URL?
    @ObservationIgnored private var extraHeaders: [String: String] = [:]
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var tokens: [any NSObjectProtocol] = []
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var detector = StallDetector()
    @ObservationIgnored private var wantsPlayback = false
    /// Loaded while the app was idle: start playing when it is visible again.
    @ObservationIgnored private var startOnRestore = false
    /// Bumped on every load/tearDown so late callbacks from an old item are ignored.
    @ObservationIgnored private var generation = 0

    private nonisolated static let log = Logger(subsystem: "ro.stiri.app", category: "video")
    /// Forward buffer while watching (a reader, not a TV app) and while the app is idle.
    private static let activeForwardBuffer: TimeInterval = 8
    private static let idleForwardBuffer: TimeInterval = 1

    init() {
        MediaIdleController.shared.register(self)
    }

    // MARK: App idle

    /// Window minimized / hidden / Mac asleep: pause now, stop holding the display awake and cut
    /// forward buffering so AVFoundation releases decoders, network and power assertions.
    func suspendForIdle() {
        guard let player else { return }
        if player.timeControlStatus != .paused { player.pause() }
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.currentItem?.preferredForwardBufferDuration = Self.idleForwardBuffer
        wantsPlayback = false
        monitor?.cancel()
        monitor = nil
    }

    /// Back on screen: normal buffering again. Playback resumes only when the user presses play.
    func resumeAfterIdle() {
        player?.currentItem?.preferredForwardBufferDuration = Self.activeForwardBuffer
        // A fallback stream that was loaded while idle starts now (the user had pressed play).
        if startOnRestore, let player {
            startOnRestore = false
            wantsPlayback = true
            detector.reset(at: now, position: player.currentItem?.currentTime().seconds)
            player.play()
            startMonitor(generation: generation)
        }
    }

    /// Plays the first of `streams`, falling back to the next on failure or stall.
    /// `headers` adds to (and overrides) the outlet headers, e.g. the Observator CDN's `Origin`.
    func play(_ streams: [URL], articleURL: URL, headers extra: [String: String] = [:]) {
        tearDown()
        candidates = streams.compactMap { VideoURLNormalizer.normalize($0.absoluteString, relativeTo: articleURL) }
        self.articleURL = articleURL
        extraHeaders = extra
        candidateIndex = 0
        guard !candidates.isEmpty else {
            state = .failed
            return
        }
        load(index: 0, resumeAt: nil)
    }

    /// Convenience for a single stream.
    func play(_ url: URL, referer: URL, headers extra: [String: String] = [:]) {
        play([url], articleURL: referer, headers: extra)
    }

    var hasAlternateLeft: Bool { candidateIndex + 1 < candidates.count }

    /// Stops playback and drops the player, item, observers and buffers. Safe to call repeatedly.
    func tearDown() {
        generation += 1
        wantsPlayback = false
        startOnRestore = false
        monitor?.cancel()
        monitor = nil
        observations.forEach { $0.invalidate() }
        observations = []
        tokens.forEach { NotificationCenter.default.removeObserver($0) }
        tokens = []
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        if state != .failed { state = .idle }
    }

    func reset() {
        tearDown()
        candidates = []
        candidateIndex = 0
        state = .idle
    }

    // MARK: Loading

    private func load(index: Int, resumeAt position: CMTime?) {
        guard candidates.indices.contains(index), let articleURL else {
            state = .failed
            return
        }
        // Drop the previous item's observers and buffers, keep the candidate list.
        let keepCandidates = candidates, keepArticle = articleURL, keepHeaders = extraHeaders
        tearDown()
        candidates = keepCandidates
        self.articleURL = keepArticle
        extraHeaders = keepHeaders
        candidateIndex = index
        generation += 1
        let current = generation
        let url = candidates[index]

        let headers = StreamPlayback.headers(forStream: url, articleURL: articleURL)
            .merging(extraHeaders) { _, new in new }
        let asset = AVURLAsset(url: url, options: [
            "AVURLAssetHTTPHeaderFieldsKey": headers,
            AVURLAssetPreferPreciseDurationAndTimingKey: false,
        ])
        let item = AVPlayerItem(asset: asset)
        // A reader, not a TV app: a few seconds ahead is enough and keeps memory low.
        item.preferredForwardBufferDuration = MediaIdleController.shared.isIdle ? Self.idleForwardBuffer : Self.activeForwardBuffer
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        player.preventsDisplaySleepDuringVideoPlayback = true

        let reportStatus: @Sendable (Int) -> Void = { [weak self] raw in
            Task { @MainActor in self?.handleItemStatus(raw, generation: current) }
        }
        let reportControl: @Sendable (Int) -> Void = { [weak self] raw in
            Task { @MainActor in self?.handleTimeControl(raw, generation: current) }
        }
        let reportEvent: @Sendable (PlayerEvent) -> Void = { [weak self] event in
            Task { @MainActor in self?.handle(event, generation: current) }
        }
        observations = [
            Self.observeStatus(of: item, report: reportStatus),
            Self.observeTimeControl(of: player, report: reportControl),
        ]
        tokens = Self.observeEvents(of: item, report: reportEvent)

        self.player = player
        state = .loading
        detector = StallDetector()
        wantsPlayback = true
        detector.reset(at: now, position: position.map(\.seconds) ?? 0)
        if let position, position.isValid, position.seconds > 1 {
            player.seek(to: position, toleranceBefore: .positiveInfinity, toleranceAfter: .zero)
        }
        guard !MediaIdleController.shared.isIdle else {
            // Started just as the window went away: stay paused until the user presses play.
            wantsPlayback = false
            player.preventsDisplaySleepDuringVideoPlayback = false
            startOnRestore = true
            return
        }
        player.play()
        startMonitor(generation: current)
        let total = candidates.count
        Self.log.debug("Playing candidate \(index, privacy: .public) of \(total, privacy: .public)")
    }

    /// Next candidate at the same position, or the final state when none is left.
    private func recover(stalled: Bool, generation: Int) {
        guard generation == self.generation else { return }
        if hasAlternateLeft {
            let position = player?.currentTime()
            let reason = stalled ? "stalled" : "failed"
            Self.log.info("Stream \(reason, privacy: .public); trying the next candidate")
            load(index: candidateIndex + 1, resumeAt: position)
        } else if stalled, player != nil {
            state = .stalled
        } else {
            tearDown()
            state = .failed
        }
    }

    // MARK: Monitoring

    /// Monotonic seconds (unaffected by wall-clock changes).
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Samples the position once a second while playback is wanted. Exits on tearDown.
    private func startMonitor(generation: Int) {
        monitor?.cancel()
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, generation == self.generation else { return }
                self.tick(generation: generation)
            }
        }
    }

    private func tick(generation: Int) {
        guard let player, let item = player.currentItem, wantsPlayback else { return }
        let position = item.currentTime().seconds
        let duration = item.duration
        let atEnd = duration.isNumeric && duration.seconds.isFinite && position >= duration.seconds - 0.5
        switch detector.sample(at: now, position: position.isFinite ? position : 0, atEnd: atEnd) {
        case .healthy:
            if state == .stalled, detector.hasStarted, player.timeControlStatus == .playing { state = .playing }
        case .stalled:
            recover(stalled: true, generation: generation)
        }
    }

    private func handleItemStatus(_ raw: Int, generation: Int) {
        guard generation == self.generation else { return }
        switch AVPlayerItem.Status(rawValue: raw) {
        case .readyToPlay:
            if state == .loading { state = .playing }
        case .failed:
            if let message = player?.currentItem?.error?.localizedDescription {
                Self.log.error("Item failed: \(message, privacy: .public)")
            }
            recover(stalled: false, generation: generation)
        default:
            break
        }
    }

    private func handleTimeControl(_ raw: Int, generation: Int) {
        guard generation == self.generation, let player else { return }
        switch AVPlayer.TimeControlStatus(rawValue: raw) {
        case .paused:
            // A user pause (or the end) is not a stall: stop sampling until playback resumes,
            // and let the display sleep.
            player.preventsDisplaySleepDuringVideoPlayback = false
            wantsPlayback = false
            monitor?.cancel()
            monitor = nil
        case .playing:
            player.preventsDisplaySleepDuringVideoPlayback = true
            if !wantsPlayback { resume(generation: generation) }
            if state == .loading || state == .stalled { state = .playing }
        case .waitingToPlayAtSpecifiedRate:
            if !wantsPlayback { resume(generation: generation) }
            if let reason = player.reasonForWaitingToPlay?.rawValue {
                Self.log.debug("Waiting: \(reason, privacy: .public)")
            }
        default:
            break
        }
    }

    private func resume(generation: Int) {
        wantsPlayback = true
        detector.reset(at: now, position: player?.currentItem?.currentTime().seconds)
        if monitor == nil { startMonitor(generation: generation) }
    }

    enum PlayerEvent: Sendable {
        case failedToPlayToEnd
        case stalled
        case errorLogged
    }

    private func handle(_ event: PlayerEvent, generation: Int) {
        guard generation == self.generation else { return }
        switch event {
        case .failedToPlayToEnd:
            recover(stalled: false, generation: generation)
        case .stalled:
            // AVPlayer rebuffers by itself; the detector decides if it lasts too long.
            Self.log.debug("Playback stalled (rebuffering)")
        case .errorLogged:
            player?.currentItem?.fetchErrorLog { log in
                guard let last = log?.events.last else { return }
                let code = last.errorStatusCode, comment = last.errorComment ?? ""
                Self.log.info("Stream error \(code, privacy: .public): \(comment, privacy: .public)")
            }
        }
    }

    // MARK: Observation helpers (nonisolated: called on AVFoundation's threads)

    private nonisolated static func observeStatus(
        of item: AVPlayerItem,
        report: @escaping @Sendable (Int) -> Void
    ) -> NSKeyValueObservation {
        item.observe(\.status, options: [.initial, .new]) { item, _ in
            report(item.status.rawValue)
        }
    }

    private nonisolated static func observeTimeControl(
        of player: AVPlayer,
        report: @escaping @Sendable (Int) -> Void
    ) -> NSKeyValueObservation {
        player.observe(\.timeControlStatus, options: [.new]) { player, _ in
            report(player.timeControlStatus.rawValue)
        }
    }

    private nonisolated static func observeEvents(
        of item: AVPlayerItem,
        report: @escaping @Sendable (PlayerEvent) -> Void
    ) -> [any NSObjectProtocol] {
        let center = NotificationCenter.default
        return [
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: nil) { _ in
                report(.failedToPlayToEnd)
            },
            center.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: item, queue: nil) { _ in
                report(.stalled)
            },
            center.addObserver(forName: AVPlayerItem.newErrorLogEntryNotification, object: item, queue: nil) { _ in
                report(.errorLogged)
            },
        ]
    }
}
