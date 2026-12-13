import Foundation

/// Throttled background byline enrichment: fetches article pages (max 3 at a time) for items whose
/// feed carried no author, newest / most visible first, and stores the result permanently so each
/// URL is fetched at most once. The caller pauses it (Low Power Mode, window hidden) by cancelling.
public actor AuthorEnrichmentService {
    private let client: HTTPClient
    private let store: ArticleStore?
    private let maxConcurrent: Int
    private var attempted: Set<String> = []

    public init(client: HTTPClient = HTTPClient(timeout: 8), store: ArticleStore?, maxConcurrent: Int = 3) {
        self.client = client
        self.store = store
        self.maxConcurrent = max(1, maxConcurrent)
    }

    /// Articles that still need a byline lookup, in the given priority order.
    public func pending(_ prioritized: [Article], limit: Int = 60) async -> [Article] {
        let candidates = prioritized.filter { $0.author == nil && !attempted.contains($0.id) }
        let known = await store?.authorLookup(ids: candidates.map(\.id)) ?? [:]
        return Array(candidates.filter { known[$0.id] == nil }.prefix(limit))
    }

    /// Enriches in priority order; `onFound` delivers each byline as soon as it is known.
    public func enrich(_ prioritized: [Article], onFound: @escaping @Sendable (String, String) async -> Void) async {
        let queue = await pending(prioritized)
        guard !queue.isEmpty else { return }
        let client = client, store = store
        await withTaskGroup(of: (String, String?, Bool).self) { group in
            var iterator = queue.makeIterator()
            func addNext() {
                guard let article = iterator.next() else { return }
                attempted.insert(article.id)
                group.addTask {
                    guard !Task.isCancelled, let data = try? await client.getData(article.url) else { return (article.id, nil, false) }
                    let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                    return (article.id, AuthorExtractor.author(html: html, url: article.url), true)
                }
            }
            for _ in 0..<maxConcurrent { addNext() }
            while let (id, author, fetched) = await group.next() {
                // Only a successful fetch is remembered permanently; network failures retry later.
                if fetched { await store?.storeAuthor(author, for: id) }
                if let author { await onFound(id, author) }
                if Task.isCancelled { group.cancelAll(); break }
                addNext()
            }
        }
    }

    /// Reader View always refreshes and saves the byline it extracted.
    public func record(_ author: String?, for id: String) async {
        guard let author = AuthorNormalizer.normalize(author) else { return }
        attempted.insert(id)
        await store?.storeAuthor(author, for: id)
    }
}
