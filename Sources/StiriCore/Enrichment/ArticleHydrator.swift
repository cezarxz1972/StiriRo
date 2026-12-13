import Foundation

/// What an article page says about itself (head meta tags, JSON-LD, byline).
public struct PageMetadata: Sendable, Equatable {
    public var title: String?
    public var summary: String?
    public var publishedAt: Date?
    public var imageURL: URL?
    public var author: String?
}

/// Regex-only reader of an article page's metadata: `og:title` / `<title>`, `og:description`,
/// `article:published_time` / JSON-LD `datePublished` / `itemprop=datePublished`, `og:image`,
/// and the byline layers of `AuthorExtractor`. No DOM unless the byline needs one.
public enum PageMetadataParser {
    public static func parse(html: String, url: URL) -> PageMetadata {
        // Everything but the byline sits in the first part of the page.
        let head = String(html.prefix(250_000))
        var metadata = PageMetadata()
        metadata.title = (meta(head, "og:title") ?? meta(head, "twitter:title") ?? titleTag(head)).map(cleanTitle)
        metadata.summary = meta(head, "og:description") ?? meta(head, "description")
        let published = meta(head, "article:published_time") ?? jsonLDDate(head) ?? itemprop(head, "datePublished")
        metadata.publishedAt = published.flatMap(parseDate)
        metadata.imageURL = meta(head, "og:image").flatMap { URL(string: $0) }
        metadata.author = AuthorExtractor.author(html: html, url: url)
        return metadata
    }

    static func meta(_ html: String, _ name: String) -> String? {
        for match in html.matches(of: /<meta\b[^>]*>/.ignoresCase()) {
            let tag = String(match.output)
            let lower = tag.lowercased()
            guard lower.contains("property=\"\(name)\"") || lower.contains("name=\"\(name)\"")
                    || lower.contains("property='\(name)'") || lower.contains("name='\(name)'") else { continue }
            if let content = tag.firstMatch(of: /content\s*=\s*"([^"]*)"/.ignoresCase()) ?? tag.firstMatch(of: /content\s*=\s*'([^']*)'/.ignoresCase()) {
                let value = HTMLText.plainText(String(content.output.1))
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    static func titleTag(_ html: String) -> String? {
        guard let match = html.firstMatch(of: /<title[^>]*>(.*?)<\/title>/.dotMatchesNewlines().ignoresCase()) else { return nil }
        let title = HTMLText.plainText(String(match.output.1))
        return title.isEmpty ? nil : title
    }

    static func jsonLDDate(_ html: String) -> String? {
        html.firstMatch(of: /"datePublished"\s*:\s*"([^"]+)"/).map { String($0.output.1) }
    }

    static func itemprop(_ html: String, _ name: String) -> String? {
        guard let match = html.firstMatch(of: /<[^>]*itemprop="datePublished"[^>]*>/.ignoresCase()) else { return nil }
        let tag = String(match.output)
        return (tag.firstMatch(of: /content="([^"]+)"/) ?? tag.firstMatch(of: /datetime="([^"]+)"/)).map { String($0.output.1) }
    }

    /// Removes " - Știrile ProTV" style outlet suffixes.
    static func cleanTitle(_ title: String) -> String {
        let suffixes = [" - Știrile ProTV", " | Știrile ProTV", " | Digi24", " - Digi24", " | Observator", " - Observator",
                        " | Observatornews.ro", " - HotNews.ro", " | HotNews.ro", " - AGERPRES", " | AGERPRES", " | Kanal D", " - Kanal D"]
        for suffix in suffixes where title.hasSuffix(suffix) { return String(title.dropLast(suffix.count)) }
        return title
    }

    static func parseDate(_ string: String) -> Date? {
        if let date = try? Date(string, strategy: .iso8601) { return date }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: string) { return date }
        // "+0200" without a colon (Observator).
        let fixed = string.replacing(/([+-]\d{2})(\d{2})$/) { "\($0.output.1):\($0.output.2)" }
        return formatter.date(from: fixed) ?? RomanianDateParser.date(from: string)
    }
}

