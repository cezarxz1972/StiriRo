import Foundation

/// Addresses of the online search: Google News' search feed, the same search as a page for the
/// browser, and the links of its results.
public enum NewsSearchURL {
    /// `site:<domain> <query>` when an outlet is chosen, else only the query.
    static func searchTerms(_ query: String, sourceDomain: String?, window: NewsSearchWindow? = nil) -> String {
        var query = normalized(query)
        if let window { query += " after:\(window.from) before:\(window.to)" }
        guard let sourceDomain, !sourceDomain.isEmpty else { return query }
        return "site:\(sourceDomain) \(query)"
    }

    /// `"Ana Pop" (site:digi24.ro OR site:hotnews.ro)`: the name as one phrase, as typed and the other way
    /// round. Two questions: with both orders in one, Google forgets the dates or most of the stories.
    static func naming(_ name: String, sites: [String]) -> [String] {
        let words = normalized(name.replacing("\"", with: " ")).split(separator: " ")
        guard !words.isEmpty else { return [] }
        let orders = words.count == 1 ? [words] : [words, words.suffix(1) + words.dropLast()]
        let whereTo = sites.isEmpty ? "" : " (\(sites.map { "site:" + $0 }.joined(separator: " OR ")))"
        return orders.map { "\"\($0.joined(separator: " "))\"\(whereTo)" }
    }

    /// Outer and repeated spaces never make a different search.
    public static func normalized(_ query: String) -> String {
        query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// `https://news.google.com/rss/search?q=…&hl=ro&gl=RO&ceid=RO:ro`
    public static func buildNewsSearchURL(query: String, sourceDomain: String? = nil, window: NewsSearchWindow? = nil) -> URL? {
        make("rss/search", query: query, sourceDomain: sourceDomain, window: window)
    }

    /// The same search as a page, for the default browser.
    public static func buildBrowserSearchURL(query: String, sourceDomain: String? = nil) -> URL? {
        make("search", query: query, sourceDomain: sourceDomain)
    }

    /// Everything but RFC 3986 unreserved characters is escaped ("+", "&" and "#" included, which
    /// `URLQueryItem` partly leaves as they are).
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func make(_ path: String, query: String, sourceDomain: String?, window: NewsSearchWindow? = nil) -> URL? {
        guard !normalized(query).isEmpty,
              let terms = searchTerms(query, sourceDomain: sourceDomain, window: window).addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
        return URL(string: "https://news.google.com/\(path)?q=\(terms)&hl=ro&gl=RO&ceid=RO:ro")
    }

    /// The domain of an outlet for `site:` ("stirileprotv.ro").
    public static func domain(of source: NewsSource) -> String { ExternalURL.domain(of: source.homepageURL) }

    /// The outlet's page a result leads to, or nil while the address is still one of Google's
    /// (the result link itself, its consent page).
    public static func publisherURL(_ url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host()?.lowercased() else { return nil }
        let labels = host.split(separator: ".")
        guard labels.count >= 2, labels[labels.count - 2] != "google" else { return nil }
        return url
    }
}
