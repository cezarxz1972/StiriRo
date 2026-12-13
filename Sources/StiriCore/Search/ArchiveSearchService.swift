import Foundation

/// One page of remote archive results across the selected outlets.
public struct ArchiveSearchPage: Sendable {
    public var articles: [Article] = []
    /// Outlets that returned a full page and probably have more.
    public var sourcesWithMore: Set<NewsSource> = []
    /// Outlets that failed, timed out or rate-limited (shown subtly, never blocking).
    public var failedSources: Set<NewsSource> = []

    public init() {}
}

/// Runs all outlets' archive searches concurrently off the main actor. Each outlet gets a
/// strict time budget (7 s by default) and one failing never delays or breaks the others.
/// Cancelling the calling task (new keystroke, Esc, clear) cancels every request in flight.
public actor ArchiveSearchService {
    private let client: HTTPClient
    private let perSourceTimeout: Duration

    public init(client: HTTPClient = HTTPClient(timeout: 7), perSourceTimeout: Duration = .seconds(7)) {
        self.client = client
        self.perSourceTimeout = perSourceTimeout
    }

    public func search(_ query: SearchQuery, page: Int, sources: [NewsSource]? = nil) async -> ArchiveSearchPage {
        let text = query.trimmed
        guard !text.isEmpty else { return ArchiveSearchPage() }
        let client = client, timeout = perSourceTimeout
        let targets = sources ?? query.activeSources
        let outcomes = await withTaskGroup(of: (NewsSource, [Article]?).self) { group in
            for source in targets {
                group.addTask {
                    let result = await withTimeout(timeout) {
                        await Self.fetch(source: source, query: text, page: page, client: client)
                    }
                    return (source, result ?? nil)
                }
            }
            var outcomes: [(NewsSource, [Article]?)] = []
            for await outcome in group { outcomes.append(outcome) }
            return outcomes
        }
        var page = ArchiveSearchPage()
        for (source, articles) in outcomes {
            guard let articles else {
                page.failedSources.insert(source)
                continue
            }
            if articles.count >= 8 { page.sourcesWithMore.insert(source) }
            page.articles += articles
        }
        page.articles = SearchMatcher.merge(local: [], remote: page.articles)
        return page
    }

    /// nil = failed; [] = no results.
    static func fetch(source: NewsSource, query: String, page: Int, client: HTTPClient) async -> [Article]? {
        var failed = true
        for endpoint in ArchiveSearchProvider.endpoints(for: source, query: query, page: page) {
            if Task.isCancelled { return nil }
            guard let data = try? await client.getData(endpoint.url) else { continue }
            failed = false
            let articles = ArchiveSearchProvider.parse(data, format: endpoint.format, source: source)
            if !articles.isEmpty { return articles }
        }
        return failed ? nil : []
    }
}

/// Runs `operation`, returning nil if it does not finish within `limit` (the operation is cancelled).
public func withTimeout<T: Sendable>(_ limit: Duration, _ operation: @escaping @Sendable () async -> T) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        group.addTask { await operation() }
        group.addTask {
            try? await Task.sleep(for: limit)
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}
