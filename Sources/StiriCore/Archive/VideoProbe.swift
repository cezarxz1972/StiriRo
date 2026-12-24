import Foundation
import SwiftSoup

/// What an article page (or a video sitemap) says about its video.
public struct VideoFacts: Sendable, Hashable {
    public var hasVideo: Bool
    /// Seconds, when stated.
    public var duration: TimeInterval?
    /// Direct stream, else the embeddable player.
    public var url: URL?

    public init(hasVideo: Bool, duration: TimeInterval? = nil, url: URL? = nil) {
        self.hasVideo = hasVideo
        self.duration = duration
        self.url = url
    }

    public static let none = VideoFacts(hasVideo: false)
}

/// Tells whether a page carries its own video, without building a DOM for most pages.
///
/// Agrees with `VideoDetector` (what the Reader plays): the JSON-LD `VideoObject` first (Știrile
/// ProTV 2017–2026, Digi24, Kanal D, Observator), read from the script text; only a page that has
/// some other player markup is parsed and handed to the detector itself.
public enum VideoProbe {
    public static func facts(html: String, url: URL) -> VideoFacts {
        for match in MarkupScan.matches(of: /<script[^>]*application\/ld\+json[^>]*>(.*?)<\/script>/.dotMatchesNewlines().ignoresCase(),
                                        startingWith: "<script", in: html) {
            let text = match.output.1
            guard text.contains("VideoObject"), let data = String(text).data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { continue }
            for object in VideoDetector.videoObjects(in: root) {
                if let found = facts(videoObject: object, base: url) { return found }
            }
        }
        guard hasPlayerMarkup(html), let document = try? SwiftSoup.parse(html, url.absoluteString),
              let video = VideoDetector.detect(in: document, baseURL: url) else { return .none }
        return VideoFacts(hasVideo: true, url: video.url)
    }

    private static func facts(videoObject object: [String: Any], base: URL) -> VideoFacts? {
        let content = (object["contentUrl"] as? String).flatMap { VideoURLNormalizer.normalize($0, relativeTo: base) }
        let embed = (object["embedUrl"] as? String).flatMap { VideoURLNormalizer.normalize($0, relativeTo: base) }
        guard let url = content.flatMap({ VideoDetector.isStream($0) ? $0 : nil }) ?? embed else { return nil }
        return VideoFacts(hasVideo: true, duration: (object["duration"] as? String).flatMap(seconds), url: url)
    }

    /// Any markup the detector knows besides JSON-LD.
    private static func hasPlayerMarkup(_ html: String) -> Bool {
        MarkupScan.contains("<video", in: html) || MarkupScan.contains("ivmWrapper", in: html)
            || MarkupScan.contains("video-player-cfg", in: html) || MarkupScan.contains("data-info=", in: html)
            || MarkupScan.contains("/embed/", in: html) || MarkupScan.contains("plugins/video", in: html)
            || MarkupScan.contains("video-embed", in: html) || MarkupScan.contains("/video/play/", in: html)
            || MarkupScan.contains("player.vimeo.com", in: html) || MarkupScan.contains("dailymotion.com", in: html)
    }

    /// ISO 8601 duration ("PT1M48S", "PT1H02M") or plain seconds, in seconds; nil for zero.
    public static func seconds(_ text: String) -> TimeInterval? {
        let value = text.trimmingCharacters(in: .whitespaces)
        if let plain = TimeInterval(value) { return plain > 0 ? plain : nil }
        guard let match = value.wholeMatch(of: /P(?:(\d+)D)?T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)(?:\.\d+)?S)?/) else { return nil }
        let parts = [match.output.1, match.output.2, match.output.3, match.output.4].map { $0.flatMap { Int($0) } ?? 0 }
        let total = parts[0] * 86_400 + parts[1] * 3600 + parts[2] * 60 + parts[3]
        return total > 0 ? TimeInterval(total) : nil
    }

    /// "02:45", or "1:02:05" from an hour up.
    public static func clock(_ duration: TimeInterval) -> String {
        let total = max(0, Int(duration.rounded()))
        let (hours, minutes, seconds) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds) : String(format: "%02d:%02d", minutes, seconds)
    }
}
