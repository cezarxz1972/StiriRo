import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Observator (Antena) videos, checked against live pages in December 2026:
///
/// - Article pages carry `<div class="ivmWrapper" data-guid="Mk5IrJdtzgk">` and a JSON-LD
///   `VideoObject` whose `embedUrl` is `observatornews.ro/guid.php?guid=…`.
/// - The player is `ivm.antenaplay.ro/js/embed.js?id=<guid>&…&ads=0|1&site=Observator.tv`. That
///   script writes a signed, short-lived HLS URL
///   (`https://sod3.antenaplay.ro/observatornews/YYYY/MM/DD/<hash>_360p-wide.mp4/index.m3u8?version=1&session=…&starttime=…&endtime=…&source=web&guid=…&token=…`)
///   and loads Google's IMA SDK (`imasdk.googleapis.com/js/sdkloader/ima3.js`). When that SDK
///   fails to load (any ad blocker, including ours) the player swaps the source for
///   `videoassets.antenaplay.ro/temp/oh-no.mp4`: the "adblocker detected" clip.
///
/// So the app resolves the signed HLS URL itself when the user presses play and hands it to
/// AVPlayer: no ads, no IMA, no web view, no adblock clip.
public enum ObservatorVideo {
    public static let referer = URL(string: "https://observatornews.ro/")!

    /// Headers the Antena CDN expects from the Observator site.
    public static var requestHeaders: [String: String] {
        ["Referer": referer.absoluteString, "Origin": "https://observatornews.ro", "User-Agent": HTTPClient.userAgent]
    }

    public static func isObservator(_ url: URL) -> Bool {
        let host = url.host()?.lowercased() ?? ""
        return host.hasSuffix("observatornews.ro") || host.hasSuffix("observator.tv") || host == "ivm.antenaplay.ro"
    }

    /// The Antena video id from `guid.php?guid=…`, `embed.js?id=…` or `embed_weegoo.js?id=…`.
    public static func guid(from url: URL) -> String? {
        guard isObservator(url), let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        let key = url.path().contains("guid.php") ? "guid" : (url.path().contains("/js/embed") ? "id" : nil)
        guard let key, let value = items.first(where: { $0.name == key })?.value, isValidGUID(value) else { return nil }
        return value
    }

    public static func isValidGUID(_ value: String) -> Bool {
        (6...32).contains(value.count) && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    /// Embeddable player page for a guid (what the JSON-LD `embedUrl` points to).
    public static func embedPageURL(guid: String) -> URL? {
        guard isValidGUID(guid) else { return nil }
        return URL(string: "https://observatornews.ro/guid.php?guid=\(guid)&width=660&height=369")
    }

    /// The player script, requested without ads.
    public static func playerScriptURL(guid: String) -> URL? {
        guard isValidGUID(guid) else { return nil }
        return URL(string: "https://ivm.antenaplay.ro/js/embed.js?id=\(guid)&width=660&height=369&next=0&playlist=0"
            + "&wide=true&div_id=__ivm&ads=0&site=Observator.tv")
    }

    /// The direct HLS (preferred) or MP4 stream written by the player script, never the
    /// anti-adblock placeholder.
    public static func streamURL(fromPlayerScript script: String) -> URL? {
        let text = script
            .replacing("\\/", with: "/")
            .replacing("\\u0026", with: "&")
            .replacing("\\x26", with: "&")
            .replacing("&amp;", with: "&")
        var hls: URL?, mp4: URL?
        for match in text.matches(of: /(?:https?:)?\/\/[A-Za-z0-9.\-]+\/[^\s"'<>\\()\[\]]+/) {
            var candidate = String(match.output)
            if candidate.hasPrefix("//") { candidate = "https:" + candidate }
            guard let url = URL(string: candidate), url.scheme == "https" || url.scheme == "http", isStreamCandidate(url) else { continue }
            let path = url.path().lowercased()
            if path.hasSuffix(".m3u8") { hls = hls ?? url } else if path.hasSuffix(".mp4") { mp4 = mp4 ?? url }
        }
        return (hls ?? mp4).flatMap { VideoURLNormalizer.normalize($0.absoluteString, relativeTo: nil) }
    }

    static func isStreamCandidate(_ url: URL) -> Bool {
        let path = url.path().lowercased()
        guard path.hasSuffix(".m3u8") || path.hasSuffix(".mp4") else { return false }
        // The adblock / error placeholders and ad creatives are never the article's video.
        let blocked = ["oh-no", "/temp/", "adblock", "/ads/", "vast", "preroll"]
        let full = url.absoluteString.lowercased()
        return !blocked.contains { full.contains($0) }
    }

    /// Minimal host page for the web-embed fallback: only Antena's player script, without ads,
    /// loaded with an Observator base URL so the player sees the Referer it expects.
    public static func hostPageHTML(guid: String) -> String? {
        guard let script = playerScriptURL(guid: guid) else { return nil }
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8">\
        <meta name="viewport" content="width=device-width,initial-scale=1">\
        <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}#__ivm,#__ivm>*{width:100%!important;height:100%!important}</style>\
        </head><body><div id="__ivm"></div><script src="\(script.absoluteString)"></script></body></html>
        """
    }
}

/// Fetches the player script on demand (only after the user presses play) and extracts the
/// signed stream. The URL expires, so it is never cached.
public struct ObservatorStreamResolver: Sendable {
    private let client: HTTPClient

    public init(client: HTTPClient = HTTPClient(timeout: 8)) {
        self.client = client
    }

    public func resolve(guid: String) async -> URL? {
        guard let script = ObservatorVideo.playerScriptURL(guid: guid),
              let data = try? await client.getData(script, headers: ObservatorVideo.requestHeaders) else { return nil }
        return ObservatorVideo.streamURL(fromPlayerScript: String(decoding: data, as: UTF8.self))
    }

    public func resolve(_ video: ArticleVideo) async -> URL? {
        guard let guid = ObservatorVideo.guid(from: video.url) ?? video.embedURL.flatMap(ObservatorVideo.guid(from:)) else { return nil }
        return await resolve(guid: guid)
    }
}
