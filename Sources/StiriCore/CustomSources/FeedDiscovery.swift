import Foundation
import SwiftSoup

/// Pure helpers behind "Adaugă sursa": input normalization, feed links in HTML, standard feed
/// paths, clean site names and WordPress detection. Network-free, so they are unit-tested.
///
/// Checked live in December 2026: `g4media.ro/feed`, `economedia.ro/feed` and
/// `spotmedia.ro/feed` are RSS 2.0 served by WordPress (G4Media and Economedia print the
/// `wordpress.org` generator; SpotMedia prints none but its media live in `/wp-content/`).
/// Their homepages carry no `<link rel="alternate">` that the audit fetcher could see, so
/// the standard `/feed` probe is what finds them from a bare site address.
public enum FeedDiscovery {
    /// Probed in order when a page names no feed (strict per-request timeout).
    public static let probePaths = ["/feed", "/rss", "/rss.xml", "/feed.xml", "/index.xml", "/feed/rss", "/atom.xml"]

    /// "g4media.ro" → https://g4media.ro, " https://www.g4media.ro/feed " → as is.
    /// nil for text that is not a web address.
    public static func normalizeInput(_ text: String) -> URL? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(" ") else { return nil }
        if value.lowercased().hasPrefix("feed://") { value = "https://" + value.dropFirst(7) }
        if !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://") {
            value = "https://" + value
        }
        guard var components = URLComponents(string: value), let host = components.host, host.contains("."),
              !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
        components.host = host.lowercased()
        components.fragment = nil
        if components.path.isEmpty { components.path = "/" }
        return components.url
    }

    /// Canonical form used to detect duplicate feeds ("http://www.x.ro/feed/" == "https://x.ro/feed").
    public static func canonicalKey(_ url: URL) -> String {
        var host = (url.host() ?? "").lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = url.path()
        while path.hasSuffix("/") { path.removeLast() }
        let query = url.query().map { "?" + $0 } ?? ""
        return host + path.lowercased() + query
    }

    /// The site root (scheme + host) of any URL.
    public static func siteRoot(of url: URL) -> URL {
        var components = URLComponents()
        components.scheme = url.scheme ?? "https"
        components.host = url.host()
        components.port = url.port
        components.path = "/"
        return components.url ?? url
    }

    /// `<link rel="alternate" type="application/rss+xml|atom+xml|rdf+xml" href>` in document
    /// order, resolved against the page; comment feeds are skipped.
    public static func alternateFeedLinks(html: String, baseURL: URL) -> [URL] {
        guard let document = try? SwiftSoup.parse(html, baseURL.absoluteString),
              let links = try? document.select("link[rel~=(?i)alternate][href]") else { return [] }
        var result: [URL] = []
        for link in links.array() {
            let type = ((try? link.attr("type")) ?? "").lowercased()
            guard type.contains("rss") || type.contains("atom") || type.contains("rdf") else { continue }
            let title = ((try? link.attr("title")) ?? "").lowercased()
            let href = (try? link.attr("href")) ?? ""
            if title.contains("comment") || title.contains("comentarii") || href.contains("/comments/") { continue }
            guard let url = URL(string: href, relativeTo: baseURL)?.absoluteURL, !result.contains(url) else { continue }
            result.append(url)
        }
        return result
    }

    /// Standard feed URLs to probe on the site root.
    public static func probeURLs(for site: URL) -> [URL] {
        let root = siteRoot(of: site).absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return probePaths.compactMap { URL(string: root + $0) }
    }

    /// `og:site_name`, then `application-name`, of a homepage.
    public static func siteName(html: String) -> String? {
        guard let document = try? SwiftSoup.parse(html) else { return nil }
        for selector in ["meta[property=og:site_name]", "meta[name=application-name]", "meta[name=apple-mobile-web-app-title]"] {
            if let value = try? document.select(selector).first()?.attr("content"), !value.trimmingCharacters(in: .whitespaces).isEmpty {
                return HTMLText.plainText(value)
            }
        }
        return nil
    }

    /// Clutter removed from feed titles: "G4Media.ro - Ultimele știri" → "G4Media.ro",
    /// "Economedia.ro RSS Feed" → "Economedia.ro", "Comentarii la …" stays rejected upstream.
    public static func cleanName(_ raw: String?, fallbackHost: String?) -> String {
        var name = HTMLText.collapseWhitespace(HTMLText.plainText(raw ?? ""))
        for separator in [" | ", " - ", " – ", " — ", " :: ", " » "] {
            if let range = name.range(of: separator) {
                let head = String(name[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                if head.count >= 3 { name = head }
            }
        }
        let clutter = [#"(?i)\b(rss|atom)\s*(2\.0|1\.0)?\s*(feed|flux)?\b"#, #"(?i)\bfeed\b"#, #"(?i)\bflux(ul)?\b"#,
                       #"(?i)\bultimele (știri|stiri)\b"#, #"(?i)\btoate (știrile|stirile)\b"#]
        for pattern in clutter {
            name = name.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        name = HTMLText.collapseWhitespace(name).trimmingCharacters(in: CharacterSet(charactersIn: " -–—|:,"))
        if name.count >= 2 { return String(name.prefix(60)) }
        var host = (fallbackHost ?? "Sursă").lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    /// WordPress from the feed generator, WordPress markers in the homepage, or media under
    /// `/wp-content/` in the feed items. nil = undecided (probe `/wp-json/`).
    public static func detectWordPress(generator: String, html: String?, items: [RSSItem]) -> Bool? {
        if generator.lowercased().contains("wordpress") { return true }
        if let html {
            let lower = html.lowercased()
            if lower.contains("api.w.org") || lower.contains("/wp-json/") || lower.contains("name=\"generator\" content=\"wordpress") {
                return true
            }
            if lower.contains("/wp-content/") || lower.contains("/wp-includes/") { return true }
        }
        let wpMedia = items.prefix(20).contains { item in
            (item.imageURL ?? "").contains("/wp-content/") || item.contentEncoded.contains("/wp-content/uploads/")
        }
        if wpMedia { return true }
        return generator.isEmpty ? nil : false
    }

    /// `/wp-json/wp/v2/posts?per_page=1` answered with a JSON array.
    public static func isWordPressProbeAnswer(_ data: Data) -> Bool {
        guard let array = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return false }
        return array.isEmpty || array.first is [String: Any]
    }
}
