import Foundation

/// Turns raw video URLs scraped from pages (JSON-LD, iframes, `<video>`) into safe, absolute
/// HTTPS URLs, or nil. Never traps: every malformed input simply yields nil.
///
/// Handles protocol-relative (`//host/...`) and site-relative (`/video/play/...`) URLs,
/// JSON-escaped slashes (`\/`), repeated HTML entity escaping (`&amp;amp;`), stray whitespace
/// and unencoded spaces or quotes, and rejects non-web schemes (`javascript:`, `data:`, `about:`).
public enum VideoURLNormalizer {
    public static func normalize(_ raw: String, relativeTo base: URL?) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count < 4096 else { return nil }
        text = text.replacing("\\/", with: "/")
        text = decodeEntities(text)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t\r\n"))
        guard !text.isEmpty else { return nil }

        let lower = text.lowercased()
        for scheme in ["javascript:", "data:", "about:", "blob:", "file:", "mailto:"] where lower.hasPrefix(scheme) {
            return nil
        }
        if text.hasPrefix("//") { text = "https:" + text }

        let encoded = percentEncodeUnsafe(text)
        guard let parsed = URL(string: encoded, relativeTo: base)?.absoluteURL,
              var components = URLComponents(url: parsed, resolvingAgainstBaseURL: true)
        else { return nil }
        guard let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        guard let host = components.host, !host.isEmpty, host.contains(".") else { return nil }
        // Upgrade to HTTPS so App Transport Security does not block playback.
        components.scheme = "https"
        components.host = host.lowercased()
        components.fragment = components.fragment?.isEmpty == true ? nil : components.fragment
        return components.url
    }

    /// Decodes `&amp;` (repeatedly, for double-escaped embeds), `&quot;`, `&#39;`, `&#x2F;`, `&#47;`.
    static func decodeEntities(_ text: String) -> String {
        var current = text
        for _ in 0..<4 {
            let next = current
                .replacing("&amp;", with: "&")
                .replacing("&quot;", with: "\"")
                .replacing("&#39;", with: "'")
                .replacing("&#039;", with: "'")
                .replacing("&#x2F;", with: "/")
                .replacing("&#x2f;", with: "/")
                .replacing("&#47;", with: "/")
                .replacing("&#038;", with: "&")
                .replacing("&#38;", with: "&")
            if next == current { break }
            current = next
        }
        return current
    }

    /// Percent-encodes characters `URL(string:)` rejects (spaces, quotes, `<>`, `{}`, `|`, non-ASCII)
    /// while keeping existing `%XX` escapes and URL delimiters intact.
    static func percentEncodeUnsafe(_ text: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.formUnion(.urlPathAllowed)
        allowed.insert(charactersIn: "%#?&=:/@!$'()*+,;~[]")
        allowed.remove(charactersIn: " \"<>{}|\\^`")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    /// The video's main URL, its alternate streams and its embed fallback, all normalized; nil if
    /// none is usable. A broken main stream is replaced by the first usable alternate.
    public static func sanitized(_ video: ArticleVideo, base: URL?) -> ArticleVideo? {
        let embed = video.embedURL.flatMap { normalize($0.absoluteString, relativeTo: base) }
        let poster = video.posterURL.flatMap { normalize($0.absoluteString, relativeTo: base) }
        var seen = Set<String>()
        let streams = ([video.url] + video.alternateURLs)
            .compactMap { normalize($0.absoluteString, relativeTo: base) }
            .filter { seen.insert($0.absoluteString).inserted }
        let mainUsable = normalize(video.url.absoluteString, relativeTo: base) != nil
        guard let main = streams.first, mainUsable || video.kind == .stream else {
            return embed.map { ArticleVideo(kind: .embed, url: $0, posterURL: poster, title: video.title) }
        }
        var copy = video
        copy.url = main
        copy.alternateURLs = video.kind == .stream ? Array(streams.dropFirst()) : []
        copy.embedURL = embed
        copy.posterURL = poster
        return copy
    }
}
