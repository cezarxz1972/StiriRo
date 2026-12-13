import Foundation

/// Pure, platform-independent rules for playing a direct stream: which HTTP headers each
/// outlet's CDN expects, and when a stream counts as stalled. The macOS player
/// (`StreamPlayerController`) applies them; keeping them here makes them unit-testable on Linux.
public enum StreamPlayback {
    /// Headers for an `AVURLAsset` (`AVURLAssetHTTPHeaderFieldsKey`), like Safari would send for a
    /// `<video>` on the article page. The Referer is the outlet's origin (Digi24 pages declare
    /// `referrer: origin-when-crossorigin`, so the browser never sends the full article URL to
    /// the CDN). HLS segments are fetched with XHR by the sites' players, so they also get Origin.
    public static func headers(forStream stream: URL, articleURL: URL) -> [String: String] {
        if ObservatorVideo.isObservator(articleURL) || ObservatorVideo.isObservator(stream) || isAntenaCDN(stream) {
            return ObservatorVideo.requestHeaders
        }
        let origin = Self.origin(of: articleURL) ?? Self.origin(of: stream) ?? "https://\(articleURL.host() ?? "")"
        var headers = [
            "Referer": origin + "/",
            "User-Agent": HTTPClient.userAgent,
            "Accept": "*/*",
            "Accept-Language": "ro-RO,ro;q=0.9,en;q=0.5",
        ]
        if stream.pathExtension.lowercased() == "m3u8" { headers["Origin"] = origin }
        return headers
    }

    /// `https://www.digi24.ro` for any page on that host.
    static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        return "https://\(host)"
    }

    private static func isAntenaCDN(_ url: URL) -> Bool {
        url.host()?.lowercased().hasSuffix("antenaplay.ro") == true
    }
}

/// Decides when a playing stream is stuck. Fed about once a second with the player's position
/// while the user wants playback (not paused). A stream is **stalled** when its position has
/// not advanced for `stallLimit` once it has started, or never started within `startupLimit`.
/// A user pause, a seek or reaching the end resets the clock, so those are never reported.
public struct StallDetector: Sendable, Equatable {
    public enum Verdict: Sendable, Equatable {
        case healthy
        case stalled
    }

    public var stallLimit: TimeInterval
    public var startupLimit: TimeInterval
    /// Smallest position change (seconds) that counts as progress.
    public var tolerance: Double

    private var lastPosition: Double?
    private var lastProgressAt: TimeInterval?
    private var startedAt: TimeInterval?
    public private(set) var hasStarted = false
    public private(set) var reported = false

    public init(stallLimit: TimeInterval = 4, startupLimit: TimeInterval = 15, tolerance: Double = 0.05) {
        self.stallLimit = stallLimit
        self.startupLimit = startupLimit
        self.tolerance = tolerance
    }

    /// Call when playback is (re)requested: initial play, resume after pause, after a seek.
    public mutating func reset(at now: TimeInterval, position: Double?) {
        lastPosition = position
        lastProgressAt = now
        if startedAt == nil { startedAt = now }
        reported = false
    }

    /// One sample while playback is wanted. Returns `.stalled` once per stall (until progress or reset).
    public mutating func sample(at now: TimeInterval, position: Double, atEnd: Bool = false) -> Verdict {
        if startedAt == nil { startedAt = now }
        if lastProgressAt == nil { lastProgressAt = now }
        guard position.isFinite else { return .healthy }
        if let last = lastPosition, abs(position - last) >= tolerance {
            // Moving (forwards, or a seek backwards): healthy.
            if position > tolerance { hasStarted = true }
            lastPosition = position
            lastProgressAt = now
            reported = false
            return .healthy
        }
        if lastPosition == nil {
            lastPosition = position
            if position > tolerance { hasStarted = true }
        }
        if atEnd {
            lastProgressAt = now
            return .healthy
        }
        let since = now - (lastProgressAt ?? now)
        let limit = hasStarted ? stallLimit : startupLimit
        guard since > limit, !reported else { return .healthy }
        reported = true
        return .stalled
    }
}
