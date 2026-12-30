import Foundation

/// Fetches all feeds and homepages concurrently. One outlet failing never blocks the others.
///
/// Each outlet degrades through an ordered fallback chain instead of going dark:
/// - RSS outlets: RSS → (HotNews: WordPress REST) → homepage listing parser → generic parser.
/// - Agerpres (no usable RSS): homepage listing parser → generic parser.
/// The homepage is downloaded once per refresh anyway (prominence and thumbnails), so the
/// homepage fallbacks cost no extra request. Every outcome is recorded passively in
/// `SourceHealthTracker`.
public actor FeedService {
    private let client: any HTTPFetching
    private let health: SourceHealthTracker
    private let validatorCache: HTTPValidatorCache
    /// What the last download of each homepage gave (order and thumbnails, not the page): served
    /// again when the outlet answers 304. A homepage is asked for conditionally only while this exists.
    private var homepageMemo: [NewsSource: HomepageResult] = [:]

    public init(client: any HTTPFetching = ResilientFetcher(HTTPClient()), health: SourceHealthTracker = .shared,
                validatorCache: HTTPValidatorCache = HTTPValidatorCache()) {
        self.client = client
        self.health = health
        self.validatorCache = validatorCache
    }

    /// - Parameter validators: conditional-request values per source; pass only for sources
    ///   whose articles are cached locally, so a 304 can be served from cache.
    ///   Homepages keep their own (`HTTPValidatorCache`).
    ///   - policy: `.forceRefresh` bypasses all caches and ignores stored validators (⌘R).
    ///   - sources: outlets to fetch (all by default).
    public func refresh(
        validators: [NewsSource: HTTPValidators],
        policy: HTTPClient.FetchPolicy = .standard,
        sources: [NewsSource] = NewsSource.allCases
    ) async -> FeedSnapshot {
        let validators = policy == .forceRefresh ? [:] : validators
        async let feeds = fetchFeeds(sources: sources, validators: validators, policy: policy)
        async let homepages = fetchHomepages(sources: sources, policy: policy)
        let (feedResults, pages) = await (feeds, homepages)

        var snapshot = FeedSnapshot()
        for (source, page) in pages where !page.slugs.isEmpty {
            snapshot.homepageSlugs[source] = page.slugs
        }
        let client = client
        let resolved = await withTaskGroup(of: (NewsSource, SourceFetchResult, HTTPValidators?, SourceHealthSnapshot).self) { group in
            for feed in feedResults {
                let page = pages[feed.source] ?? HomepageResult()
                group.addTask {
                    await Self.resolve(feed, page: page, client: client, policy: policy)
                }
            }
            var all: [(NewsSource, SourceFetchResult, HTTPValidators?, SourceHealthSnapshot)] = []
            for await entry in group { all.append(entry) }
            return all
        }
        for (source, result, newValidators, sourceHealth) in resolved {
            snapshot.results[source] = result
            if let newValidators { snapshot.validators[source] = newValidators }
            // A stopped request says nothing about the outlet: its last real state stays.
            if case .cancelled = result { continue }
            snapshot.health[source] = sourceHealth
            await health.record(sourceHealth)
        }
        return snapshot
    }

    /// Primary result of one outlet before fallbacks.
    struct FeedAttempt: Sendable {
        var source: NewsSource
        var result: SourceFetchResult
        var validators: HTTPValidators?
        var status: Int?
    }

    /// Applies the outlet's fallback chain when the primary path failed or came back empty.
    static func resolve(
        _ feed: FeedAttempt, page: HomepageResult, client: any HTTPFetching, policy: HTTPClient.FetchPolicy
    ) async -> (NewsSource, SourceFetchResult, HTTPValidators?, SourceHealthSnapshot) {
        let source = feed.source
        // Custom sources never download their homepage up front: it is fetched only when the
        // feed fails (one request less per refresh for every custom source).
        let homepageInput: FallbackStep<Article>.Input = source.isCustom ? .url(source.homepageURL)
            : page.isUnchanged ? .url(source.homepageURL)
            : page.data.map { .data($0, status: page.status ?? 200) }
            ?? .unavailable(status: page.status, reason: page.failure ?? "indisponibilă")

        switch (source.feedKind, feed.result) {
        case (.rss, .fresh(let articles)):
            // Fill the thumbnails still missing from the homepage.
            let filled = articles.map { article in
                guard article.imageURL == nil, let image = page.images[article.slug] else { return article }
                var copy = article
                copy.imageURL = image
                return copy
            }
            let health = SourceHealthSnapshot(source: source, channel: .feed, httpStatus: feed.status ?? 200,
                                              itemCount: filled.count, strategy: .primary, endpoint: "RSS")
            return (source, .fresh(filled), feed.validators, health)
        case (.rss, .notModified):
            let health = SourceHealthSnapshot(source: source, channel: .feed, httpStatus: 304, itemCount: 0,
                                              strategy: .primary, endpoint: "RSS · 304 Neschimbat")
            return (source, .notModified, feed.validators, health)
        case (.homepage, _) where page.isUnchanged:
            let health = SourceHealthSnapshot(source: source, channel: .feed, httpStatus: 304, itemCount: 0,
                                              strategy: .primary, endpoint: "Pagina principală · 304 Neschimbat")
            return (source, .notModified, nil, health)
        default:
            break
        }

        var steps: [FallbackStep<Article>] = []
        if case .rss = source.feedKind, case .failed(let reason) = feed.result {
            steps.append(FallbackStep("RSS", .unavailable(status: feed.status, reason: reason), strategy: .primary) { _ in [] })
        }
        steps += fallbackSteps(for: source, homepage: homepageInput)
        let outcome = await FallbackChain.run(source: source, channel: .feed, steps: steps, client: client, policy: policy)
        let result: SourceFetchResult
        if !outcome.items.isEmpty {
            result = .fresh(outcome.items)
        } else if Task.isCancelled || outcome.health.error?.hasSuffix(FetchOutcome.cancelledReason) == true {
            result = .cancelled
        } else {
            result = .failed(outcome.health.error ?? "Sursa nu a putut fi încărcată.")
        }
        return (source, result, nil, outcome.health)
    }

    /// Ordered steps after the primary RSS feed (or, for Agerpres, including the primary).
    public static func fallbackSteps(for source: NewsSource, homepage: FallbackStep<Article>.Input) -> [FallbackStep<Article>] {
        var steps: [FallbackStep<Article>] = []
        let homepageStrategy: SourceStrategy
        if case .homepage = source.feedKind { homepageStrategy = .primary } else { homepageStrategy = .fallback }
        if source.isCustom, source.isWordPress, let rest = WordPressSite(source.homepageURL).latestURL() {
            steps.append(FallbackStep("WordPress REST", .url(rest), strategy: .fallback) { data in
                WordPressPostsParser.articles(from: data, source: source)
            })
        }
        if source.isCustom {
            // No outlet-specific listing parser: only the generic one.
            steps.append(FallbackStep("Parser generic", homepage, strategy: .generic) { data in
                GenericListingParser.articles(html: decode(data), source: source)
            })
            return steps
        }
        if source == .hotnews, let rest = URL(string: "https://hotnews.ro/wp-json/wp/v2/posts?per_page=30&orderby=date"
            + "&_fields=date,date_gmt,modified_gmt,link,title,excerpt,jetpack_featured_media_url,parsely,yoast_head_json") {
            steps.append(FallbackStep("WordPress REST", .url(rest), strategy: .fallback) { data in
                WordPressPostsParser.articles(from: data, source: source)
            })
        }
        steps.append(FallbackStep("Pagina principală", homepage, strategy: homepageStrategy) { data in
            let html = decode(data)
            let items = HomepageFeedParser.items(html: html, source: source)
            return FeedItemMapper.articles(from: items, source: source)
        })
        steps.append(FallbackStep("Parser generic", homepage, strategy: .generic) { data in
            GenericListingParser.articles(html: decode(data), source: source)
        })
        return steps
    }

    /// Articles of a homepage the person has open in NewsRo (`SiteCheckSheet`), read like a download.
    public static func articles(homepage html: String, source: NewsSource) -> [Article] {
        FeedItemMapper.articles(from: HomepageFeedParser.items(html: html, source: source), source: source)
    }

    static func decode(_ data: Data) -> String {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
    }

    private func fetchFeeds(
        sources: [NewsSource],
        validators: [NewsSource: HTTPValidators],
        policy: HTTPClient.FetchPolicy
    ) async -> [FeedAttempt] {
        let client = client
        // Custom feeds share at most `customConcurrency` connections, so ten added sources never
        // spike CPU, memory or the network; built-in outlets keep their own slots.
        let limiter = AsyncLimiter(Self.customConcurrency)
        return await withTaskGroup(of: FeedAttempt.self) { group in
            for source in sources {
                let sourceValidators = validators[source]
                group.addTask {
                    if source.isCustom {
                        return await limiter.run {
                            await Self.fetchCustomFeed(source, client: client, validators: sourceValidators, policy: policy)
                        }
                    }
                    switch source.feedKind {
                    case .homepage:
                        // Built from the homepage, which is fetched (once) by fetchHomepages.
                        return FeedAttempt(source: source, result: .failed("Fără RSS"))
                    case .rss(let feedURL):
                        switch await FetchOutcome.attempt(client, feedURL, validators: sourceValidators, policy: policy) {
                        case .notModified:
                            return FeedAttempt(source: source, result: .notModified, validators: sourceValidators, status: 304)
                        case .failed(let status, let reason):
                            return FeedAttempt(source: source, result: .failed(reason), status: status)
                        case .data(let data, let newValidators, let status):
                            let items = (try? RSSParser.parse(data)) ?? []
                            var articles = FeedItemMapper.articles(from: items, source: source)
                            if !articles.isEmpty, let sitemap = EditStampedFeed.sitemap(for: source) {
                                let times = await withTimeout(Self.sitemapTimeout) { try? await client.data(from: sitemap, policy: policy) }
                                articles = EditStampedFeed.corrected(articles, published: EditStampedFeed.publicationTimes((times ?? nil) ?? Data()))
                            }
                            if articles.isEmpty {
                                return FeedAttempt(source: source, result: .failed("Fluxul nu conține articole."), status: status)
                            }
                            if let posts = FeaturedImages.url(for: articles) {
                                let answer = await withTimeout(FeaturedImages.timeout) { try? await client.data(from: posts, policy: policy) }
                                articles = FeaturedImages.filling(articles, with: FeaturedImages.parse((answer ?? nil) ?? Data()))
                            }
                            return FeedAttempt(source: source, result: .fresh(articles), validators: newValidators, status: status)
                        }
                    }
                }
            }
            var results: [FeedAttempt] = []
            for await result in group { results.append(result) }
            return results
        }
    }

    /// Parallel custom feed downloads (OPML import, refresh).
    public static let customConcurrency = 4
    /// Budget of the publication-time sitemap that goes with an edit-stamped feed.
    static let sitemapTimeout: Duration = .seconds(8)
    /// Per-request budget for custom feeds.
    public static let customTimeout: Duration = .seconds(8)

    /// One custom RSS / Atom / RDF feed through the universal parser, within its time budget.
    static func fetchCustomFeed(_ source: NewsSource, client: any HTTPFetching, validators: HTTPValidators?,
                                policy: HTTPClient.FetchPolicy) async -> FeedAttempt {
        guard case .rss(let feedURL) = source.feedKind else {
            return FeedAttempt(source: source, result: .failed("Sursa nu mai există."))
        }
        let outcome = await withTimeout(customTimeout) {
            await FetchOutcome.attempt(client, feedURL, validators: validators, policy: policy)
        }
        switch outcome {
        case nil:
            return FeedAttempt(source: source, result: .failed("Timeout"))
        case .notModified?:
            return FeedAttempt(source: source, result: .notModified, validators: validators, status: 304)
        case .failed(let status, let reason)?:
            return FeedAttempt(source: source, result: .failed(reason), status: status)
        case .data(let data, let newValidators, let status)?:
            let articles = CustomFeedParser.articles(from: data, source: source)
            if articles.isEmpty {
                return FeedAttempt(source: source, result: .failed("Fluxul nu conține articole."), status: status)
            }
            return FeedAttempt(source: source, result: .fresh(articles), validators: newValidators, status: status)
        }
    }

    /// What one homepage contributed: prominence order, thumbnails, and the raw page kept for
    /// the listing fallbacks (released when the refresh ends).
    struct HomepageResult: Sendable {
        var slugs: [String] = []
        var images: [String: URL] = [:]
        var data: Data?
        var status: Int?
        var failure: String?
        /// 304: `slugs` and `images` come from the previous download.
        var isUnchanged = false
    }

    private func fetchHomepages(sources: [NewsSource], policy: HTTPClient.FetchPolicy) async -> [NewsSource: HomepageResult] {
        let client = client, cache = validatorCache
        let pages = await withTaskGroup(of: (NewsSource, HomepageResult).self) { group in
            for source in sources where source.isBuiltIn {
                let memo = homepageMemo[source]
                group.addTask {
                    let validators = memo == nil || policy == .forceRefresh ? nil : await cache.validators(for: source.homepageURL)
                    var result = HomepageResult()
                    switch await FetchOutcome.attempt(client, source.homepageURL, validators: validators, policy: policy) {
                    case .data(let data, let validators, let status):
                        await cache.record(validators, for: source.homepageURL)
                        let html = Self.decode(data)
                        result.slugs = HomepageProminenceParser.orderedSlugs(html: html, source: source)
                        result.images = HomepageImageParser.images(html: html, source: source)
                        result.data = data
                        result.status = status
                    case .notModified:
                        result = memo ?? result
                        result.isUnchanged = memo != nil
                        result.failure = "304 Neschimbat"
                        result.status = 304
                    case .failed(let status, let reason):
                        result.failure = reason
                        result.status = status
                    }
                    return (source, result)
                }
            }
            var results: [NewsSource: HomepageResult] = [:]
            for await (source, result) in group { results[source] = result }
            return results
        }
        for (source, page) in pages where page.data != nil {
            var memo = page
            memo.data = nil
            homepageMemo[source] = memo
        }
        return pages
    }
}
