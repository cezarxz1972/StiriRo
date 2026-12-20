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
        let cached = await store?.extracted(id: article.id).flatMap { $0.method == .feedSummary ? nil : $0 }
        if let cached, cached.isCurrentFormat { return cached }
        let data: Data
        do {
            data = try await client.getData(article.url)
        } catch {
            // Offline: a copy from an older extractor or a restored backup is still readable.
            if let cached, !Task.isCancelled { return cached }
            throw error
        }
        try Task.checkCancellation()
        let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        var extracted = ArticleExtractor.extract(
            html: html,
            url: article.url,
            fallbackTitle: article.title,
            fallbackSummary: article.summary
        )
        // The page no longer gives its text (paywall, removed): keep the full copy we have.
        if extracted.method == .feedSummary, let cached { return cached }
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
}
