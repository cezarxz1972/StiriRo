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
            await store?.storeExtracted(extracted, id: article.id)
        }
        return extracted
    }
}
