import Foundation
import Observation
import StiriCore

/// All-time search: instant local matches (feed cache, library, earlier archive hits) followed,
/// after a 400 ms debounce, by every outlet's remote archive search. Typing, Esc or clearing
/// cancels whatever is in flight.
@Observable
@MainActor
final class SearchModel {
    private(set) var query = SearchQuery(text: "")
    private(set) var results: [Article] = []
    private(set) var isSearchingRemote = false
    private(set) var isLoadingMore = false
    private(set) var failedSources: Set<NewsSource> = []
    private(set) var canLoadMore = false
    private(set) var remoteFinished = false

    @ObservationIgnored private var local: [Article] = []
    @ObservationIgnored private var remote: [Article] = []
    @ObservationIgnored private var page = 1
    @ObservationIgnored private var sourcesWithMore: Set<NewsSource> = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var moreTask: Task<Void, Never>?

    private let store: ArticleStore?
    private let service = ArchiveSearchService()
    /// In-memory articles to search when no database is available.
    @ObservationIgnored var fallbackArticles: () -> [Article] = { [] }

    init(store: ArticleStore?) {
        self.store = store
    }

    var isActive: Bool { !query.isEmpty }

    // MARK: Input

    func update(text: String) {
        guard text != query.text else { return }
        query.text = text
        restart()
    }

    func setMode(_ mode: SearchQuery.MatchMode) {
        guard mode != query.mode else { return }
        query.mode = mode
        restart()
    }

    func setSort(_ sort: SearchQuery.Sort) {
        guard sort != query.sort else { return }
        query.sort = sort
        recompute()
    }

    /// nil selects "Toate sursele".
    func selectSource(_ source: NewsSource?) {
        let sources: Set<NewsSource> = source.map { [$0] } ?? []
        guard sources != query.sources else { return }
        query.sources = sources
        restart()
    }

    func cancel() {
        task?.cancel()
        moreTask?.cancel()
        task = nil
        moreTask = nil
        query.text = ""
        local = []
        remote = []
        results = []
        isSearchingRemote = false
        isLoadingMore = false
        canLoadMore = false
        failedSources = []
    }

    // MARK: Searching

    private func restart() {
        task?.cancel()
        moreTask?.cancel()
        isLoadingMore = false
        remote = []
        page = 1
        sourcesWithMore = []
        failedSources = []
        canLoadMore = false
        remoteFinished = false
        let query = query
        guard !query.isEmpty else {
            cancel()
            return
        }
        isSearchingRemote = true
        task = Task { [weak self, store, service] in
            // 1. Local, instant, no date cutoff.
            guard let self else { return }
            let local: [Article]
            if let store {
                local = await store.searchLocal(query)
            } else {
                local = self.searchFallback(query)
            }
            guard !Task.isCancelled else { return }
            self.local = local
            self.recompute()

            // 2. Remote archives after the debounce.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let page = await service.search(query, page: 1)
            guard !Task.isCancelled else { return }
            self.apply(page)
            self.isSearchingRemote = false
            self.remoteFinished = true
            await store?.storeArchive(page.articles)
        }
    }

    /// "Încarcă mai multe rezultate": the next page from outlets that still have more.
    func loadMore() {
        guard canLoadMore, !isLoadingMore else { return }
        isLoadingMore = true
        page += 1
        let query = query, next = page
        let sources = query.activeSources.filter(sourcesWithMore.contains)
        moreTask = Task { [weak self, store, service] in
            let result = await service.search(query, page: next, sources: sources)
            guard !Task.isCancelled, let self else { return }
            self.sourcesWithMore = result.sourcesWithMore
            self.failedSources.formUnion(result.failedSources)
            self.remote = SearchMatcher.merge(local: self.remote, remote: result.articles)
            self.canLoadMore = !result.sourcesWithMore.isEmpty
            self.isLoadingMore = false
            self.recompute()
            await store?.storeArchive(result.articles)
        }
    }

    private func apply(_ page: ArchiveSearchPage) {
        remote = page.articles
        sourcesWithMore = page.sourcesWithMore
        failedSources = page.failedSources
        canLoadMore = !page.sourcesWithMore.isEmpty
        recompute()
    }

    private func recompute() {
        let filteredRemote = remote.filter { article in
            guard query.sources.isEmpty || query.sources.contains(article.source) else { return false }
            // Outlets matched "Toate" server-side (often on body text); title/author modes are strict.
            return query.mode == .all || SearchMatcher.matches(article, query: query)
        }
        results = SearchMatcher.sorted(SearchMatcher.merge(local: local, remote: filteredRemote), query: query)
    }

    private func searchFallback(_ query: SearchQuery) -> [Article] {
        SearchMatcher.sorted(fallbackArticles().filter { SearchMatcher.matches($0, query: query) }, query: query)
    }
}
