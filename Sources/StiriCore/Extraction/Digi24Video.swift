import Foundation
import SwiftSoup

/// Digi24 video pages, checked against a live page (December 2026):
///
/// - JSON-LD `VideoObject.contentUrl` is `v1.iw.ro/video/v/<base64>.mp4`, where the base64 decodes
///   to `fileSource=http://storage08transcoder.rcs-rds.ro/storage/…/<id>_<name>.mp4`: the
///   **untranscoded original upload** served through a gateway. It is not what Digi24's own
///   player plays, and in AVPlayer it starts, then stalls after about a second.
/// - The player config is `<script type="text/template" id="video-player-cfg">` with
///   `{"new-info":{"meta":{"source": <original>, "versions": {"720p.mp4": <transcoded>}, "snapshots": [...]}}}`.
///   JW Player plays the `versions` rendition (`…mp4.720p.mp4`), a web-optimised MP4.
///   Older pages put the same `{"meta":…}` JSON in a `data-info` attribute.
/// - The embeddable player page is given by `data-embed-base-url-canonical`
///   (`https://www.digi24.ro/embed/video/<slug>-<id>`).
///
/// So the stream order is: HLS (if ever offered), then the transcoded renditions (720p first,
/// then other sizes up to 1080p, then smaller), and the original upload only as a last resort.
public enum Digi24Video {
    public static func isDigi24(_ url: URL) -> Bool {
        let host = url.host()?.lowercased() ?? ""
        return host == "digi24.ro" || host.hasSuffix(".digi24.ro") || host == "iw.ro" || host.hasSuffix(".iw.ro")
    }

    /// The player's streams, best first, plus the page's embed player and first snapshot.
    public struct PlayerConfig: Equatable, Sendable {
        public var streams: [URL]
        public var embedURL: URL?
        public var posterURL: URL?
    }

    public static func playerConfig(in document: Document, baseURL: URL) -> PlayerConfig? {
        var metas: [[String: Any]] = []
        if let scripts = try? document.select("script#video-player-cfg, script[id^=video-player-cfg]") {
            for script in scripts {
                if let json = parseJSON(script.data()) { metas += findMeta(in: json) }
            }
        }
        if let nodes = try? document.select("[data-info]") {
            for node in nodes {
                if let raw = try? node.attr("data-info"), let json = parseJSON(raw) { metas += findMeta(in: json) }
            }
        }
        guard let meta = metas.first else { return nil }
        let streams = rankedStreams(meta: meta, baseURL: baseURL)
        guard !streams.isEmpty else { return nil }
        let poster = (meta["snapshots"] as? [Any])?.compactMap { $0 as? String }.first
            .flatMap { VideoURLNormalizer.normalize($0, relativeTo: baseURL) }
        return PlayerConfig(streams: streams, embedURL: embedURL(in: document, baseURL: baseURL), posterURL: poster)
    }

    /// `data-embed-base-url-canonical` on the article body.
    public static func embedURL(in document: Document, baseURL: URL) -> URL? {
        guard let node = try? document.select("[data-embed-base-url-canonical]").first(),
              let raw = try? node.attr("data-embed-base-url-canonical"), !raw.isEmpty,
              let url = VideoURLNormalizer.normalize(raw, relativeTo: baseURL), isDigi24(url) else { return nil }
        return url
    }

    /// HLS first, then transcoded renditions by preference, then the original `source`.
    static func rankedStreams(meta: [String: Any], baseURL: URL) -> [URL] {
        var ranked: [(rank: Int, url: URL)] = []
        func add(_ raw: Any?, rank: Int) {
            guard let raw = raw as? String, let url = VideoURLNormalizer.normalize(raw, relativeTo: baseURL),
                  VideoDetector.isStream(url) else { return }
            ranked.append((rank, url))
        }
        for key in ["hls", "m3u8", "hlsSource"] { add(meta[key], rank: 0) }
        if let versions = meta["versions"] as? [String: Any] {
            for (label, value) in versions { add(value, rank: rank(forVersion: label)) }
        }
        if let sources = meta["sources"] as? [Any] {
            for case let source as [String: Any] in sources {
                let label = (source["label"] as? String) ?? (source["res"] as? String) ?? ""
                add(source["file"] ?? source["src"], rank: rank(forVersion: label))
            }
        }
        // The original upload: plays, but it is not web-optimised (see type docs).
        add(meta["source"], rank: 900)
        add(meta["file"], rank: 900)

        var seen = Set<String>()
        return ranked
            .sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.url.absoluteString < $1.url.absoluteString }
            .map(\.url)
            .filter { seen.insert($0.absoluteString).inserted }
    }

    /// Lower is better: HLS, 720p, 1080p, 480p, 360p, … then unknown labels.
    static func rank(forVersion label: String) -> Int {
        let lower = label.lowercased()
        if lower.contains("m3u8") || lower.contains("hls") { return 0 }
        guard let match = lower.firstMatch(of: /(\d{3,4})p/), let height = Int(match.output.1) else { return 500 }
        switch height {
        case 720: return 10
        case 721...1080: return 20
        case 481..<720: return 30
        case ...480: return 40 + (480 - height) / 10
        default: return 100 // above 1080p: heavier than a reader needs
        }
    }

    // MARK: JSON helpers

    /// Raw JSON first; then with HTML entities decoded (attributes escaped twice by some CMSs).
    private static func parseJSON(_ text: String) -> Any? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count < 200_000 else { return nil }
        for candidate in [trimmed, VideoURLNormalizer.decodeEntities(trimmed)] {
            guard candidate.hasPrefix("{") || candidate.hasPrefix("["), let data = candidate.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) else { continue }
            return json
        }
        return nil
    }

    /// Objects that look like Digi24's player `meta` (a `source` and/or `versions`).
    static func findMeta(in value: Any, depth: Int = 0) -> [[String: Any]] {
        guard depth < 6 else { return [] }
        if let array = value as? [Any] { return array.flatMap { findMeta(in: $0, depth: depth + 1) } }
        guard let object = value as? [String: Any] else { return [] }
        if object["versions"] is [String: Any] || object["source"] is String || object["sources"] is [Any] {
            return [object]
        }
        return object.values.flatMap { findMeta(in: $0, depth: depth + 1) }
    }
}
