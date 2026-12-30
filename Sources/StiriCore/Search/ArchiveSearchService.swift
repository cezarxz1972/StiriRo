import Foundation

/// What the app already knows and the archive reader can use.
public struct ArchiveHints: Sendable {
    /// Stories a journalist is known to have signed, per outlet: their pages link to the author
    /// page of outlets whose author addresses cannot be guessed (Observator).
    public var signedStories: [NewsSource: [URL]]

    public init(signedStories: [NewsSource: [URL]] = [:]) {
        self.signedStories = signedStories
    }
}

/// Runs all outlets' archive searches concurrently off the main actor. Each outlet gets a
/// strict time budget (10 s per request) and one failing never delays or breaks the others.
/// Cancelling the calling task (new keystroke, Esc, clear) cancels every request in flight.
public actor ArchiveSearchService {
    let client: any HTTPFetching
    let sitemaps: SitemapDiskCache
    /// Everything NewsRo has seen, and the journalists' pages it knows; nil in most tests.
    let store: ArticleStore?
    /// The Wayback Machine, for when the site itself is resting.
    let recovery: ProTVRecovery?
    let perSourceTimeout: Duration
    let health: SourceHealthTracker
    /// Plans of the searches in progress (looking up an author costs a request or two), and until
    /// when they hold.
    var plans: [(key: PlanKey, plan: ArchivePlan, until: Date)] = []
    /// Pages read while looking for where a period starts, so they are not requested twice.
    var recentPages: [(url: URL, page: LoadedPage)] = []
    /// Which dates the pages of a listing held, so that another year of it is found at once.
    var listingMaps: [String: ListingMap] = [:]
    /// Google News, for the years in which an outlet's own pages name nobody; nil leaves it out.
    let news: NewsSearchService?
    /// Whether anyone else can be asked about a journalist.
    var discovers: Bool { news != nil || recovery != nil }
    /// Observator's numbered sitemaps as volumes, newest first.
    var observatorVolumes: [SitemapVolume]?
    /// When ProTV's list of journalists was last kept in the index.
    var authorListKeptAt: Date?

    struct PlanKey: Hashable {
        var source: NewsSource
        var words: [String]
        var mode: SearchQuery.MatchMode
        var period: ArchiveDateFilter
        var subsites: Set<String>
        var isBrowsing: Bool
    }

    /// 10 s per request; a page may try a secondary route, so it gets a little more in all.
    /// - Parameters:
    ///   - store: answers for Știrile ProTV while its site rests, and remembers its journalists.
    ///   - recovery: the saved copies of the same site; nil leaves them out.
    ///   - news: finds stories of a journalist in years their outlet does not list; nil leaves it out.
    public init(client: any HTTPFetching = HTTPClient(timeout: 10), sitemaps: SitemapDiskCache? = nil, store: ArticleStore? = nil,
                recovery: ProTVRecovery? = nil, news: NewsSearchService? = nil, perSourceTimeout: Duration = .seconds(14), health: SourceHealthTracker = .shared) {
        self.client = client
        self.store = store
        self.recovery = recovery
        self.news = news
        self.sitemaps = sitemaps ?? SitemapDiskCache(directory: nil, client: client)
        self.health = health
        self.perSourceTimeout = perSourceTimeout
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
        let html = String(decoding: firstLoaded.data, as: UTF8.self)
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