/// Fills in what archive listings lack, for the rows on screen only: the real headline of a
/// sitemap entry (whose title came from its URL slug), its exact time, summary, thumbnail and
/// the journalist's name. At most 4 pages at once, 6 s each; cancelling the calling task (new
/// date, new query, leaving search) stops it. Each URL is fetched once per session.
public actor ArticleHydrator {
    private let client: any HTTPFetching
    private let maxConcurrent: Int
    private let perArticleTimeout: Duration
    private var attempted: Set<String> = []

    public init(client: any HTTPFetching = HTTPClient(timeout: 6), maxConcurrent: Int = 4, perArticleTimeout: Duration = .seconds(6)) {
        self.client = client
        self.maxConcurrent = max(1, maxConcurrent)
        self.perArticleTimeout = perArticleTimeout
    }

    /// Whether a row still needs its page read.
    public static func needsHydration(_ article: Article, authors: Bool, images: Bool = false) -> Bool {
        article.isPlaceholderTitle || (authors && article.author == nil) || (images && article.imageURL == nil)
    }

    /// Reads the pages of `articles` (in order), delivering each improved copy as soon as it is known.
    public func hydrate(_ articles: [Article], authors: Bool = true, images: Bool = false,
                        onHydrated: @escaping @Sendable (Article) async -> Void) async {
        let queue = articles.filter { Self.needsHydration($0, authors: authors, images: images) && !attempted.contains($0.id) }
        guard !queue.isEmpty else { return }
        for article in queue { attempted.insert(article.id) }
        let client = client, timeout = perArticleTimeout
        await withTaskGroup(of: Article?.self) { group in
            var iterator = queue.makeIterator()
            func addNext() {
                guard let article = iterator.next() else { return }
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    let data = await withTimeout(timeout) { try? await client.data(from: article.url) }
                    guard let data = data ?? nil else { return nil }
                    let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                    return Self.apply(PageMetadataParser.parse(html: html, url: article.url), to: article)
                }
            }
            for _ in 0..<maxConcurrent { addNext() }
            while let result = await group.next() {
                if let result { await onHydrated(result) }
                if Task.isCancelled { group.cancelAll(); break }
                addNext()
            }
        }
    }

    /// Forget failed attempts (Reîncearcă).
    public func reset() { attempted = [] }

    /// The article with the page's metadata applied. The publication time is taken from the
    /// page only when it is on the same Bucharest day as the listing said (or the listing only
    /// had an estimate), so a page's "updated" stamp never moves an article to another day.
    public static func apply(_ metadata: PageMetadata, to article: Article) -> Article {
        let title = article.isPlaceholderTitle ? (metadata.title.flatMap { $0.count >= 8 ? $0 : nil } ?? article.title) : article.title
        let summary = article.summary.isEmpty ? (metadata.summary ?? "") : article.summary
        var published = article.publishedAt
        if let exact = metadata.publishedAt, CalendarDay(containing: exact) == CalendarDay(containing: article.publishedAt) {
            published = exact
        }
        var updated = Article(
            id: article.id, source: article.source, title: title, summary: summary, url: article.url,
            imageURL: article.imageURL ?? metadata.imageURL, publishedAt: published,
            category: title == article.title ? article.category
                : CategoryClassifier.classify(source: article.source, rawCategory: article.rawCategory, url: article.url, title: title, summary: summary),
            rawCategory: article.rawCategory, isNoise: NoiseFilter.isNoise(title: title, rawCategory: article.rawCategory, url: article.url),
            author: article.author, previousTitle: article.previousTitle, previousSummary: article.previousSummary,
            contentUpdatedAt: article.contentUpdatedAt)
        updated = updated.withAuthor(metadata.author)
        return updated
    }
}
