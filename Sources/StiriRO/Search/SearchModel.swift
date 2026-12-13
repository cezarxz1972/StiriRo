import Foundation
import Observation
import StiriCore

/// All-time search: instant local matches (feed cache, library, earlier archive hits) followed,
/// after a 400 ms debounce, by every outlet's remote archive search. Typing, Esc or clearing
/// cancels whatever is in flight.
///
/// A query naming one calendar day ("5 dec 2023", "05.12.2023", "ieri", optionally with
/// keywords) switches to the date archive: cached articles of that day at once, then every
/// outlet's real day archive (sitemaps / WordPress date window / Agerpres digest), strictly
/// filtered to the Bucharest calendar day and paged locally.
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
    /// Set when the text names one calendar day.
    private(set) var dateQuery: DateQuery?
    /// Per-outlet outcome of the date archive (subtle notes under the controls).
    private(set) var sourceStatuses: [NewsSource: SourceArchiveStatus] = [:]
    /// Date-archive matches before local paging.
    private(set) var totalCount = 0

    @ObservationIgnored private var local: [Article] = []
    @ObservationIgnored private var remote: [Article] = []
    @ObservationIgnored private var page = 1
    @ObservationIgnored private var sourcesWithMore: Set<NewsSource> = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var moreTask: Task<Void, Never>?
    @ObservationIgnored private var visibleLimit = SearchModel.datePageSize
    private static let datePageSize = 40

    private let store: ArticleStore?
    private let service = ArchiveSearchService()
    private let dateService = DateArchiveService()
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
        // A cleared search starts over in "Toate" (e.g. after an author filter).
        if query.isEmpty { query.mode = .all }
        restart()
    }

    func setMode(_ mode: SearchQuery.MatchMode) {
        guard mode != query.mode else { return }
        query.mode = mode
        // A date archive is already loaded: the mode only changes how keywords match.
        if dateQuery != nil { recompute() } else { restart() }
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
        if dateQuery != nil {
            // The whole day is already loaded for every outlet: filter locally.
            visibleLimit = Self.datePageSize
            recompute()
        } else {
            restart()
        }
    }

    /// Search text for the same keywords `offset` days away, or nil past today.
    func shiftedDayText(by offset: Int) -> String? {
        guard let dateQuery else { return nil }
        let target = dateQuery.day.adding(days: offset)
        guard target <= CalendarDay(containing: .now) else { return nil }
        return dateQuery.text(for: target)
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
        dateQuery = nil
        sourceStatuses = [:]
        totalCount = 0
        visibleLimit = Self.datePageSize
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
        sourceStatuses = [:]
        visibleLimit = Self.datePageSize
        guard !query.isEmpty else {
            cancel()
            return
        }
        if let date = DateQueryParser.parse(query.text) {
            restartDateArchive(date)
            return
        }
        dateQuery = nil
        totalCount = 0
        let query = query
        isSearchingRemote = true
        task = Task { [weak self, store, service] in
            // 1. Local, no date cutoff, after a tiny debounce: the store is an actor, so without
            // it fast typing would queue one full local scan per keystroke behind each other.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            let local: [Article]
            if let store {
                local = await store.searchLocal(query)
            } else {
                local = self.searchFallback(query)
            }
            guard !Task.isCancelled else { return }
            self.local = local
            self.recompute()

            // 2. Remote archives after the debounce (400 ms from the keystroke in all).
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            let page = await service.search(query, page: 1)
            guard !Task.isCancelled else { return }
            self.apply(page)
            self.isSearchingRemote = false
            self.remoteFinished = true
            await store?.storeArchive(page.articles)
        }
    }

    /// Date archive: the day's cached articles at once, then every outlet's archive for that day.
    private func restartDateArchive(_ date: DateQuery) {
        dateQuery = date
        local = []
        // Newest first by default for a day; relevance only means something with keywords.
        if !date.hasKeywords && query.sort == .relevance { query.sort = .newest }
        isSearchingRemote = true
        recompute()
        task = Task { [weak self, store, dateService] in
            guard let self else { return }
            let local: [Article]
            if let store {
                local = await store.articles(on: date.day)
            } else {
                local = DateArchiveProvider.filter(self.fallbackArticles(), to: date.day)
            }
            guard !Task.isCancelled else { return }
            self.local = local
            self.recompute()

            // Short debounce so stepping or typing through dates does not fire every request.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let result = await dateService.articles(on: date.day)
            guard !Task.isCancelled else { return }
            self.remote = result.articles
            self.sourceStatuses = result.statuses
            self.failedSources = Set(result.statuses.compactMap { $0.value == .failed ? $0.key : nil })
            self.isSearchingRemote = false
            self.remoteFinished = true
            self.recompute()
        }
    }

    /// "Încarcă mai multe rezultate": the next page from outlets that still have more.
    func loadMore() {
        if dateQuery != nil {
            guard canLoadMore else { return }
            visibleLimit += Self.datePageSize
            recompute()
            return
        }
        guard canLoadMore, !isLoadingMore else { return }
        isLoadingMore = true
        page += 1
        let query = query, next = page
        let sources = query.activeSources.filter(sourcesWithMore.contains)
        moreTask = Task { [weak self, store, service] in
            let result = await service.search(query, page: next, sources: sources)
            // A newer query (restart) cancels this task; the text check also covers a page that
            // finished in the same main-actor turn as the keystroke.
            guard !Task.isCancelled, let self, self.query.text == query.text, self.dateQuery == nil else { return }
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
        if let dateQuery {
            recomputeDateArchive(dateQuery)
            return
        }
        let filteredRemote = remote.filter { article in
            guard query.sources.isEmpty || query.sources.contains(article.source) else { return false }
            // Outlets matched "Toate" server-side (often on body text); title/author modes are strict.
            return query.mode == .all || SearchMatcher.matches(article, query: query)
        }
        results = SearchMatcher.sorted(SearchMatcher.merge(local: local, remote: filteredRemote), query: query)
    }

    private func recomputeDateArchive(_ date: DateQuery) {
        let keywordQuery = SearchQuery(text: date.keywords, mode: query.mode, sort: query.sort, sources: query.sources)
        let merged = SearchMatcher.merge(local: local, remote: remote).filter { article in
            guard query.sources.isEmpty || query.sources.contains(article.source) else { return false }
            return !date.hasKeywords || SearchMatcher.matches(article, query: keywordQuery)
        }
        let sorted: [Article]
        switch query.sort {
        case .oldest: sorted = merged.sorted { ($0.publishedAt, $0.id) < ($1.publishedAt, $1.id) }
        case .newest: sorted = merged.sorted { ($0.publishedAt, $0.id) > ($1.publishedAt, $1.id) }
        case .relevance:
            sorted = date.hasKeywords ? SearchMatcher.sorted(merged, query: keywordQuery)
                : merged.sorted { ($0.publishedAt, $0.id) > ($1.publishedAt, $1.id) }
        }
        totalCount = sorted.count
        results = Array(sorted.prefix(visibleLimit))
        canLoadMore = sorted.count > visibleLimit
    }

    private func searchFallback(_ query: SearchQuery) -> [Article] {
        SearchMatcher.sorted(fallbackArticles().filter { SearchMatcher.matches($0, query: query) }, query: query)
    }
}
