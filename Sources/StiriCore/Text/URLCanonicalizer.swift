import Foundation

/// Produces stable identities for article URLs (dedup across refreshes and homepage matching).
public enum URLCanonicalizer {
    /// `https://host/path` with `www.` removed, no query, fragment or trailing slash.
    public static func canonical(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        components.scheme = "https"
        if let host = components.host?.lowercased() {
            components.host = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        components.query = nil
        components.fragment = nil
        var path = components.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        components.path = path
        return components.string ?? url.absoluteString
    }

    /// The last path component without extension. ProTV publishes the same article
    /// under different section paths in RSS and on its homepage, but the slug matches.
    public static func slug(of url: URL) -> String {
        let last = url.deletingPathExtension().lastPathComponent
        return last.lowercased()
    }
}
