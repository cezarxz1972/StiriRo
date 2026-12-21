import Foundation

/// Fetches and extracts article pages off the main thread, with a local cache.
public actor ArticleContentService {
    private let client: HTTPClient
    private let store: ArticleStore?

    public init(client: HTTPClient = HTTPClient(timeout: 20), store: ArticleStore?) {
        self.client = client
        self.store = store
    }

    public func content(for article: Article) async throws -> ExtractedArticle {
        if let cached = await store?.extracted(id: article.id), cached.method != .feedSummary, cached.isCurrentFormat {
            return cached
        }
        let data = try await client.getData(article.url)
        try Task.checkCancellation()
        let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        var extracted = ArticleExtractor.extract(
            html: html,
            url: article.url,
            fallbackTitle: article.title,
            fallbackSummary: article.summary
        )
        if extracted.leadImageURL == nil { extracted.leadImageURL = article.imageURL }
        if extracted.title.isEmpty { extracted.title = article.title }
        if extracted.method != .feedSummary {
            await store?.storeExtracted(extracted, for: article)
            // Single source of truth for bylines and dates: whatever the page names (or "none")
            // and its own publication date are stored and indexed at once (search index, feed
            // cache, bylines), whether the article was opened, pre-fetched or copied.
            await store?.recordPageFacts(for: article, publishedAt: extracted.publishedAt, author: extracted.author)
        }
        return extracted
    }

    /// A cached body older than this is fetched again when a recent article is reopened, so
    /// newsroom edits to the text are caught ("ACTUALIZAT", full text diff).
    public static let bodyRefreshAge: TimeInterval = 20 * 60
    /// Only articles this recent (or saved ones) are re-checked; older text rarely changes.
    public static let bodyRefreshWindow: TimeInterval = 3 * 24 * 3600

    /// Whether `content(for:)` served a cache that is worth re-checking now.
    public static func shouldRefresh(extractedAt: Date?, publishedAt: Date, isSaved: Bool, now: Date = .now) -> Bool {
        guard let extractedAt else { return false }
        guard now.timeIntervalSince(extractedAt) >= bodyRefreshAge else { return false }
        return isSaved || now.timeIntervalSince(publishedAt) <= bodyRefreshWindow
    }

    /// User-initiated only (the Reader just opened the article): re-fetches a stale cached body
    /// once, stores it (archiving the prior text when it changed meaningfully) and returns the
    /// new extraction, or nil when nothing changed or the refresh is not due.
    public func refreshIfStale(_ article: Article, isSaved: Bool = false, now: Date = .now) async -> ExtractedArticle? {
        guard let store,
              Self.shouldRefresh(extractedAt: await store.extractedDate(id: article.id), publishedAt: article.publishedAt,
                                 isSaved: isSaved, now: now),
              let previous = await store.extracted(id: article.id) else { return nil }
        guard let data = try? await client.getData(article.url), !Task.isCancelled else { return nil }
        let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        var extracted = ArticleExtractor.extract(html: html, url: article.url, fallbackTitle: article.title, fallbackSummary: article.summary)
        guard extracted.method != .feedSummary else { return nil }
        if extracted.leadImageURL == nil { extracted.leadImageURL = previous.leadImageURL ?? article.imageURL }
        if extracted.title.isEmpty { extracted.title = previous.title }
        await store.storeExtracted(extracted, for: article, now: now)
        return extracted.blocks == previous.blocks ? nil : extracted
    }
}
