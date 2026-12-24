import Foundation

/// What an article page says about itself (head meta tags, JSON-LD, byline).
public struct PageMetadata: Sendable, Equatable {
    public var title: String?
    public var summary: String?
    public var publishedAt: Date?
    /// How exact the page's own date is (nil when it printed none).
    public var publishedPrecision: DatePrecision?
    /// When the page says it was last edited.
    public var modifiedAt: Date?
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
            ?? printedLabel(head) ?? jsonLDDate(head, "uploadDate")
        metadata.publishedAt = published.flatMap(parseDate)
        if metadata.publishedAt != nil { metadata.publishedPrecision = published.map(precision(of:)) }
        metadata.modifiedAt = (meta(head, "article:modified_time") ?? meta(head, "og:updated_time") ?? jsonLDDate(head, "dateModified"))
            .flatMap(parseDate)
        // Never a store badge, logo or placeholder as the thumbnail.
        metadata.imageURL = ThumbnailExtractor.pageImage(html: head, baseURL: url)
        metadata.author = AuthorExtractor.author(html: html, url: url)
        return metadata
    }

    /// "2026-12-13T21:37:05+02:00" → .second, "…T21:37" → .minute, "2026-12-13" → .day.
    static func precision(of stamp: String) -> DatePrecision {
        if stamp.contains(/[T ]\d{1,2}:\d{2}:\d{2}/) { return .second }
        if stamp.contains(/[T ]\d{1,2}:\d{2}/) { return .minute }
        return RomanianDateParser.parse(stamp).map { DatePrecision($0.precision) } ?? .day
    }

    /// Folded text of what the article itself says: headline, description, byline, JSON-LD
    /// `articleBody` / `keywords`, meta keywords and the visible text of the page with its
    /// sidebars, menus and footer removed (so a "latest news" widget never counts as a mention).
    public static func ownText(html: String, metadata: PageMetadata) -> String {
        var parts = [metadata.title ?? "", metadata.summary ?? "", metadata.author ?? ""]
        let head = String(html.prefix(400_000))
        for match in head.matches(of: /"(?:articleBody|keywords|description|headline)"\s*:\s*"((?:[^"\\]|\\.)*)"/) {
            parts.append(String(match.output.1))
        }
        parts.append(meta(head, "keywords") ?? "")
        parts.append(meta(head, "news_keywords") ?? "")
        let main = ListingRegion.mainContent(head)
        parts.append(HTMLText.plainText(main))
        return RomanianText.normalize(parts.joined(separator: " "))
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

    static func jsonLDDate(_ html: String, _ key: String = "datePublished") -> String? {
        // `uploadDate`: Digi24's /video/ pages say when they were published only there.
        html.matches(of: /"(datePublished|dateModified|uploadDate)"\s*:\s*"([^"]+)"/).first { $0.output.1 == key }.map { String($0.output.2) }
    }

    /// Agerpres prints its date only as text: "Data: 24-12-2026 14:32", and on the English and
    /// Hungarian pages "Date: 2026-12-24 15:15:16" / "Dátum: …".
    static func printedLabel(_ html: String) -> String? {
        guard let match = html.firstMatch(of: />\s*(?:Data|Date|Dátum):\s*(\d[\d\-. :]{9,18}\d)\s*</) else { return nil }
        return String(match.output.1)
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
        // "24-12-2026 14:32" (day first) is never ISO.
        if string.prefixMatch(of: /\d{2}-\d{2}-\d{4}/) != nil { return RomanianDateParser.date(from: string) }
        if let date = try? Date(string, strategy: .iso8601) { return date }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: string) { return date }
        // "+0200" without a colon (Observator).
        let fixed = string.replacing(/([+-]\d{2})(\d{2})$/) { "\($0.output.1):\($0.output.2)" }
        return formatter.date(from: fixed) ?? RomanianDateParser.date(from: string)
    }
}

/// What reading one article page produced.
public struct HydrationResult: Sendable {
    /// The row with the page's facts applied (real headline, exact date, byline, thumbnail).
    public var article: Article
    /// With a relevance query: whether the article itself (headline, description, byline, body;
    /// never its sidebars) mentions every query word. nil when no query was given.
    public var mentionsQuery: Bool?
    /// The page's own byline ("none" = nil), for the negative byline cache.
    public var pageAuthor: String?
}

