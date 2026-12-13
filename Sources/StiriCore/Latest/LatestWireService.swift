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
    private let client: HTTPClient
    private let perSourceTimeout: Duration
    private var firstSeen: [String: Date] = [:]
    private var previousIDs: Set<String> = []

    public init(client: HTTPClient = HTTPClient(timeout: 5), perSourceTimeout: Duration = .seconds(5)) {
        self.client = client
        self.perSourceTimeout = perSourceTimeout
    }

    /// - Parameter progress: called (on the actor's executor) as each outlet completes.
    public func refresh(
        sources: [NewsSource] = NewsSource.allCases,
        progress: (@Sendable (NewsSource, Bool) async -> Void)? = nil
    ) async -> LatestWireSnapshot {
        let client = client, timeout = perSourceTimeout
        var candidates: [WireCandidate] = []
        var failed: Set<NewsSource> = []
        await withTaskGroup(of: (NewsSource, [WireCandidate]?).self) { group in
            for source in sources {
                group.addTask {
                    let result = await withTimeout(timeout) { await Self.fetch(source: source, client: client) }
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
        }
        trimFirstSeen()
        var snapshot = LatestWireSnapshot()
        snapshot.items = LatestWire.merge(candidates, firstSeen: firstSeen, previousIDs: previousIDs, now: now)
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
    }

    /// nil when both layers failed.
    static func fetch(source: NewsSource, client: HTTPClient) async -> [WireCandidate]? {
        async let rss = fetchRSS(source: source, client: client)
        async let listing = fetchListing(source: source, client: client)
        let (feed, page) = await (rss, listing)
        if feed == nil && page == nil { return nil }
        return (feed ?? []) + (page ?? [])
    }

    static func fetchRSS(source: NewsSource, client: HTTPClient) async -> [WireCandidate]? {
        guard case .rss(let url) = source.feedKind,
              let data = try? await client.getData(url, policy: .forceRefresh),
              let items = try? RSSParser.parse(data) else { return nil }
        let precisions = Dictionary(items.map { item in
            (URLCanonicalizer.canonical(URL(string: item.link.isEmpty ? item.guid : item.link) ?? source.homepageURL),
             RSSDateParser.hasSeconds(item.pubDate) ? RomanianDateParser.Precision.second : .minute)
        }, uniquingKeysWith: { a, _ in a })
        return FeedItemMapper.articles(from: items, source: source).map { article in
            WireCandidate(article: article, precision: precisions[article.id] ?? .minute)
        }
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
        }
    }

    static func fetchListing(source: NewsSource, client: HTTPClient) async -> [WireCandidate]? {
        let endpoint = listingEndpoint(for: source)
        guard let data = try? await client.getData(endpoint.url, policy: .forceRefresh) else { return nil }
        let now = Date.now
        switch endpoint.format {
        case .wordpressJSON:
            return WordPressPostsParser.articles(from: data, source: source, now: now)
                .map { WireCandidate(article: $0, precision: .second) }
        case .html:
            let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            // Only items that print a date belong on a chronological wire.
            return ArticleListingParser.items(html: html, source: source).compactMap { item in
                guard let published = item.published else { return nil }
                guard let article = ArticleListingParser.articles(from: [item], source: source, now: now).first else { return nil }
                return WireCandidate(article: article, precision: published.precision)
            }
        }
    }
}
