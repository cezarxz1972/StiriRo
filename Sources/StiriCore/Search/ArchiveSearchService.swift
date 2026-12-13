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
/// strict time budget (10 s per request) and one failing never delays or breaks the others.
/// Cancelling the calling task (new keystroke, Esc, clear) cancels every request in flight.
public actor ArchiveSearchService {
    let client: any HTTPFetching
    let perSourceTimeout: Duration
    let health: SourceHealthTracker
    /// HotNews `autori` taxonomy ids by folded journalist name.
    var hotNewsAuthorIDs: [String: Int] = [:]

    /// 10 s per request; a page may try a secondary route, so it gets a little more in all.
    public init(client: any HTTPFetching = HTTPClient(timeout: 10), perSourceTimeout: Duration = .seconds(14),
                health: SourceHealthTracker = .shared) {
        self.client = client
        self.health = health
        self.perSourceTimeout = perSourceTimeout
    }

    public func search(_ query: SearchQuery, page: Int, sources: [NewsSource]? = nil) async -> ArchiveSearchPage {
        let text = query.trimmed
        guard !text.isEmpty else { return ArchiveSearchPage() }
        let client = client, timeout = perSourceTimeout, health = health
        let targets = sources ?? query.activeSources
        let outcomes = await withTaskGroup(of: (NewsSource, [Article]?).self) { group in
            for source in targets {
                group.addTask {
                    let result = await withTimeout(timeout) {
                        await Self.fetchReporting(source: source, query: text, page: page, client: client)
                    }
                    let snapshot = result?.health ?? SourceHealthSnapshot(
                        source: source, channel: .archive, httpStatus: nil, itemCount: 0, strategy: .primary,
                        endpoint: "—", error: "Timp de așteptare depășit")
                    await health.record(snapshot)
                    return (source, result?.articles)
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
            if articles.count >= ArchiveSearchProvider.fullPageThreshold(for: source) { page.sourcesWithMore.insert(source) }
            page.articles += articles
        }
        page.articles = SearchMatcher.merge(local: [], remote: page.articles)
        return page
    }

    /// nil = failed; [] = no results.
    static func fetch(source: NewsSource, query: String, page: Int, client: any HTTPFetching) async -> [Article]? {
        await fetchReporting(source: source, query: query, page: page, client: client).articles
    }

    /// Tries the outlet's routes in order (primary search, then secondary routes). A route that
    /// fails (403/404/5xx, timeout) or whose page parses to nothing moves on; if every route
    /// answered but none parsed, the generic listing parser reads the first page that loaded,
    /// keeping only results that contain the query words. Never throws, never blocks others.
    static func fetchReporting(
        source: NewsSource, query: String, page: Int, client: any HTTPFetching
    ) async -> (articles: [Article]?, health: SourceHealthSnapshot) {
        let endpoints = ArchiveSearchProvider.endpoints(for: source, query: query, page: page)
        let searchQuery = SearchQuery(text: query)
        var firstFailure: String?
        var lastStatus: Int?
        var firstLoaded: (data: Data, endpoint: ArchiveSearchProvider.Endpoint, status: Int)?
        for endpoint in endpoints {
            if Task.isCancelled { break }
            switch await FetchOutcome.attempt(client, endpoint.url) {
            case .failed(let status, let reason):
                lastStatus = status ?? lastStatus
                firstFailure = firstFailure ?? "\(endpoint.label): \(reason)"
            case .notModified:
                continue
            case .data(let data, _, let status):
                lastStatus = status
                if firstLoaded == nil { firstLoaded = (data, endpoint, status) }
                var articles = ArchiveSearchProvider.parse(data, format: endpoint.format, source: source)
                if endpoint.requiresMatch { articles = articles.filter { SearchMatcher.matches($0, query: searchQuery) } }
                if !articles.isEmpty {
                    let health = SourceHealthSnapshot(source: source, channel: .archive, httpStatus: status,
                                                      itemCount: articles.count, strategy: endpoint.strategy,
                                                      endpoint: endpoint.label, error: endpoint.strategy == .primary ? nil : firstFailure)
                    return (articles, health)
                }
                firstFailure = firstFailure ?? "\(endpoint.label): niciun rezultat recunoscut"
            }
        }
        guard let firstLoaded else {
            let health = SourceHealthSnapshot(source: source, channel: .archive, httpStatus: lastStatus, itemCount: 0,
                                              strategy: .primary, endpoint: endpoints.first?.label ?? "—",
                                              error: firstFailure ?? "Indisponibil")
            return (nil, health)
        }
        // Every route answered but no parser recognised results: generic parser, query-filtered.
        let html = String(data: firstLoaded.data, encoding: .utf8) ?? String(decoding: firstLoaded.data, as: UTF8.self)
        let generic = firstLoaded.endpoint.format == .html
            ? GenericListingParser.articles(html: html, source: source).filter { SearchMatcher.matches($0, query: searchQuery) }
            : []
        let health = SourceHealthSnapshot(
            source: source, channel: .archive, httpStatus: firstLoaded.status, itemCount: generic.count,
            strategy: generic.isEmpty ? firstLoaded.endpoint.strategy : .generic,
            endpoint: generic.isEmpty ? firstLoaded.endpoint.label : "Parser generic",
            // No results for a query is a valid answer, not an outage.
            error: generic.isEmpty ? nil : firstFailure
        )
        return (generic, health)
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