/// Fills in what listings lack, for the rows on screen: the real headline of a sitemap entry
/// (whose title came from its URL slug), its exact publication date (a listing card that printed
/// none is `.unknown` and is never shown as "chiar acum"), summary, a real thumbnail (store
/// badges and logos replaced) and the journalist's name. At most 4 pages at once, 6 s each;
/// cancelling the calling task (new date, new query, leaving search) stops it. Each URL is
/// fetched once per session (once per query when relevance is checked).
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

    /// Whether a row still needs its page read: slug headline, no verified date, no byline
    /// (when wanted), or no / a non-editorial thumbnail (when wanted).
    public static func needsHydration(_ article: Article, authors: Bool, images: Bool = false) -> Bool {
        article.isPlaceholderTitle || !article.hasVerifiedDate || (authors && article.author == nil)
            || (article.imageURL.map(PromoImageFilter.isPromo) ?? images)
    }

    /// Reads the pages of `articles` (in order), delivering each improved copy as soon as it is known.
    public func hydrate(_ articles: [Article], authors: Bool = true, images: Bool = false,
                        onHydrated: @escaping @Sendable (Article) async -> Void) async {
        await hydrate(articles, authors: authors, images: images, relevance: nil) { result in
            await onHydrated(result.article)
        }
    }

    /// Reads the pages of `articles` in order (4 at once, 6 s each). Without `relevance`, only rows
    /// that `needsHydration`; with it, every given row is read once for that query and the result
    /// says whether the article really mentions it (search false-positive eviction).
    public func hydrate(_ articles: [Article], authors: Bool = true, images: Bool = false, relevance: SearchQuery?,
                        onResult: @escaping @Sendable (HydrationResult) async -> Void) async {
        let key = relevance.map { "|" + SearchMatcher.terms($0.text).joined(separator: " ") + "|\($0.mode)" } ?? ""
        var seen = Set<String>()
        let queue = articles.filter { article in
            (relevance != nil || Self.needsHydration(article, authors: authors, images: images))
                && !attempted.contains(article.id + key) && seen.insert(article.id).inserted
        }
        guard !queue.isEmpty else { return }
        for article in queue { attempted.insert(article.id + key) }
        let client = client, timeout = perArticleTimeout
        await withTaskGroup(of: HydrationResult?.self) { group in
            var iterator = queue.makeIterator()
            func addNext() {
                guard let article = iterator.next() else { return }
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    let data = await withTimeout(timeout) { try? await client.data(from: article.url) }
                    guard let data = data ?? nil, !data.isEmpty else { return nil }
                    let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                    return Self.result(html: html, for: article, relevance: relevance)
                }
            }
            for _ in 0..<maxConcurrent { addNext() }
            while let result = await group.next() {
                if let result { await onResult(result) }
                if Task.isCancelled { group.cancelAll(); break }
                addNext()
            }
        }
    }

    /// Applies one fetched page to its row (and checks relevance when asked). Pure; tests use it.
    public static func result(html: String, for article: Article, relevance: SearchQuery?) -> HydrationResult {
        let metadata = PageMetadataParser.parse(html: html, url: article.url)
        let updated = apply(metadata, to: article)
        var mentions: Bool?
        if let relevance {
            mentions = RelevanceCheck.mentions(updated, pageText: PageMetadataParser.ownText(html: html, metadata: metadata), query: relevance)
        }
        return HydrationResult(article: updated, mentionsQuery: mentions, pageAuthor: AuthorNormalizer.normalize(metadata.author))
    }

    /// Forget failed attempts (Reîncearcă).
    public func reset() { attempted = [] }

    /// The article with the page's metadata applied.
    ///
    /// Dates: a row whose date is unknown takes the page's date outright (now verified). A row
    /// that only knows its day (sitemap estimate) or its minute takes the page's exact time when
    /// it is on the same Bucharest day or earlier (the listing carried an edit time), so a page's
    /// "updated" stamp never moves an article to a later day.
    public static func apply(_ metadata: PageMetadata, to article: Article) -> Article {
        let title = article.isPlaceholderTitle ? (metadata.title.flatMap { $0.count >= 8 ? $0 : nil } ?? article.title) : article.title
        let summary = article.summary.isEmpty ? (metadata.summary ?? "") : article.summary
        var published = article.publishedAt
        var precision = article.datePrecision
        if let exact = metadata.publishedAt {
            let pagePrecision = metadata.publishedPrecision ?? .second
            if !article.hasVerifiedDate {
                published = exact
                precision = pagePrecision
            } else if CalendarDay(containing: exact) <= CalendarDay(containing: article.publishedAt),
                      pagePrecision >= article.effectiveDatePrecision || article.effectiveDatePrecision == .day {
                published = exact
                precision = max(pagePrecision, .minute)
            }
        }
        let currentImage = article.imageURL.flatMap { PromoImageFilter.isPromo($0) ? nil : $0 }
        var updated = Article(
            id: article.id, source: article.source, title: title, summary: summary, url: article.url,
            imageURL: currentImage ?? metadata.imageURL, publishedAt: published,
            category: title == article.title ? article.category
                : CategoryClassifier.classify(source: article.source, rawCategory: article.rawCategory, url: article.url, title: title, summary: summary),
            rawCategory: article.rawCategory, isNoise: NoiseFilter.isNoise(title: title, rawCategory: article.rawCategory, url: article.url),
            author: article.author, previousTitle: article.previousTitle, previousSummary: article.previousSummary,
            contentUpdatedAt: article.contentUpdatedAt, datePrecision: precision, bodyUpdatedAt: article.bodyUpdatedAt,
            outletUpdatedAt: article.outletUpdatedAt).withOutletUpdate(metadata.modifiedAt)
        updated = updated.withAuthor(metadata.author)
        return updated
    }
}

/// Whether a search hit really is about the query, once its page is known.
///
/// Outlet search and topic pages can list unrelated stories (site-wide widgets); a hydrated hit
/// is kept only when its byline, headline, summary or own body mentions every query word
/// (diacritics and case ignored, word prefixes like the search itself).
public enum RelevanceCheck {
    public static func mentions(_ article: Article, pageText: String, query: SearchQuery) -> Bool {
        var unfiltered = query
        unfiltered.sources = []
        // "Autor" / "După titlu": only that field counts; "Toate": any field or the body.
        if query.mode != .all { return SearchMatcher.matches(article, query: unfiltered) }
        if SearchMatcher.matches(article, query: SearchQuery(text: query.text, mode: .all, sort: query.sort, sources: [])) {
            return true
        }
        let terms = SearchMatcher.terms(query.text)
        guard !terms.isEmpty else { return true }
        return SearchMatcher.containsAll(terms, in: pageText)
    }
}
