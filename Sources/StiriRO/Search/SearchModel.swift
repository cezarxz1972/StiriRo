import Foundation
import Observation
import StiriCore

/// All-time search: instant local matches from the FTS5 index (feed cache, library, earlier
/// archive hits, cached bodies; prefix and mid-word) followed, after a 400 ms debounce, by pages
/// 1–3 of every outlet's remote archive search, fetched concurrently and stopping early per
/// outlet. "Scanează profund arhiva" pages on (up to 15 pages per outlet) until stopped or
/// exhausted. Every remote hit is indexed locally (metadata only). Typing, Esc or clearing
/// cancels whatever is in flight. Each outlet shows its own count and status; a failing one
/// gets "Reîncearcă" instead of disappearing.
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
    /// Per-outlet paging state of the keyword search (chips and status row).
    private(set) var sourceProgress: [NewsSource: SourceHarvestStatus] = [:]
    /// Results per outlet across every outlet (chip counts), independent of the outlet filter.
    private(set) var countsBySource: [NewsSource: Int] = [:]
    private(set) var totalAcrossSources = 0
    /// Body-only local matches: one highlighted context line per article id.
    private(set) var snippets: [String: IndexedSearchHit.BodySnippet] = [:]
    private(set) var isDeepScanning = false
    /// Pages fetched during the running deep scan (live counter).
    private(set) var deepScanPages = 0

    @ObservationIgnored private var local: [Article] = []
    @ObservationIgnored private var remote: [Article] = []
    @ObservationIgnored private var sourcesWithMore: Set<NewsSource> = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var moreTask: Task<Void, Never>?
    @ObservationIgnored private var visibleLimit = SearchModel.datePageSize
    private static let datePageSize = 40
    /// Local index page size (LIMIT/OFFSET in SQLite; never the whole index in memory).
    private static let localPageSize = 200
    /// Pages per outlet on a normal search, and per deep-scan run.
    static let initialPages = 3
    static let deepScanPages = 15
    @ObservationIgnored private var ledger = ArchiveHarvestLedger()
    @ObservationIgnored private var localOffset = 0
    @ObservationIgnored private var localHasMore = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var deepTask: Task<Void, Never>?
    @ObservationIgnored private var retryTasks: [NewsSource: Task<Void, Never>] = [:]
    @ObservationIgnored private var hydrationTasks: [Task<Void, Never>] = []
    /// Rows whose page is being read right now (real headline / byline on the way).
    private(set) var hydratingIDs: Set<String> = []

    private let store: ArticleStore?
    private let service = ArchiveSearchService()
    private let dateService = DateArchiveService()
    /// Reads the pages of the rows on screen: real headlines for sitemap entries, exact times,
    /// thumbnails and bylines (max 4 at once, 6 s each, cancelled with the query).
    private let hydrator = ArticleHydrator()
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
        // Every outlet is searched (and the whole day loaded) regardless of the chip: filter locally.
        visibleLimit = Self.datePageSize
        recompute()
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
        cancelBackgroundWork()
        task = nil
        moreTask = nil
        sourceProgress = [:]
        countsBySource = [:]
        totalAcrossSources = 0
        snippets = [:]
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

    private func cancelBackgroundWork() {
        generation += 1
        for task in hydrationTasks { task.cancel() }
        hydrationTasks = []
        hydratingIDs = []
        deepTask?.cancel()
        deepTask = nil
        for task in retryTasks.values { task.cancel() }
        retryTasks = [:]
        isDeepScanning = false
        deepScanPages = 0
    }

    private func restart() {
        task?.cancel()
        moreTask?.cancel()
        cancelBackgroundWork()
        isLoadingMore = false
        sourceProgress = [:]
        snippets = [:]
        localOffset = 0
        localHasMore = false
        remote = []
        sourcesWithMore = []
        failedSources = []
        canLoadMore = false
        remoteFinished = false
        sourceStatuses = [:]
        countsBySource = [:]
        totalAcrossSources = 0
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
        // Every outlet is searched; the chips filter locally.
        var allSources = query
        allSources.sources = []
        let query = allSources
        let sources = NewsSource.allCases
        ledger = ArchiveHarvestLedger(sources: sources)
        sourceProgress = ledger.statuses
        let generation = generation
        isSearchingRemote = true
        task = Task { [weak self, store, service] in
            // 1. Local index, no date cutoff, after a tiny debounce: the store is an actor, so
            // without it fast typing would queue one query per keystroke behind each other.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            if let store {
                let hits = await store.searchIndex(query, limit: Self.localPageSize)
                guard !Task.isCancelled else { return }
                self.applyLocal(hits, append: false)
            } else {
                self.local = self.searchFallback(query)
            }
            self.recompute()

            // 2. Remote archives after the debounce (400 ms from the keystroke in all):
            // pages 1–3 per outlet, concurrently, each outlet stopping once it runs out.
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            for source in sources { self.sourceProgress[source]?.state = .loading }
            let ledger = await service.harvest(query, sources: sources, maxPages: Self.initialPages) { [weak self] update in
                await self?.ingest(update, generation: generation)
            }
            guard !Task.isCancelled, generation == self.generation else { return }
            self.finishHarvest(ledger)
            self.isSearchingRemote = false
            self.remoteFinished = true
        }
    }

    private func applyLocal(_ hits: [IndexedSearchHit], append: Bool) {
        let articles = hits.map(\.article)
        local = append ? SearchMatcher.merge(local: local, remote: articles) : articles
        for hit in hits { if let snippet = hit.bodySnippet { snippets[hit.article.id] = snippet } }
        localOffset += hits.count
        localHasMore = hits.count >= Self.localPageSize
    }

    /// One outlet's page landed: merge, index locally (metadata only), update its chip.
    private func ingest(_ update: ArchiveHarvestUpdate, generation: Int) {
        guard generation == self.generation, dateQuery == nil else { return }
        sourceProgress[update.source] = update.status
        if isDeepScanning { deepScanPages += 1 }
        guard !update.articles.isEmpty else { return }
        remote = SearchMatcher.merge(local: remote, remote: update.articles)
        recompute()
        let articles = update.articles
        Task { [store] in await store?.storeArchive(articles) }
    }

    private func finishHarvest(_ ledger: ArchiveHarvestLedger) {
        self.ledger = ledger
        sourceProgress = ledger.statuses
        failedSources = Set(ledger.statuses.filter { $0.value.state.isFailed }.map(\.key))
        sourcesWithMore = Set(ledger.statuses.compactMap { $0.value.state == .hasMore ? $0.key : nil })
        canLoadMore = !sourcesWithMore.isEmpty || localHasMore
    }

    // MARK: Deep scan and retry

    /// "Scanează profund arhiva (toate paginile)": pages every outlet that still has more (or
    /// failed) up to 15 more pages, with a live counter; "Oprește scanarea" cancels.
    func startDeepScan() {
        guard dateQuery == nil, !query.isEmpty, !isDeepScanning else { return }
        let sources = NewsSource.allCases.filter { ledger.status($0).canContinue }
        guard !sources.isEmpty else { return }
        var allSources = query
        allSources.sources = []
        let query = allSources, generation = generation, start = ledger
        isDeepScanning = true
        deepScanPages = 0
        for source in sources { sourceProgress[source]?.state = .loading }
        deepTask = Task { [weak self, service] in
            var ledger = start
            for source in sources { ledger.resetFailure(source) }
            let result = await service.harvest(query, sources: sources, ledger: ledger, maxPages: Self.deepScanPages) { [weak self] update in
                await self?.ingest(update, generation: generation)
            }
            guard let self, generation == self.generation else { return }
            self.finishHarvest(result)
            self.isDeepScanning = false
        }
    }

    func stopDeepScan() {
        deepTask?.cancel()
        deepTask = nil
        isDeepScanning = false
        // Outlets cut off mid-page show as resumable at once; the cancelled scan then hands
        // back its ledger (pages already fetched are kept).
        for (source, status) in sourceProgress where status.state == .loading {
            sourceProgress[source]?.state = status.pagesFetched > 0 ? .hasMore : .idle
        }
    }

    var canDeepScan: Bool {
        dateQuery == nil && !query.isEmpty && remoteFinished
            && NewsSource.allCases.contains { ledger.status($0).canContinue }
    }

    /// "Reîncearcă" on one outlet's chip: the page that failed, then onwards (3 pages).
    func retry(_ source: NewsSource) {
        guard dateQuery == nil, !query.isEmpty else { return }
        var allSources = query
        allSources.sources = []
        let query = allSources, generation = generation
        var start = ledger
        start.resetFailure(source)
        sourceProgress[source]?.state = .loading
        failedSources.remove(source)
        retryTasks[source]?.cancel()
        retryTasks[source] = Task { [weak self, service] in
            let result = await service.harvest(query, sources: [source], ledger: start, maxPages: Self.initialPages) { [weak self] update in
                await self?.ingest(update, generation: generation)
            }
            guard let self, generation == self.generation else { return }
            self.ledger.adopt(result, for: source)
            self.finishHarvest(self.ledger)
            self.retryTasks[source] = nil
        }
    }

    /// Date archive: the day's cached articles at once, then every outlet's archive for that day,
    /// streamed outlet by outlet (each chip shows its live count and status), then the rows on
    /// screen are hydrated (real headlines, bylines). Everything found is indexed locally.
    private func restartDateArchive(_ date: DateQuery) {
        dateQuery = date
        local = []
        // Newest first by default for a day; relevance only means something with keywords.
        if !date.hasKeywords && query.sort == .relevance { query.sort = .newest }
        isSearchingRemote = true
        for source in NewsSource.allCases { sourceStatuses[source] = .loading }
        recompute()
        let generation = generation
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
            let result = await dateService.articles(on: date.day) { [weak self] update in
                await self?.ingestDay(update, generation: generation)
            }
            guard !Task.isCancelled, generation == self.generation else { return }
            self.remote = SearchMatcher.merge(local: self.remote, remote: result.articles)
            self.sourceStatuses = result.statuses
            self.failedSources = Set(result.statuses.compactMap { $0.value.isFailure ? $0.key : nil })
            self.isSearchingRemote = false
            self.remoteFinished = true
            self.recompute()
            let found = result.articles
            Task { [store] in await store?.storeDayArchive(found) }
        }
    }

    /// One outlet's batch or final status landed.
    private func ingestDay(_ update: DateArchiveUpdate, generation: Int) {
        guard generation == self.generation, dateQuery != nil else { return }
        sourceStatuses[update.source] = update.status
        if update.status.isFailure { failedSources.insert(update.source) } else { failedSources.remove(update.source) }
        guard !update.articles.isEmpty else { return }
        remote = SearchMatcher.merge(local: remote, remote: update.articles)
        recompute()
    }

    /// "Reîncearcă" for one outlet of the date archive.
    func retryDay(_ source: NewsSource) {
        guard let date = dateQuery else { return }
        let generation = generation
        sourceStatuses[source] = .loading
        failedSources.remove(source)
        retryTasks[source]?.cancel()
        retryTasks[source] = Task { [weak self, store, dateService, hydrator] in
            await hydrator.reset()
            let result = await dateService.articles(on: date.day, sources: [source]) { [weak self] update in
                await self?.ingestDay(update, generation: generation)
            }
            guard let self, generation == self.generation else { return }
            if let status = result.statuses[source] { self.sourceStatuses[source] = status }
            self.retryTasks[source] = nil
            let found = result.articles
            Task { [store] in await store?.storeDayArchive(found) }
        }
    }

    // MARK: Hydration (real headlines and bylines for the rows on screen)

    /// Low Power Mode keeps headline hydration (a slug is not readable) but skips byline-only
    /// lookups unless the user is searching by author.
    private var wantsAuthors: Bool {
        !ProcessInfo.processInfo.isLowPowerModeEnabled || query.mode == .author || (dateQuery?.hasKeywords ?? false)
    }

    /// Debounced: hydrates the visible batch (and, for "date + reporter" or author searches,
    /// the day's / results' authorless rows so a byline match is never missed).
    private func scheduleHydration() {
        let authors = wantsAuthors
        var candidates = results.prefix(visibleLimit).filter { ArticleHydrator.needsHydration($0, authors: authors) && !hydratingIDs.contains($0.id) }
        if let date = dateQuery, date.hasKeywords || query.mode == .author {
            // The keyword may be a reporter's name that only the page knows.
            let day = SearchMatcher.merge(local: local, remote: remote)
                .filter { $0.author == nil && (query.sources.isEmpty || query.sources.contains($0.source)) }
                .sorted { $0.publishedAt > $1.publishedAt }
            candidates += day.prefix(150).filter { !hydratingIDs.contains($0.id) }
        } else if dateQuery == nil, query.mode == .author {
            candidates += remote.filter { $0.author == nil && !hydratingIDs.contains($0.id) }.prefix(60)
        }
        var seen = Set<String>()
        candidates = candidates.filter { seen.insert($0.id).inserted }
        guard !candidates.isEmpty else { return }
        hydratingIDs.formUnion(candidates.map(\.id))
        let generation = generation
        let previous = hydrationTasks.last
        let task = Task { [weak self, hydrator, store] in
            // Let the previous batch finish its in-flight pages instead of restarting them.
            await previous?.value
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await hydrator.hydrate(candidates, authors: authors) { [weak self] article in
                await self?.applyHydrated(article, generation: generation)
                await store?.storeArchive([article])
                if let author = article.author { await store?.storeAuthor(author, for: article.id) }
            }
            self?.finishHydration(candidates.map(\.id), generation: generation)
        }
        hydrationTasks.append(task)
    }

    private func applyHydrated(_ article: Article, generation: Int) {
        guard generation == self.generation else { return }
        remote = SearchMatcher.merge(local: [article], remote: remote)
        local = local.map { $0.id == article.id ? article : $0 }
        hydratingIDs.remove(article.id)
        recompute(hydrate: false)
    }

    private func finishHydration(_ ids: [String], generation: Int) {
        guard generation == self.generation else { return }
        hydratingIDs.subtract(ids)
    }

    /// "Încarcă mai multe rezultate": the next local index page plus one more page from every
    /// outlet that still has more.
    func loadMore() {
        if dateQuery != nil {
            guard canLoadMore else { return }
            visibleLimit += Self.datePageSize
            recompute()
            return
        }
        guard canLoadMore, !isLoadingMore, !isDeepScanning else { return }
        isLoadingMore = true
        var allSources = query
        allSources.sources = []
        let query = allSources, generation = generation, offset = localOffset, start = ledger
        let wantsLocal = localHasMore
        let sources = NewsSource.allCases.filter(sourcesWithMore.contains)
        moreTask = Task { [weak self, store, service] in
            if wantsLocal, let store {
                let hits = await store.searchIndex(query, limit: Self.localPageSize, offset: offset)
                guard !Task.isCancelled, let self, generation == self.generation else { return }
                self.applyLocal(hits, append: true)
                self.recompute()
            }
            var ledger = start
            if !sources.isEmpty {
                ledger = await service.harvest(query, sources: sources, ledger: start, maxPages: 1) { [weak self] update in
                    await self?.ingest(update, generation: generation)
                }
            }
            // A newer query (restart) bumps the generation and cancels this task.
            guard !Task.isCancelled, let self, generation == self.generation, self.dateQuery == nil else { return }
            self.finishHarvest(ledger)
            self.isLoadingMore = false
        }
    }

    private func recompute(hydrate: Bool = true) {
        defer { if hydrate { scheduleHydrationIfIdle() } }
        if let dateQuery {
            recomputeDateArchive(dateQuery)
            return
        }
        // Outlets matched "Toate" server-side (often on body text); title/author modes are strict.
        let modeRemote = query.mode == .all ? remote : remote.filter { article in
            var unfiltered = query
            unfiltered.sources = []
            return SearchMatcher.matches(article, query: unfiltered)
        }
        let everything = SearchMatcher.merge(local: local, remote: modeRemote)
        var counts: [NewsSource: Int] = [:]
        for article in everything { counts[article.source, default: 0] += 1 }
        countsBySource = counts
        totalAcrossSources = everything.count
        let filtered = query.sources.isEmpty ? everything : everything.filter { query.sources.contains($0.source) }
        results = SearchMatcher.sorted(filtered, query: query)
    }

    /// Starts hydration for rows that need it unless a batch is already queued for them.
    private func scheduleHydrationIfIdle() {
        guard !query.isEmpty else { return }
        scheduleHydration()
    }

    private func recomputeDateArchive(_ date: DateQuery) {
        let keywordQuery = SearchQuery(text: date.keywords, mode: query.mode, sort: query.sort, sources: [])
        let day = SearchMatcher.merge(local: local, remote: remote).filter { article in
            !date.hasKeywords || SearchMatcher.matches(article, query: keywordQuery)
        }
        // Chip counts: every outlet, independent of the selected chip.
        var counts: [NewsSource: Int] = [:]
        for article in day { counts[article.source, default: 0] += 1 }
        countsBySource = counts
        totalAcrossSources = day.count
        let merged = day.filter { query.sources.isEmpty || query.sources.contains($0.source) }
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
