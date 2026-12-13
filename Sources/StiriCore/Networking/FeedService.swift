import Foundation

/// Fetches all feeds and homepages concurrently. One outlet failing never blocks the others.
public actor FeedService {
    private let client: HTTPClient

    public init(client: HTTPClient = HTTPClient()) {
        self.client = client
    }

    /// - Parameter validators: conditional-request values per source; pass only for sources
    ///   whose articles are cached locally, so a 304 can be served from cache.
    ///   - policy: `.forceRefresh` bypasses all caches and ignores stored validators (⌘R).
    public func refresh(validators: [NewsSource: HTTPValidators], policy: HTTPClient.FetchPolicy = .standard) async -> FeedSnapshot {
        let validators = policy == .forceRefresh ? [:] : validators
        async let feeds = fetchFeeds(validators: validators, policy: policy)
        async let homepages = fetchHomepages(policy: policy)
        let (feedResults, pages) = await (feeds, homepages)

        var snapshot = FeedSnapshot()
        for (source, page) in pages where !page.slugs.isEmpty {
            snapshot.homepageSlugs[source] = page.slugs
        }
        for (source, result, newValidators) in feedResults {
            let page = pages[source]
            switch (source.feedKind, result) {
            case (.homepage, _):
                if let articles = page?.articles, !articles.isEmpty {
                    snapshot.results[source] = .fresh(articles)
                } else {
                    snapshot.results[source] = .failed(page?.failure ?? "Pagina principală nu conține articole.")
                }
            case (.rss, .fresh(let articles)):
                // Fill missing thumbnails (HotNews RSS has none) from the homepage.
                let images = page?.images ?? [:]
                snapshot.results[source] = .fresh(articles.map { article in
                    guard article.imageURL == nil, let image = images[article.slug] else { return article }
                    var copy = article
                    copy.imageURL = image
                    return copy
                })
            default:
                snapshot.results[source] = result
            }
            if let newValidators { snapshot.validators[source] = newValidators }
        }
        return snapshot
    }

    private func fetchFeeds(
        validators: [NewsSource: HTTPValidators],
        policy: HTTPClient.FetchPolicy
    ) async -> [(NewsSource, SourceFetchResult, HTTPValidators?)] {
        let client = client
        return await withTaskGroup(of: (NewsSource, SourceFetchResult, HTTPValidators?).self) { group in
            for source in NewsSource.allCases {
                let sourceValidators = validators[source]
                group.addTask {
                    do {
                        switch source.feedKind {
                        case .homepage:
                            // Built from the homepage, which is fetched (once) by fetchHomepages.
                            return (source, .notModified, nil)
                        case .rss(let feedURL):
                            switch try await client.get(feedURL, validators: sourceValidators, policy: policy) {
                            case .notModified:
                                return (source, .notModified, sourceValidators)
                            case .data(let data, let newValidators):
                                let items = try RSSParser.parse(data)
                                let articles = FeedItemMapper.articles(from: items, source: source)
                                if articles.isEmpty {
                                    return (source, .failed("Fluxul nu conține articole."), nil)
                                }
                                return (source, .fresh(articles), newValidators)
                            }
                        }
                    } catch is CancellationError {
                        return (source, .failed("Anulat"), nil)
                    } catch {
                        return (source, .failed(error.localizedDescription), nil)
                    }
                }
            }
            var results: [(NewsSource, SourceFetchResult, HTTPValidators?)] = []
            for await result in group { results.append(result) }
            return results
        }
    }

    /// What one homepage contributed: prominence order, thumbnails, and (for homepage-built
    /// outlets) the article list itself.
    struct HomepageResult: Sendable {
        var slugs: [String] = []
        var images: [String: URL] = [:]
        var articles: [Article]?
        var failure: String?
    }

    private func fetchHomepages(policy: HTTPClient.FetchPolicy) async -> [NewsSource: HomepageResult] {
        let client = client
        return await withTaskGroup(of: (NewsSource, HomepageResult).self) { group in
            for source in NewsSource.allCases {
                group.addTask {
                    var result = HomepageResult()
                    guard let data = try? await client.getData(source.homepageURL, policy: policy),
                          let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
                    else {
                        result.failure = "Pagina principală nu a putut fi încărcată."
                        return (source, result)
                    }
                    result.slugs = HomepageProminenceParser.orderedSlugs(html: html, source: source)
                    result.images = HomepageImageParser.images(html: html, source: source)
                    if case .homepage = source.feedKind {
                        let items = HomepageFeedParser.items(html: html, source: source)
                        result.articles = FeedItemMapper.articles(from: items, source: source)
                    }
                    return (source, result)
                }
            }
            var results: [NewsSource: HomepageResult] = [:]
            for await (source, result) in group { results[source] = result }
            return results
        }
    }
}
