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
/// listing page are requested concurrently, each layer within its own time budget (a slow listing
/// page never discards a feed that already arrived), then merged by canonical URL and sorted to the
/// second. The 60 s auto-refresh asks conditionally (304 = same items, nothing parsed); ⌘R bypasses
/// every cache.
///
/// Listing pages (December 2026): Digi24's homepage "Ultimele știri" block (dd.MM.yyyy HH:mm),
/// `stirileprotv.ro/ultimele-stiri/`, the Observator / Agerpres / Kanal D homepages, and
/// HotNews' WordPress REST endpoint (exact `date_gmt` to the second, ahead of feed caching).
public actor LatestWireService {
    private let client: any HTTPFetching
    private let health: SourceHealthTracker
    private let perSourceTimeout: Duration
    private let memo = LatestLayerMemo()
    private var firstSeen: [String: Date] = [:]
    /// Items that appeared between two refreshes at most `discoveryGap` apart.
    private var discovered: Set<String> = []
    private var lastSuccess: [NewsSource: Date] = [:]
    private static let discoveryGap: TimeInterval = 5 * 60
    private var previousIDs: Set<String> = []

    public init(client: any HTTPFetching = ResilientFetcher(HTTPClient(timeout: 5)), perSourceTimeout: Duration = .seconds(9),
                health: SourceHealthTracker = .shared) {
        self.client = client
        self.health = health
        self.perSourceTimeout = perSourceTimeout
    }

    /// - Parameter policy: `.forceRefresh` (⌘R) ignores what is remembered from the last pass.
    /// - Parameter progress: called (on the actor's executor) as each outlet completes.
    public func refresh(
        sources: [NewsSource] = NewsSource.allCases,
        policy: HTTPClient.FetchPolicy = .forceRefresh,
        progress: (@Sendable (NewsSource, Bool) async -> Void)? = nil
    ) async -> LatestWireSnapshot {
        let request = LayerRequest(client: client, policy: policy, memo: memo, timeout: perSourceTimeout)
        let health = health
        var candidates: [WireCandidate] = []
        var failed: Set<NewsSource> = []
        let customLimiter = AsyncLimiter(FeedService.customConcurrency)
        await withTaskGroup(of: (NewsSource, [WireCandidate]?).self) { group in
            for source in sources {
                group.addTask {
                    guard source.isCustom else { return (source, await Self.fetch(source: source, request: request, health: health)) }
                    // Custom feeds: at most 4 at a time, 8 s each.
                    var custom = request
                    custom.timeout = FeedService.customTimeout
                    return (source, await customLimiter.run { [custom] in
                        await Self.fetch(source: source, request: custom, health: health)
                    })
                }
            }
            for await (source, result) in group {
                if let result, !result.isEmpty {
                    candidates += result
                } else if !Task.isCancelled {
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

    /// How one refresh pass asks for its layers.
    struct LayerRequest: Sendable {
        var client: any HTTPFetching
        var policy: HTTPClient.FetchPolicy = .forceRefresh
        var memo: LatestLayerMemo?
        /// Budget of one layer, retry included.
        var timeout: Duration = .seconds(9)

        /// One URL as candidates: parsed when it changed, remembered ones on a 304.
        func layer(_ url: URL, label: String, parse: @Sendable (Data) -> (candidates: [WireCandidate], reason: String?)) async -> Layer {
            let known = policy == .forceRefresh ? nil : await memo?.entry(for: url)
            let client = client, policy = policy
            let outcome = await withTimeout(timeout) {
                await FetchOutcome.attempt(client, url, validators: known?.validators, policy: policy)
            } ?? .failed(status: nil, reason: Task.isCancelled ? FetchOutcome.cancelledReason : "Timeout")
            switch outcome {
            case .data(let data, let validators, let status):
                let (candidates, reason) = parse(data)
                if !candidates.isEmpty { await memo?.store(candidates, validators: validators, for: url) }
                return Layer(candidates: candidates, status: status, reason: candidates.isEmpty ? reason : nil, label: label)
            case .notModified:
                return Layer(candidates: known?.candidates, status: 304, reason: known == nil ? "304 Neschimbat" : nil, label: label)
            case .failed(let status, let reason):
                return Layer(candidates: nil, status: status, reason: reason, label: label)
            }
        }
    }

    /// Compatibility wrapper: a forced fetch without memory.
    static func fetch(source: NewsSource, client: any HTTPFetching, health: SourceHealthTracker? = nil) async -> [WireCandidate]? {
        await fetch(source: source, request: LayerRequest(client: client), health: health)
    }

    /// nil when every layer failed. Health: both layers → Primar; one layer → Fallback;
    /// only the generic homepage parser → Generic.
    static func fetch(source: NewsSource, request: LayerRequest, health: SourceHealthTracker?) async -> [WireCandidate]? {
        // Custom non-WordPress sources have no chronological listing page: their feed is the wire
        // (no extra homepage download on every Latest refresh).
        let hasListing = source.isBuiltIn || source.isWordPress
        async let rss = fetchRSS(source: source, request: request)
        async let listing = optionalListingLayer(source: source, request: request, enabled: hasListing)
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
        // Stopped by its caller: says nothing about the outlet.
        if Task.isCancelled { return candidates.isEmpty ? nil : candidates }
        // A site asking for a browser check, or for a pause, would only refuse the same page again.
        let isRefused = failures.contains { $0.reason == HTTPClient.HTTPError.browserCheckReason || $0.status == 429 }
        if candidates.isEmpty, !isRefused {
            // Last resort: the generic `<article>` / JSON-LD / link parser on the homepage.
            let generic = await fetchGeneric(source: source, request: request)
            candidates = generic.candidates ?? []
            strategy = .generic
            endpoint = generic.label
            status = generic.status ?? status
        }
        if Task.isCancelled { return candidates.isEmpty ? nil : candidates }
        await health?.record(SourceHealthSnapshot(
            source: source, channel: .latest, httpStatus: status, itemCount: candidates.count, strategy: strategy,
            endpoint: endpoint.isEmpty ? "—" : endpoint, error: reason.isEmpty ? nil : reason
        ))
        return candidates.isEmpty ? nil : candidates
    }

    private static func optionalListingLayer(source: NewsSource, request: LayerRequest, enabled: Bool) async -> Layer {
        guard enabled else { return Layer(label: "Listă cronologică") }
        return await fetchListingLayer(source: source, request: request)
    }

    static func fetchRSS(source: NewsSource, request: LayerRequest) async -> Layer {
        guard case .rss(let url) = source.feedKind else { return Layer(label: "RSS") }
        // Asked for together with the feed, so it adds no waiting.
        async let times = publicationTimes(source: source, request: request)
        var layer = await rssLayer(url, source: source, request: request)
        if EditStampedFeed.sitemap(for: source) != nil, let items = layer.candidates {
            let articles = EditStampedFeed.corrected(items.map(\.article), published: await times)
            layer.candidates = articles.map { WireCandidate(article: $0, precision: $0.hasVerifiedDate ? .second : .day) }
        }
        return layer
    }

    private static func publicationTimes(source: NewsSource, request: LayerRequest) async -> [String: Date] {
        guard let sitemap = EditStampedFeed.sitemap(for: source) else { return [:] }
        let client = request.client, policy = request.policy
        let data = await withTimeout(request.timeout) { try? await client.data(from: sitemap, policy: policy) }
        return EditStampedFeed.publicationTimes((data ?? nil) ?? Data())
    }

    private static func rssLayer(_ url: URL, source: NewsSource, request: LayerRequest) async -> Layer {
        await request.layer(url, label: "RSS") { data in
            let parsed = source.isCustom ? (try? CustomFeedParser.parse(data))?.items : try? RSSParser.parse(data)
            guard let items = parsed else { return ([], "flux ilizibil") }
            let precisions = Dictionary(items.map { item in
                (URLCanonicalizer.canonical(URL(string: item.link.isEmpty ? item.guid : item.link) ?? source.homepageURL),
                 RSSDateParser.hasSeconds(item.pubDate) ? RomanianDateParser.Precision.second : .minute)
            }, uniquingKeysWith: { a, _ in a })
            return (FeedItemMapper.articles(from: items, source: source).map { article in
                // A feed item without an hour has none to show.
                WireCandidate(article: article, precision: article.effectiveDatePrecision > .day ? precisions[article.id] ?? .minute : .day)
            }, "flux gol")
        }
    }

    public static func listingEndpoint(for source: NewsSource) -> (url: URL, format: ArchiveSearchProvider.Format) {
        switch source {
        case .protv:
            (URL(string: "https://stirileprotv.ro/ultimele-stiri/") ?? source.homepageURL, .html)
        case .hotnews:
            (URL(string: "https://hotnews.ro/wp-json/wp/v2/posts?per_page=30&orderby=date"
                + "&_fields=date,date_gmt,modified_gmt,link,title,excerpt,jetpack_featured_media_url,parsely,yoast_head_json") ?? source.homepageURL,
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
        await fetchListingLayer(source: source, request: LayerRequest(client: client)).candidates
    }

    /// The chronological listing page; when a dedicated listing (ProTV "ultimele știri",
    /// HotNews REST) fails or parses empty, the homepage listing is tried instead.
    static func fetchListingLayer(source: NewsSource, request: LayerRequest) async -> Layer {
        let endpoint = listingEndpoint(for: source)
        var layer = await listingLayer(url: endpoint.url, format: endpoint.format, source: source, request: request,
                                       label: endpoint.url == source.homepageURL ? "Pagina principală" : "Listă cronologică")
        if !layer.succeeded, endpoint.url != source.homepageURL {
            let home = await listingLayer(url: source.homepageURL, format: .html, source: source, request: request, label: "Pagina principală")
            if home.succeeded {
                layer = Layer(candidates: home.candidates, status: home.status,
                              reason: nil, label: "Pagina principală (în locul listei)")
            }
        }
        return layer
    }

    private static func listingLayer(
        url: URL, format: ArchiveSearchProvider.Format, source: NewsSource, request: LayerRequest, label: String
    ) async -> Layer {
        await request.layer(url, label: label) { data in
            let now = Date.now
            switch format {
            case .wordpressJSON:
                return (WordPressPostsParser.articles(from: data, source: source, now: now)
                    .map { WireCandidate(article: $0, precision: .second) }, "nicio știre găsită")
            case .rss:
                return (CustomFeedParser.articles(from: data, source: source, now: now).filter(\.hasVerifiedDate)
                    .map { WireCandidate(article: $0, precision: .second) }, "nicio știre găsită")
            case .html:
                // Only items that print a date belong on a chronological wire.
                return (ArticleListingParser.items(html: FeedService.decode(data), source: source).compactMap { item in
                    guard let published = item.published else { return nil }
                    guard let article = ArticleListingParser.articles(from: [item], source: source, now: now).first else { return nil }
                    return WireCandidate(article: article, precision: published.precision, isFromPage: true)
                }, "nicio știre găsită")
            }
        }
    }

    /// Generic parser over the homepage (dates from `<time>` / JSON-LD / URL, else "now").
    static func fetchGeneric(source: NewsSource, request: LayerRequest) async -> Layer {
        // Always a full answer: a remembered 304 belongs to the listing parser, not to this one.
        let full = LayerRequest(client: request.client, policy: .forceRefresh, memo: nil, timeout: min(request.timeout, .seconds(5)))
        return await full.layer(source.homepageURL, label: "Parser generic") { data in
            (GenericListingParser.articles(html: FeedService.decode(data), source: source)
                .map { WireCandidate(article: $0, precision: .day, isFromPage: true) }, "nicio știre găsită")
        }
    }
}

/// What each Latest layer last gave, with the validators it came with, so an unchanged page is
/// answered by a 304 and parsed once. In memory only, a few dozen small rows per layer.
actor LatestLayerMemo {
    struct Entry: Sendable {
        var validators: HTTPValidators
        var candidates: [WireCandidate]
    }

    static let limit = 40
    private var entries: [URL: Entry] = [:]

    func entry(for url: URL) -> Entry? { entries[url] }

    func store(_ candidates: [WireCandidate], validators: HTTPValidators, for url: URL) {
        // Without validators the outlet can never answer 304: nothing worth keeping.
        guard !validators.isEmpty else {
            entries[url] = nil
            return
        }
        if entries.count >= Self.limit, entries[url] == nil { entries.removeAll() }
        entries[url] = Entry(validators: validators, candidates: candidates)
    }
}
