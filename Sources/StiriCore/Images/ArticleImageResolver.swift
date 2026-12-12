import Foundation

/// Finds a thumbnail for articles whose feed gave none (for example HotNews items that are
/// not on its homepage) by reading the page's `og:image`. Only runs for cards actually on
/// screen, fetches each page at most once per session and remembers misses too.
public actor ArticleImageResolver {
    public static let shared = ArticleImageResolver()

    private let client: HTTPClient
    private var resolved: [URL: URL?] = [:]
    private var inFlight: [URL: Task<URL?, Never>] = [:]
    private let capacity = 400

    public init(client: HTTPClient = HTTPClient()) {
        self.client = client
    }

    public func imageURL(forArticle articleURL: URL) async -> URL? {
        if let known = resolved[articleURL] { return known }
        if let task = inFlight[articleURL] { return await task.value }
        let client = client
        let task = Task<URL?, Never> {
            guard let data = try? await client.getData(articleURL),
                  let html = String(data: data.prefix(200_000), encoding: .utf8) ?? String(data: data.prefix(200_000), encoding: .isoLatin1)
            else { return nil }
            return Self.openGraphImage(in: html, baseURL: articleURL)
        }
        inFlight[articleURL] = task
        let result = await task.value
        inFlight[articleURL] = nil
        if resolved.count >= capacity { resolved.removeAll(keepingCapacity: true) }
        resolved[articleURL] = result
        return result
    }

    /// `og:image` (either attribute order), then `twitter:image`.
    public static func openGraphImage(in html: String, baseURL: URL) -> URL? {
        let patterns: [Regex<(Substring, Substring)>] = [
            /<meta[^>]+property="og:image"[^>]+content="([^"]+)"/,
            /<meta[^>]+content="([^"]+)"[^>]+property="og:image"/,
            /<meta[^>]+name="twitter:image"[^>]+content="([^"]+)"/,
        ]
        for pattern in patterns {
            if let match = html.firstMatch(of: pattern) {
                let value = String(match.output.1).replacing("&amp;", with: "&")
                if let url = URL(string: value, relativeTo: baseURL)?.absoluteURL { return url }
            }
        }
        return nil
    }
}
