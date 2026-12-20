import Foundation

/// Result of one Latest refresh.
public struct LatestWireSnapshot: Sendable {
    public var items: [WireItem] = []
    public var newCount = 0
    public var failedSources: Set<NewsSource> = []
    public var refreshedAt = Date.now

    public init() {}
}

/// Dual-layer fast fetch for the Latest wire: every outlet's RSS feed **and** its chronological
/// listing page are requested concurrently with a true force-refresh (no caches, no ETags) and a
/// strict per-outlet budget (5 s), then merged by canonical URL and sorted to the second.
///
/// Listing pages (December 2026): Digi24's homepage "Ultimele știri" block (dd.MM.yyyy HH:mm),
/// `stirileprotv.ro/ultimele-stiri/`, the Observator / Agerpres / Kanal D homepages, and
/// HotNews' WordPress REST endpoint (exact `date_gmt` to the second, ahead of feed caching).
public actor LatestWireService {
    private let client: any HTTPFetching
    private let health: SourceHealthTracker
    private let perSourceTimeout: Duration
    private var firstSeen: [String: Date] = [:]
    /// Items that appeared between two refreshes at most `discoveryGap` apart.
    private var discovered: Set<String> = []
    private var lastSuccess: [NewsSource: Date] = [:]
    private static let discoveryGap: TimeInterval = 5 * 60
    private var previousIDs: Set<String> = []

    public init(client: any HTTPFetching = HTTPClient(timeout: 5), perSourceTimeout: Duration = .seconds(5),
                health: SourceHealthTracker = .shared) {
        self.client = client
        self.health = health
        self.perSourceTimeout = perSourceTimeout
    }

    /// - Parameter progress: called (on the actor's executor) as each outlet completes.
    public func refresh(
        sources: [NewsSource] = NewsSource.allCases,
        progress: (@Sendable (NewsSource, Bool) async -> Void)? = nil
    ) async -> LatestWireSnapshot {
        let client = client, timeout = perSourceTimeout, health = health
        var candidates: [WireCandidate] = []
        var failed: Set<NewsSource> = []
        let customLimiter = AsyncLimiter(FeedService.customConcurrency)
        await withTaskGroup(of: (NewsSource, [WireCandidate]?).self) { group in
            for source in sources {
                group.addTask {
                    let result: [WireCandidate]??
                    if source.isCustom {
                        // Custom feeds: at most 4 at a time, 8 s each.
                        result = await customLimiter.run {
                            await withTimeout(FeedService.customTimeout) { await Self.fetch(source: source, client: client, health: health) }
                        }
                    } else {
                        result = await withTimeout(timeout) { await Self.fetch(source: source, client: client, health: health) }
                    }
                    if result == nil {
                        await health.record(SourceHealthSnapshot(source: source, channel: .latest, httpStatus: nil, itemCount: 0,
                                                                 strategy: .primary, endpoint: "—", error: "Timp de așteptare depășit"))
                    }
                    return (source, result ?? nil)
                }
            }
            for await (source, result) in group {
                if let result, !result.isEmpty {
                    candidates += result
                } else {
                    failed.insert(source)
                }
                await progress?(source, result?.isEmpty == false)
            }
        }
        let now = Date.now
        for candidate in candidates where firstSeen[candidate.article.id] == nil {
            firstSeen[candidate.article.id] = now
            if let last = lastSuccess[candidate.article.source], now.timeIntervalSince(last) <= Self.discoveryGap {
                discovered.insert(candidate.article.id)
            }
        }
        for source in Set(candidates.map(\.article.source)) { lastSuccess[source] = now }
        trimFirstSeen()
        var snapshot = LatestWireSnapshot()
        snapshot.items = LatestWire.merge(candidates, firstSeen: firstSeen, discovered: discovered, previousIDs: previousIDs, now: now)
        snapshot.newCount = snapshot.items.count { $0.isNew }
        snapshot.failedSources = failed
        snapshot.refreshedAt = now
        if !snapshot.items.isEmpty { previousIDs = Set(snapshot.items.map(\.id)) }
        return snapshot
    }

    private func trimFirstSeen() {
        guard firstSeen.count > 3000 else { return }
        let cutoff = Date.now.addingTimeInterval(-3 * 24 * 3600)
        firstSeen = firstSeen.filter { $0.value >= cutoff }
        discovered = discovered.filter { firstSeen[$0] != nil }
    }

    /// Outcome of one layer (RSS or listing page).
    struct Layer: Sendable {
        var candidates: [WireCandidate]?
        var status: Int?
        var reason: String?
        var label: String

        var succeeded: Bool { candidates?.isEmpty == false }
    }

    /// nil when every layer failed. Health: both layers → Primar; one layer → Fallback;
    /// only the generic homepage parser → Generic.
    static func fetch(source: NewsSource, client: any HTTPFetching, health: SourceHealthTracker? = nil) async -> [WireCandidate]? {
        // Custom non-WordPress sources have no chronological listing page: their feed is the wire
        // (no extra homepage download on every Latest refresh).
        let hasListing = source.isBuiltIn || source.isWordPress
        async let rss = fetchRSS(source: source, client: client)
        async let listing = optionalListingLayer(source: source, client: client, enabled: hasListing)
        let (feed, page) = await (rss, listing)
        let hasRSS: Bool
        if case .rss = source.feedKind { hasRSS = true } else { hasRSS = false }
        var layers = hasListing ? [page] : []
        if hasRSS { layers.insert(feed, at: 0) }
        let working = layers.filter(\.succeeded)
        let failures = layers.filter { !$0.succeeded }
        let reason = failures.map { "\($0.label): \($0.reason ?? "nicio știre găsită")" }.joined(separator: "; ")

        var candidates = working.flatMap { $0.candidates ?? [] }
        var strategy: SourceStrategy = failures.isEmpty ? .primary : .fallback
        var endpoint = working.map(\.label).joined(separator: " + ")
        var status = (working.first ?? failures.first)?.status
        if candidates.isEmpty {
            // Last resort: the generic `<article>` / JSON-LD / link parser on the homepage.
            let generic = await fetchGeneric(source: source, client: client)
            candidates = generic.candidates ?? []
            strategy = .generic
            endpoint = generic.label
            status = generic.status ?? status
        }
        await health?.record(SourceHealthSnapshot(
            source: source, channel: .latest, httpStatus: status, itemCount: candidates.count, strategy: strategy,
            endpoint: endpoint.isEmpty ? "—" : endpoint, error: reason.isEmpty ? nil : reason
        ))
        return candidates.isEmpty ? nil : candidates
    }

    private static func optionalListingLayer(source: NewsSource, client: any HTTPFetching, enabled: Bool) async -> Layer {
        guard enabled else { return Layer(label: "Listă cronologică") }
        return await fetchListingLayer(source: source, client: client)
    }

    static func fetchRSS(source: NewsSource, client: any HTTPFetching) async -> Layer {
        guard case .rss(let url) = source.feedKind else { return Layer(label: "RSS") }
        let data: Data
        let status: Int
        switch await FetchOutcome.attempt(client, url, policy: .forceRefresh) {
        case .data(let body, _, let code): (data, status) = (body, code)
        case .notModified: return Layer(candidates: nil, status: 304, reason: "neschimbat", label: "RSS")
        case .failed(let code, let reason): return Layer(candidates: nil, status: code, reason: reason, label: "RSS")
        }
        let parsed = source.isCustom ? (try? CustomFeedParser.parse(data))?.items : try? RSSParser.parse(data)
        guard let items = parsed else {
            return Layer(candidates: nil, status: status, reason: "flux ilizibil", label: "RSS")
        }
        let precisions = Dictionary(items.map { item in
            (URLCanonicalizer.canonical(URL(string: item.link.isEmpty ? item.guid : item.link) ?? source.homepageURL),
             RSSDateParser.hasSeconds(item.pubDate) ? RomanianDateParser.Precision.second : .minute)
        }, uniquingKeysWith: { a, _ in a })
        let candidates = FeedItemMapper.articles(from: items, source: source).map { article in
            WireCandidate(article: article, precision: precisions[article.id] ?? .minute)
        }
        return Layer(candidates: candidates, status: status, reason: candidates.isEmpty ? "flux gol" : nil, label: "RSS")
    }

    public static func listingEndpoint(for source: NewsSource) -> (url: URL, format: ArchiveSearchProvider.Format) {
        switch source {
        case .protv:
            (URL(string: "https://stirileprotv.ro/ultimele-stiri/") ?? source.homepageURL, .html)
        case .hotnews:
            (URL(string: "https://hotnews.ro/wp-json/wp/v2/posts?per_page=30&orderby=date"
                + "&_fields=date,date_gmt,link,title,excerpt,jetpack_featured_media_url,parsely,yoast_head_json") ?? source.homepageURL,
             .wordpressJSON)
        case .digi24, .observator, .agerpres, .kanald:
            (source.homepageURL, .html)
        default:
            // Custom WordPress sources: the REST list is exact to the second; other custom
            // sources rely on their feed (the homepage is only the generic last resort).
            if source.isWordPress, let url = WordPressSite(source.homepageURL).latestURL() {
                (url, .wordpressJSON)
            } else {
                (source.homepageURL, .html)
            }
        }
    }

    /// Compatibility wrapper: the listing layer's candidates, nil when it failed.
    static func fetchListing(source: NewsSource, client: any HTTPFetching) async -> [WireCandidate]? {
        await fetchListingLayer(source: source, client: client).candidates
    }

    /// The chronological listing page; when a dedicated listing (ProTV "ultimele știri",
    /// HotNews REST) fails or parses empty, the homepage listing is tried instead.
    static func fetchListingLayer(source: NewsSource, client: any HTTPFetching) async -> Layer {
        let endpoint = listingEndpoint(for: source)
        var layer = await listingLayer(url: endpoint.url, format: endpoint.format, source: source, client: client,
                                       label: endpoint.url == source.homepageURL ? "Pagina principală" : "Listă cronologică")
        if !layer.succeeded, endpoint.url != source.homepageURL {
            let home = await listingLayer(url: source.homepageURL, format: .html, source: source, client: client, label: "Pagina principală")
            if home.succeeded {
                layer = Layer(candidates: home.candidates, status: home.status,
                              reason: nil, label: "Pagina principală (în locul listei)")
            }
        }
        return layer
    }

    private static func listingLayer(
        url: URL, format: ArchiveSearchProvider.Format, source: NewsSource, client: any HTTPFetching, label: String
    ) async -> Layer {
        let data: Data
        let status: Int
        switch await FetchOutcome.attempt(client, url, policy: .forceRefresh) {
        case .data(let body, _, let code): (data, status) = (body, code)
        case .notModified: return Layer(candidates: nil, status: 304, reason: "neschimbat", label: label)
        case .failed(let code, let reason): return Layer(candidates: nil, status: code, reason: reason, label: label)
        }
        let now = Date.now
        let candidates: [WireCandidate]
        switch format {
        case .wordpressJSON:
            candidates = WordPressPostsParser.articles(from: data, source: source, now: now)
                .map { WireCandidate(article: $0, precision: .second) }
        case .html:
            let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            // Only items that print a date belong on a chronological wire.
            candidates = ArticleListingParser.items(html: html, source: source).compactMap { item in
                guard let published = item.published else { return nil }
                guard let article = ArticleListingParser.articles(from: [item], source: source, now: now).first else { return nil }
                return WireCandidate(article: article, precision: published.precision)
            }
        }
        return Layer(candidates: candidates, status: status, reason: candidates.isEmpty ? "nicio știre găsită" : nil, label: label)
    }

    /// Generic parser over the homepage (dates from `<time>` / JSON-LD / URL, else "now").
    static func fetchGeneric(source: NewsSource, client: any HTTPFetching) async -> Layer {
        switch await FetchOutcome.attempt(client, source.homepageURL, policy: .forceRefresh) {
        case .data(let data, _, let status):
            let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            let candidates = GenericListingParser.articles(html: html, source: source)
                .map { WireCandidate(article: $0, precision: .day) }
            return Layer(candidates: candidates, status: status, reason: candidates.isEmpty ? "nicio știre găsită" : nil, label: "Parser generic")
        case .notModified:
            return Layer(candidates: nil, status: 304, reason: "neschimbat", label: "Parser generic")
        case .failed(let status, let reason):
            return Layer(candidates: nil, status: status, reason: reason, label: "Parser generic")
        }
    }
}
