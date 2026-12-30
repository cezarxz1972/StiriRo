import Foundation
import Observation
import StiriCore

/// All-time search. Local matches from the FTS5 index show at once (feed cache, library, earlier
/// archive hits, cached bodies); after a 400 ms debounce every outlet's archive is read page by
/// page (`ArchiveSearchService`), each outlet with its own count, status and "Reîncearcă".
///
/// "Cercetare profundă" reads further into the archives (more pages, sitemaps of past years). It
/// turns itself on for journalists and past periods and is one click away for any other search.
/// "Încarcă articole mai vechi" goes on from where each outlet stopped.
///
/// A query naming one calendar day ("5 dec 2023", "ieri", optionally with keywords) switches to
/// the date archive: cached articles of that day at once, then every outlet's archive for it.
/// A month or a year ("decembrie 2014", "inundații mai 2012") sets the period; with no other words
/// everything published in it is wanted.
///
/// Cards found by their address alone (month files, saved addresses) carry no real headline yet: what
/// was read of them before comes from SQLite with the results, and `SearchCardHydrationQueue` reads
/// the pages of the first ones and of those scrolled to. Other rows are completed from their own pages
/// (6 at once, 6 s each): exact date (a card that printed none is never shown as "chiar acum"),
/// byline, thumbnail and video, written back to SQLite and to every card. Stories only their page can place (no date in a period, no
/// byline, "Doar video") stay hidden until it is read. Hits whose page never mentions the query are
/// dropped and never stored.
///
/// Every task carries the search it belongs to (`generation`), so nothing of an earlier search
/// lands in a later one. When the app goes idle everything in flight stops, and continues from the
/// same place once a window is visible again.
@Observable
@MainActor
final class SearchModel {
    /// What is in the search field.
    private(set) var text = ""
    /// What it asks for: the words left once a typed period is taken out, and every filter.
    private(set) var query = SearchQuery(text: "")
    private(set) var results: [Article] = []
    /// Counts, span and video share of `results`.
    private(set) var outcome = ArchiveResults()
    /// Archives are being read, at whatever depth.
    private(set) var isSearchingRemote = false
    private(set) var isLoadingMore = false
    private(set) var isResearching = false
    private(set) var canLoadMore = false
    private(set) var remoteFinished = false
    /// Set when the text names one calendar day.
    private(set) var dateQuery: DateQuery?
    /// Per-outlet outcome of the date archive (subtle notes under the controls).
    private(set) var sourceStatuses: [NewsSource: SourceArchiveStatus] = [:]
    /// What each outlet is reading for the day ("pagina 10118").
    private(set) var dayNotes: [NewsSource: String] = [:]
    /// Per-outlet paging state of the search (chips, breakdown and progress line).
    private(set) var sourceProgress: [NewsSource: SourceHarvestStatus] = [:]
    /// Body-only local matches: one highlighted context line per article id.
    private(set) var snippets: [String: IndexedSearchHit.BodySnippet] = [:]
    /// Rows whose page is being read right now (real headline / byline on the way).
    private(set) var hydratingIDs: Set<String> = []
    /// What the user chose for "Cercetare profundă"; nil = automatic.
    private(set) var researchChoice: Bool?

    /// Pages per outlet: a normal search, a deep one, one "Încarcă articole mai vechi".
    private static let quickPages = 3
    private static let deepPages = 12
    private static let olderPages = 3
    /// Date-archive rows shown at once.
    private static let datePageSize = 40
    /// Local index page size (LIMIT/OFFSET in SQLite; never the whole index in memory).
    private static let localPageSize = 200
    /// Rows hydrated as soon as results land; the rest follow as they scroll into view.
    private static let hydrationDepth = 10
    /// Pages read together, at most.
    private static let hydrationBatch = 10
    /// Stories found by a journalist's name (`Article.pendingAuthorVerification`) read together, at most.
    private static let pendingBatch = 3
    /// Pages read per search only to find out whether a hidden story belongs in it, and how many
    /// more each "Încarcă articole mai vechi" allows.
    private static let undecidedBudget = 120
    private static let undecidedStep = 60
    /// The same where pages are rationed (stirileprotv.ro): the rest wait for "Încarcă articole mai vechi".
    private static let rationedBudget = 16
    private static let rationedStep = 8
    /// How often in one search the lists of Știrile ProTV are gone on with by themselves after a pause.
    private static let maxContinuations = 3
    /// A name searched in one month: every story of it is read (about 2 s each, so hours).
    private static let creditBudget = 6000
    private var readsCredits: Bool { query.mode == .author && !query.isBrowsing && query.period.isAboutAMonth }

    /// The period written in the search field, while the query keeps to it.
    @ObservationIgnored private var typedPeriod: ArchiveDateFilter?
    /// Everything found for this search, by id.
    @ObservationIgnored private var pool: [String: Article] = [:]
    @ObservationIgnored private var localIDs: Set<String> = []
    @ObservationIgnored private var localOffset = 0
    @ObservationIgnored private var localHasMore = false
    @ObservationIgnored private var visibleLimit = SearchModel.datePageSize
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var ledger = ArchiveHarvestLedger()

    /// Local lookup, debounce, and the date archive.
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var runs: [Int: Run] = [:]
    @ObservationIgnored private var lastRunID = 0
    /// Cancelled runs that still have to hand back how far they got.
    @ObservationIgnored private var stopping: [Task<Void, Never>] = []
    /// Outlets this search already read in depth.
    @ObservationIgnored private var researched: Set<NewsSource> = []
    @ObservationIgnored private var dayRetries: [NewsSource: Task<Void, Never>] = [:]
    @ObservationIgnored private var recomputeTask: Task<Void, Never>?
    @ObservationIgnored private var recomputeCount = 0
    @ObservationIgnored private var hydrationTask: Task<Void, Never>?
    /// Rows already sent to the hydrator, read but not yet shown as such, and just scrolled to.
    @ObservationIgnored private var queuedIDs: Set<String> = []
    @ObservationIgnored private var readIDs: Set<String> = []
    @ObservationIgnored private var appeared: [Article] = []
    @ObservationIgnored private var undecidedLeft = SearchModel.undecidedBudget
    @ObservationIgnored private var rationedLeft = SearchModel.rationedBudget
    /// Goes on with the lists of Știrile ProTV once their pause is over.
    @ObservationIgnored private var continuation: Task<Void, Never>?
    @ObservationIgnored private var continuations = 0
    /// Hits whose page proved they do not mention the query, and those it confirmed.
    @ObservationIgnored private var evictedIDs: Set<String> = []
    @ObservationIgnored private var confirmedIDs: Set<String> = []
    /// Reads the cards that have no real headline (or nothing but one).
    @ObservationIgnored private let cards = SearchCardHydrationQueue()
    /// How far each of them is, for its row alone.
    @ObservationIgnored let cardStates = KeyedFacts<SearchCardHydrationQueue.State>()
    /// Found by the words of their address, which the real headline need not repeat.
    @ObservationIgnored private var addressIDs: Set<String> = []
    /// The date each card was listed by before its page was read: it keeps its place.
    @ObservationIgnored private var places: [String: Date] = [:]
    /// Rows of a site that allows only so many pages, read when it has room again.
    @ObservationIgnored private let postponed = PostponedPages()
    @ObservationIgnored private let reading = LongReading("Căutare în arhive")
    /// No window can be seen: the pages behind the rows wait.
    @ObservationIgnored private var isHidden = false
    /// Another page of the app is open instead of the results.
    @ObservationIgnored private var isElsewhere = false
    /// The Mac sleeps: nothing starts, and what was running waits here.
    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored private var pausedRuns: [Run] = []
    @ObservationIgnored private var mustStartAgain = false

    private enum Purpose { case search, research, older }

    private struct Run {
        var sources: [NewsSource]
        var pages: Int
        var isDeep: Bool
        var purpose: Purpose
        var task: Task<Void, Never>?
    }

    /// Dates (nil = the page prints none) and bylines found while hydrating, for every card.
    @ObservationIgnored var onDatesFound: (([String: VerifiedDate?]) -> Void)?
    @ObservationIgnored var onAuthorsFound: (([String: String]) -> Void)?
    /// In-memory articles to search when no database is available.
    @ObservationIgnored var fallbackArticles: () -> [Article] = { [] }
    /// Returns once the page is not being scrolled (changes to the list wait for it).
    @ObservationIgnored var waitForRest: () async -> Void = {}

    private let store: ArticleStore?
    private let service: ArchiveSearchService
    private let dateService: DateArchiveService
    private let hydrator: ArticleHydrator
    private let names: NameIndex?
    private let titles: TitleArchive?

    init(store: ArticleStore?, names: NameIndex? = nil, titles: TitleArchive? = nil, service: ArchiveSearchService, dateService: DateArchiveService,
         hydrator: ArticleHydrator) {
        self.store = store
        self.names = names
        self.titles = titles
        self.service = service
        self.dateService = dateService
        self.hydrator = hydrator
        cards.onChange = { [weak self] id, state in self?.cardStates.set(state, for: id) }
        cards.read = { [weak self] article, isAsked in await self?.readCard(article, isAsked: isAsked) ?? .cancelled }
    }

    var isActive: Bool { !query.isEmpty }
    var totalAcrossSources: Int { outcome.totalAcrossSources }
    var countsBySource: [NewsSource: Int] { outcome.counts }
    /// Hidden stories whose own page is still being read ("se verifică").
    var undecidedCount: Int {
        guard undecidedLeft > 0 || !hydratingIDs.isEmpty else { return 0 }
        return outcome.undecided.count { !readIDs.contains($0.id) && (rationedLeft > 0 || hydratingIDs.contains($0.id) || !PacedFetcher.isSlow($0.url)) }
    }

    /// "Cercetare profundă": what the user chose, else on for journalists and past periods.
    var isResearchOn: Bool { targets.contains(where: researches) }

    /// Whether this outlet is read in depth.
    private func researches(_ source: NewsSource) -> Bool { researchChoice ?? (query.mode == .author || query.period.isPast()) }

    /// Until when stirileprotv.ro holds its lists back: what is shown of it comes from this Mac, the
    /// month files and saved copies. nil when its lists are read as usual.
    var livePagesPausedUntil: Date? {
        guard dateQuery == nil, targets.contains(.protv), let status = sourceProgress[.protv], status.state != .loading else { return nil }
        return status.limitedUntil
    }

    /// A reporter's stories were looked for in years from which Știrile ProTV signed none.
    var isBeforeBylines: Bool { query.mode == .author && query.activeSources.contains(.protv) && ProTVArchiveService.isUnsigned(query.period) }

    /// "Cercetare profundă Știrile ProTV · pagina 4 · 64 știri (28 video)"
    var progressLine: String {
        if query.mode == .author, !query.isBrowsing {
            return ArchiveProgress.author(query.trimmed, period: query.period, statuses: sourceProgress, order: targets, isVerifying: undecidedCount > 0, found: outcome.articles.count)
        }
        return ArchiveProgress.line(sourceProgress, order: targets + NewsSource.allCases.filter { !targets.contains($0) }, isDeep: isResearching, results: outcome)
    }

    /// "Arhivă Știrile ProTV · 14 mai 2012 · pagina 10118 · 18 articole găsite", while a day is read.
    var dayLine: String? {
        guard let day = dateQuery?.day,
              let source = ArchiveProgress.slowest(sourceStatuses.filter { targets.contains($0.key) }, notes: dayNotes) else { return nil }
        return ArchiveProgress.line(source, on: day, note: dayNotes[source], found: countsBySource[source] ?? 0)
    }

    /// An empty year on a reporter's own page, said as it is: "… trece direct de la 1 mar 2021 la 9 mar 2023."
    var authorGap: String? {
        guard query.mode == .author, dateQuery == nil else { return nil }
        return ArchiveProgress.gapText(targets.flatMap { source in (sourceProgress[source]?.gaps ?? []).map { (source, $0) } })
    }

    // MARK: Input

    func update(text: String) {
        guard text != self.text else { return }
        self.text = text
        read()
        // A cleared search starts over with every filter open.
        if query.isEmpty { resetFilters() }
        restart()
    }

    /// Takes a period out of the typed text ("mai 2012"); the rest are the words searched for.
    private func read() {
        if let typed = PeriodQueryParser.parse(text) {
            query.text = typed.keywords
            query.period = typed.period
            query.isBrowsing = typed.keywords.isEmpty
            // Without words nothing is more relevant than the rest.
            if query.isBrowsing, query.sort == .relevance { query.sort = .newest }
            typedPeriod = typed.period
        } else {
            query.text = text
            query.isBrowsing = false
            if let typedPeriod, query.period == typedPeriod { query.period = .allTime }
            typedPeriod = nil
        }
    }

    /// The words searched for, or the period when it stands alone.
    var title: String { query.isBrowsing ? query.period.title : query.trimmed }

    /// Everything a journalist signed, at any time: "Autori" + "Oricând" + "Cercetare profundă".
    func showAuthor(_ name: String) {
        resetFilters()
        text = name
        query.text = name
        query.mode = .author
        query.sort = .newest
        restart()
    }

    private func resetFilters() {
        query = SearchQuery(text: query.text)
        typedPeriod = nil
        researchChoice = nil
    }

    func setMode(_ mode: SearchQuery.MatchMode) {
        guard mode != query.mode else { return }
        query.mode = mode
        // A date archive is already loaded: the mode only changes how keywords match.
        if dateQuery != nil { recompute(now: true) } else { restart() }
    }

    func setSort(_ sort: SearchQuery.Sort) {
        guard sort != query.sort else { return }
        query.sort = sort
        places = [:]
        recompute(now: true)
    }

    func setPeriod(_ period: ArchiveDateFilter) {
        guard period != query.period else { return }
        query.period = period
        // "decembrie 2014" with another period chosen means everything of that one; at any time, the
        // words themselves are all there is to look for.
        if query.isBrowsing, period == .allTime {
            query.isBrowsing = false
            query.text = text
        }
        // A typed day is a period of its own.
        if dateQuery == nil { restart() }
    }

    /// "Doar video": what is already found is filtered, and stories not judged yet are read.
    func setVideoOnly(_ isOn: Bool) {
        guard isOn != query.videoOnly else { return }
        query.videoOnly = isOn
        recompute(now: true)
        guard dateQuery == nil, let store else { return }
        // The local index is asked again: its next matches are others under the new filter.
        localOffset = 0
        let query = everyOutlet, generation = generation
        Task { [weak self] in
            let hits = await store.searchIndex(query, limit: Self.localPageSize)
            guard let self, generation == self.generation, query.videoOnly == self.query.videoOnly else { return }
            self.add(hits)
            self.recompute(now: true)
        }
    }

    /// nil selects "Toate sursele".
    func selectSource(_ source: NewsSource?) {
        let sources: Set<NewsSource> = source.map { [$0] } ?? []
        guard sources != query.sources else { return }
        query.sources = sources
        // Parts of the Știrile ProTV site go with the outlet, which was asked only for them.
        if source != .protv, !query.subsites.isEmpty {
            query.subsites = []
            if dateQuery == nil { return restart() }
        }
        visibleLimit = Self.datePageSize
        recompute(now: true)
        // Every outlet was searched already; the ones in front are also read in depth.
        continueResearch()
        updateActivity()
    }

    /// Parts of the Știrile ProTV site (none = all of it). The archives of a chosen part are read on
    /// their own; a day is already here whole.
    func setSubsites(_ ids: Set<String>) {
        guard ids != query.subsites else { return }
        query.subsites = ids
        if !ids.isEmpty { query.sources = [.protv] }
        visibleLimit = Self.datePageSize
        if dateQuery != nil { recompute(now: true) } else { restart() }
    }

    /// Search text for the same keywords `offset` days away, or nil past today.
    func shiftedDayText(by offset: Int) -> String? {
        guard let dateQuery else { return nil }
        let target = dateQuery.day.adding(days: offset)
        guard target <= CalendarDay(containing: .now) else { return nil }
        return dateQuery.text(for: target)
    }

    // MARK: Starting over

    private var everyOutlet: SearchQuery {
        var query = query
        query.sources = []
        return query
    }

    /// The outlets research and "mai vechi" read: the selected ones, or all.
    private var targets: [NewsSource] { query.activeSources }

    private func restart() {
        generation += 1
        task?.cancel()
        task = nil
        isStarting = false
        for run in runs.values { run.task?.cancel() }
        runs = [:]
        stopping = []
        pausedRuns = []
        mustStartAgain = false
        researched = []
        for task in dayRetries.values { task.cancel() }
        dayRetries = [:]
        recomputeTask?.cancel()
        recomputeTask = nil
        recomputeCount += 1
        hydrationTask?.cancel()
        hydrationTask = nil
        postponed.clear()
        cards.begin()
        addressIDs = []
        places = [:]
        continuation?.cancel()
        continuation = nil
        continuations = 0
        queuedIDs = []
        readIDs = []
        appeared = []
        undecidedLeft = readsCredits ? Self.creditBudget : Self.undecidedBudget
        rationedLeft = readsCredits ? Self.creditBudget : Self.rationedBudget
        evictedIDs = []
        confirmedIDs = []
        pool = [:]
        localIDs = []
        localOffset = 0
        localHasMore = false
        visibleLimit = Self.datePageSize
        ledger = ArchiveHarvestLedger(sources: NewsSource.allCases)
        hydratingIDs = []
        snippets = [:]
        sourceStatuses = [:]
        dayNotes = [:]
        remoteFinished = false
        dateQuery = query.isEmpty || typedPeriod != nil ? nil : DateQueryParser.parse(query.text)
        sourceProgress = query.isEmpty || dateQuery != nil ? [:] : ledger.statuses
        if query.isEmpty {
            results = []
            outcome = ArchiveResults()
        } else if let date = dateQuery {
            results = []
            outcome = ArchiveResults()
            // Newest first by default for a day; relevance only means something with keywords.
            if !date.hasKeywords && query.sort == .relevance { query.sort = .newest }
            startDay(date)
        } else {
            startSearch()
        }
        updateActivity()
    }

    private func startSearch() {
        guard !isSuspended else {
            mustStartAgain = true
            return
        }
        isStarting = true
        let query = everyOutlet, generation = generation
        task = Task { [weak self, store, names, titles] in
            // 1. Local index after a tiny debounce: the store is an actor, so without it fast
            // typing would queue one query per keystroke behind each other.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            if let store {
                let hits = await store.searchIndex(query, limit: Self.localPageSize)
                guard let self, !Task.isCancelled, generation == self.generation else { return }
                self.add(hits)
            } else if let self {
                for article in self.fallbackArticles() where SearchMatcher.matches(article, query: query) {
                    self.pool[article.id] = article
                    self.localIDs.insert(article.id)
                }
            }
            // Headlines of all years, gathered beforehand. They never carry the reporter's name.
            if let titles, query.mode != .author {
                let found = await self?.enriched(await titles.search(query)) ?? []
                guard let self, !Task.isCancelled, generation == self.generation else { return }
                for article in found {
                    self.merge(article)
                    self.localIDs.insert(article.id)
                }
            }
            // The name index knows who each indexed story talks about.
            if let names, query.mode != .title {
                let found = query.isBrowsing ? [] : await self?.enriched(await names.search(query.trimmed)) ?? []
                guard let self, !Task.isCancelled, generation == self.generation else { return }
                for article in found {
                    self.merge(article)
                    self.localIDs.insert(article.id)
                }
            }
            self?.recompute(now: true)

            // 2. The outlets' archives, 400 ms from the keystroke in all.
            try? await Task.sleep(for: .milliseconds(280))
            guard let self, !Task.isCancelled, generation == self.generation else { return }
            self.isStarting = false
            self.task = nil
            // One part of one site is asked of that site alone.
            let asked = query.subsites.isEmpty ? NewsSource.allCases : self.targets
            // What is read in depth starts first; `run` leaves it out of the quick reading.
            self.continueResearch()
            self.run(asked, pages: Self.quickPages, isDeep: false, purpose: .search)
        }
    }

    private func add(_ hits: [IndexedSearchHit]) {
        for hit in hits {
            merge(hit.article)
            localIDs.insert(hit.article.id)
            if let snippet = hit.bodySnippet { snippets[hit.article.id] = snippet }
        }
        localOffset += hits.count
        localHasMore = hits.count >= Self.localPageSize
    }

    /// Cards found by their address alone take what was read of them before, so they are complete the
    /// moment they are shown and their pages are not read again.
    private func enriched(_ articles: [Article]) async -> [Article] {
        guard let store else { return articles }
        let bare = articles.filter { $0.isPlaceholderTitle || $0.summary.isEmpty || $0.imageURL == nil }
        guard !bare.isEmpty else { return articles }
        let known = Dictionary(await store.enriching(bare).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return articles.map { known[$0.id] ?? $0 }
    }

    private func merge(_ article: Article) {
        pool[article.id] = pool[article.id].map { $0.merged(with: article) } ?? article
    }

    // MARK: Reading the archives

    /// Reads up to `pages` more pages of each outlet from where it stopped.
    private func run(_ wanted: [NewsSource], pages: Int, isDeep: Bool, purpose: Purpose) {
        guard dateQuery == nil, !query.isEmpty else { return }
        let busy = Set(runs.values.flatMap(\.sources))
        let sources = wanted.filter { !busy.contains($0) && ledger.status($0).canContinue }
        guard !sources.isEmpty else {
            updateActivity()
            return
        }
        guard !isSuspended else {
            pausedRuns.append(Run(sources: sources, pages: pages, isDeep: isDeep, purpose: purpose))
            return
        }
        if purpose == .research { researched.formUnion(sources) }
        if sources.contains(.protv) {
            continuation?.cancel()
            continuation = nil
        }
        // A whole month takes one step per section before the other routes get theirs.
        let pages = readsCredits ? max(pages, 12) : pages
        for source in sources {
            ledger.resetFailure(source)
            sourceProgress[source]?.state = .loading
        }
        lastRunID += 1
        let id = lastRunID, generation = generation, query = everyOutlet, earlier = stopping
        stopping = []
        var run = Run(sources: sources, pages: pages, isDeep: isDeep, purpose: purpose)
        run.task = Task { [weak self, service, store] in
            // A run that was stopped on these outlets first hands back how far it got.
            for task in earlier { await task.value }
            guard let start = self?.ledger, !Task.isCancelled, generation == self?.generation else { return }
            // Observator's author pages can only be reached from a story they signed.
            var hints = ArchiveHints()
            if query.mode == .author, let store {
                var signed = query
                signed.sources = [.observator]
                signed.period = .allTime
                signed.videoOnly = false
                signed.sort = .newest
                let stories = await store.searchIndex(signed, limit: 3).map(\.article.url)
                if !stories.isEmpty { hints.signedStories[.observator] = stories }
            }
            let result = await service.harvest(query, sources: sources, ledger: start, maxPages: pages, deep: isDeep, hints: hints) { [weak self] update in
                await self?.ingest(update, generation: generation)
            }
            self?.finish(id, result, sources: sources, generation: generation)
        }
        runs[id] = run
        updateActivity()
    }

    /// One outlet's page landed: merged, indexed locally (metadata only), its chip updated.
    private func ingest(_ update: ArchiveHarvestUpdate, generation: Int) async {
        guard generation == self.generation, runs.values.contains(where: { $0.sources.contains(update.source) }) else { return }
        sourceProgress[update.source] = update.status
        guard !update.articles.isEmpty else { return }
        let found = await enriched(update.articles)
        guard generation == self.generation else { return }
        let fresh = found.filter { !evictedIDs.contains($0.id) }
        guard !fresh.isEmpty else { return }
        fresh.forEach(merge)
        recompute()
        // Hits that name the query in their own headline / summary / byline are indexed at once;
        // the rest only once their page confirms them (never a sidebar story under this query).
        let words = query.wordsOnly
        let matching = fresh.filter { SearchMatcher.matchesWords($0, query: words) }
        confirmedIDs.formUnion(matching.map(\.id))
        if let store, !matching.isEmpty { Task { await store.storeArchive(matching) } }
    }

    private func finish(_ id: Int, _ result: ArchiveHarvestLedger, sources: [NewsSource], generation: Int) {
        guard generation == self.generation else { return }
        for source in sources {
            ledger.adopt(result, for: source)
            sourceProgress[source] = ledger.status(source)
        }
        // A stopped run only leaves its place in the archives behind.
        guard runs.removeValue(forKey: id) != nil else {
            updateActivity()
            return
        }
        continueResearch()
        continueAfterPause()
        recompute()
        updateActivity()
    }

    /// The site's lists rest for a moment: they are gone on with once, when that is over. A single
    /// task that sleeps until then, and none while no window can be seen.
    private func continueAfterPause() {
        guard continuation == nil, continuations < Self.maxContinuations, !isHidden, !isSuspended,
              !runs.values.contains(where: { $0.sources.contains(.protv) }), let until = livePagesPausedUntil else { return }
        let generation = generation
        continuation = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, until.timeIntervalSinceNow + 1)), tolerance: .seconds(2))
            guard !Task.isCancelled, let self, generation == self.generation else { return }
            self.continuation = nil
            self.continuations += 1
            self.readAgain(.protv)
        }
    }

    /// "Reîncearcă live": the person asks for the site's lists now, whatever pause they are in.
    func retryLive() {
        continuation?.cancel()
        continuation = nil
        continuations = 0
        let generation = generation
        Task { [weak self] in
            await SiteGate.shared.resetArchiveCooldowns()
            guard let self, generation == self.generation else { return }
            self.readAgain(.protv)
        }
    }

    /// Reads in depth every wanted outlet that was not yet.
    private func continueResearch() {
        guard isResearchOn, !isStarting, dateQuery == nil else { return }
        run(targets.filter { !researched.contains($0) && researches($0) }, pages: Self.deepPages, isDeep: true, purpose: .research)
    }

    private func stopRuns(where matches: (Run) -> Bool = { _ in true }) {
        for (id, run) in runs where matches(run) {
            run.task?.cancel()
            if let task = run.task { stopping.append(task) }
            runs[id] = nil
            for source in run.sources {
                guard var status = sourceProgress[source], status.state == .loading else { continue }
                status.state = status.pagesFetched > 0 ? .hasMore : .idle
                sourceProgress[source] = status
            }
        }
    }

    /// The "Cercetare profundă" switch.
    func setResearch(_ isOn: Bool) {
        guard isOn != isResearchOn else { return }
        researchChoice = isOn
        if isOn {
            researched = []
            continueResearch()
        } else {
            stopRuns { $0.isDeep }
        }
        updateActivity()
    }

    /// "Oprește" on the progress line. What was found stays, and every outlet can go on later.
    func stopReading() {
        task?.cancel()
        task = nil
        isStarting = false
        stopRuns()
        if isResearchOn { researchChoice = false }
        for task in dayRetries.values { task.cancel() }
        dayRetries = [:]
        continuation?.cancel()
        continuation = nil
        continuations = Self.maxContinuations
        mustRetryFailed = false
        for source in NewsSource.allCases where sourceStatuses[source] == .loading {
            stoppedDays.insert(source)
            let found = countsBySource[source] ?? 0
            sourceStatuses[source] = found > 0 ? .partial(found) : nil
        }
        dayNotes = [:]
        updateActivity()
    }

    /// "Reîncearcă" on one outlet: the page that failed, then onwards.
    func retry(_ source: NewsSource) {
        if dateQuery != nil {
            retryDay(source, isAsked: true)
        } else if source == .protv {
            retryLive()
        } else {
            readAgain(source)
        }
    }

    /// One outlet from where it stopped, at the depth of this search.
    private func readAgain(_ source: NewsSource) {
        let isDeep = researches(source)
        run([source], pages: isDeep ? Self.deepPages : Self.quickPages, isDeep: isDeep, purpose: isDeep ? .research : .search)
    }

    /// "Încarcă articole mai vechi": the next local matches plus the next pages of every wanted
    /// outlet, from exactly where each one stopped.
    func loadMore() {
        guard canLoadMore, !isLoadingMore else { return }
        guard dateQuery == nil else {
            visibleLimit += Self.datePageSize
            recompute(now: true)
            return
        }
        undecidedLeft += readsCredits ? Self.creditBudget : Self.undecidedStep
        rationedLeft += readsCredits ? Self.creditBudget : Self.rationedStep
        if localHasMore, let store {
            localHasMore = false
            let query = everyOutlet, generation = generation, offset = localOffset
            Task { [weak self] in
                let hits = await store.searchIndex(query, limit: Self.localPageSize, offset: offset)
                guard let self, generation == self.generation, query.videoOnly == self.query.videoOnly else { return }
                self.add(hits)
                self.recompute(now: true)
            }
        }
        ledger.goFurther(targets)
        run(targets, pages: Self.olderPages, isDeep: true, purpose: .older)
        hydrate()
    }

    private func updateActivity() {
        let isDayLoading = dateQuery != nil && task != nil
        isSearchingRemote = isStarting || !runs.isEmpty || isDayLoading
        reading.isOn = isSearchingRemote || (readsCredits && hydrationTask != nil)
        isResearching = runs.values.contains { $0.isDeep }
        isLoadingMore = runs.values.contains { $0.purpose == .older }
        guard dateQuery == nil else {
            remoteFinished = !isSearchingRemote
            return
        }
        remoteFinished = !query.isEmpty && !isSearchingRemote
        canLoadMore = !query.isEmpty && (localHasMore || targets.contains { ledger.status($0).state == .hasMore }
            || outcome.undecided.contains { !readIDs.contains($0.id) })
    }

    // MARK: Date archive

    /// The day's cached articles at once, then every outlet's archive for that day, streamed outlet
    /// by outlet. Everything found is indexed locally.
    private func startDay(_ date: DateQuery) {
        guard !isSuspended else {
            mustStartAgain = true
            return
        }
        for source in NewsSource.allCases { sourceStatuses[source] = .loading }
        stoppedDays = []
        mustRetryFailed = false
        let generation = generation
        task = Task { [weak self, store, dateService] in
            let known: [Article]
            if let store {
                known = await store.articles(on: date.day)
            } else {
                known = DateArchiveProvider.filter(self?.fallbackArticles() ?? [], to: date.day)
            }
            guard !Task.isCancelled, generation == self?.generation else { return }
            for article in known { self?.merge(article) }
            self?.recompute(now: true)

            // Short debounce so stepping or typing through dates does not fire every request.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let result = await dateService.articles(on: date.day) { [weak self] update in
                // What a stopped outlet still says ("nu a răspuns") is not news.
                guard !Task.isCancelled else { return }
                await self?.ingestDay(update, generation: generation)
            }
            guard let self, !Task.isCancelled, generation == self.generation else { return }
            let found = await self.enriched(result.articles)
            guard !Task.isCancelled, generation == self.generation else { return }
            for id in result.dropped { self.pool[id] = nil }
            found.forEach(self.merge)
            self.sourceStatuses = result.statuses
            self.dayNotes = [:]
            self.task = nil
            self.updateActivity()
            self.recompute(now: true)
            if self.mustRetryFailed { self.connectionReturned() }
            await store?.storeDayArchive(result.articles)
        }
    }

    /// One outlet's batch or final status landed.
    private func ingestDay(_ update: DateArchiveUpdate, generation: Int) async {
        guard generation == self.generation, dateQuery != nil else { return }
        sourceStatuses[update.source] = update.status
        dayNotes[update.source] = update.status == .loading ? update.note : nil
        guard !update.articles.isEmpty || !update.dropped.isEmpty else { return }
        let found = await enriched(update.articles)
        guard generation == self.generation else { return }
        for id in update.dropped { pool[id] = nil }
        found.forEach(merge)
        recompute()
    }

    /// - Parameter isAsked: the person pressed "Reîncearcă", so a pause of the site is no reason to wait.
    private func retryDay(_ source: NewsSource, isAsked: Bool = false) {
        guard let date = dateQuery else { return }
        let generation = generation
        sourceStatuses[source] = .loading
        stoppedDays.remove(source)
        dayRetries[source]?.cancel()
        dayRetries[source] = Task { [weak self, store, dateService, hydrator] in
            await hydrator.reset()
            if isAsked, source == .protv { await SiteGate.shared.resetArchiveCooldowns() }
            let result = await dateService.articles(on: date.day, sources: [source], isFresh: true) { [weak self] update in
                // What a stopped outlet still says ("nu a răspuns") is not news.
                guard !Task.isCancelled else { return }
                await self?.ingestDay(update, generation: generation)
            }
            guard let self, !Task.isCancelled, generation == self.generation else { return }
            if let status = result.statuses[source] { self.sourceStatuses[source] = status }
            self.dayNotes[source] = nil
            self.dayRetries[source] = nil
            await store?.storeDayArchive(result.articles)
        }
    }

    // MARK: Hidden and asleep

    /// No window can be seen. The archives asked for are read on to their end, which is never more
    /// than a set number of pages: a search left running is there when the person comes back. Only
    /// the pages that complete rows nobody sees wait (reading a journalist's month is itself the
    /// search, so it goes on).
    func windowsHidden() {
        isHidden = true
        continuation?.cancel()
        continuation = nil
        paceCards()
        guard !readsCredits else { return }
        stopHydration()
    }

    func windowsShown() {
        guard isHidden else { return }
        isHidden = false
        paceCards()
        continueAfterPause()
        hydrate()
    }

    private func stopHydration() {
        hydrationTask?.cancel()
        hydrationTask = nil
        postponed.pause()
        appeared = []
        // Unfinished rows become eligible again.
        queuedIDs.subtract(hydratingIDs.subtracting(readIDs))
        if !hydratingIDs.isEmpty { hydratingIDs = [] }
        updateActivity()
    }

    /// The Mac goes to sleep: every request in flight stops at once. What is shown stays, and each
    /// outlet remembers where it was.
    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        if isStarting || (dateQuery != nil && task != nil) || !dayRetries.isEmpty { mustStartAgain = true }
        task?.cancel()
        task = nil
        isStarting = false
        for task in dayRetries.values { task.cancel() }
        dayRetries = [:]
        continuation?.cancel()
        continuation = nil
        pausedRuns += runs.values.map { Run(sources: $0.sources, pages: $0.pages, isDeep: $0.isDeep, purpose: $0.purpose) }
        stopRuns()
        stopHydration()
        paceCards()
    }

    /// Awake again: every outlet goes on from where it was.
    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        paceCards()
        guard !query.isEmpty else { return }
        let paused = pausedRuns
        pausedRuns = []
        if mustStartAgain {
            mustStartAgain = false
            if let dateQuery { startDay(dateQuery) } else { startSearch() }
        } else {
            for run in paused { self.run(run.sources, pages: run.pages, isDeep: run.isDeep, purpose: run.purpose) }
        }
        continueAfterPause()
        updateActivity()
        hydrate()
    }

    /// The connection came back while the day was still loading.
    @ObservationIgnored private var mustRetryFailed = false
    /// Outlets the person stopped while a day was read: only "Reîncearcă" asks them again.
    @ObservationIgnored private var stoppedDays: Set<NewsSource> = []

    /// Online again: the outlets that did not answer are asked once more, each from where it was.
    func connectionReturned() {
        guard !isSuspended, !query.isEmpty else { return }
        cards.retryFailed(results)
        guard dateQuery != nil else {
            for source in targets where ledger.status(source).state.isFailed { readAgain(source) }
            return
        }
        guard task == nil else {
            mustRetryFailed = true
            return
        }
        for (source, status) in sourceStatuses where status.isFailure && !stoppedDays.contains(source) { retryDay(source) }
    }

    // MARK: Hydration (real headlines, dates, bylines and videos)

    /// Whether a shown row still needs its page read: a missing fact, or an outlet's hit whose
    /// relevance is not confirmed yet.
    private func needsPage(_ article: Article) -> Bool {
        guard !queuedIDs.contains(article.id) else { return false }
        // Where pages are rationed, a row is read only for what it cannot be shown or placed
        // without, and the site's own lists need no second look at whether they answer the words.
        let isRationed = PacedFetcher.isSlow(article.url), isByAuthor = query.mode == .author
        if isByAuthor ? ArticleHydrator.needsHydration(article, authors: true) : ArticleHydrator.listNeedsPage(article) { return true }
        if isRationed, !isByAuthor { return false }
        return dateQuery == nil && !localIDs.contains(article.id) && !confirmedIDs.contains(article.id)
            && !SearchMatcher.matchesWords(article, query: query.wordsOnly)
    }

    /// A card without a real headline, or with nothing but one: not a row to complete in passing, it
    /// has to be read before it says anything.
    private func isBareCard(_ article: Article) -> Bool {
        article.isPlaceholderTitle || (article.imageURL == nil && article.summary.isEmpty && article.author == nil && !readIDs.contains(article.id))
    }

    /// What a row shows of that; nil for one that is complete.
    func cardState(_ article: Article) -> SearchCardHydrationQueue.State? {
        cardStates[article.id] ?? (article.isPlaceholderTitle ? .waiting : nil)
    }

    /// The page of this story is read here, or was: no other service needs to ask for it.
    func completes(_ article: Article) -> Bool {
        isActive && (hydratingIDs.contains(article.id) || cards.takesCare(of: article.id) || (pool[article.id].map(isBareCard) ?? false))
    }

    /// "Reîncearcă" on one card.
    func retryCard(_ article: Article) {
        cards.retry(pool[article.id] ?? article)
    }

    /// The page of one card: real headline, author, summary, exact time, picture and video, stored
    /// together and shown in the same place.
    private func readCard(_ article: Article, isAsked: Bool) async -> SearchCardHydrationQueue.Outcome {
        let generation = generation, relevance = dateQuery == nil ? query.wordsOnly : nil
        // Its address has the words: that is how it was found, and its headline may say them otherwise.
        var words = query.wordsOnly
        if let dateQuery { words.text = dateQuery.keywords }
        if article.isPlaceholderTitle, SearchMatcher.matchesWords(article, query: words) { addressIDs.insert(article.id) }
        switch await hydrator.card(article, relevance: relevance, isAsked: isAsked) {
        case .read(let result):
            if result.mentionsQuery == false, evict(article.id, generation: generation) { return .done }
            let stored = await store?.storeHydrated([result.article], pageAuthors: [result.article.id: result.pageAuthor]) ?? [:]
            guard generation == self.generation else { return .cancelled }
            applyHydrated(result.article, authors: stored, generation: generation)
            return .done
        case .paused(let until): return .paused(until: until)
        case .failed(let isGone): return .failed(isGone: isGone)
        case .cancelled: return .cancelled
        }
    }

    func rowDisappeared(_ article: Article) { cards.disappeared(article.id) }

    /// The results are on screen, or gave way to another page: cards are read only for who sees them.
    func pageShown(_ isShown: Bool) {
        isElsewhere = !isShown
        paceCards()
    }

    private func paceCards() {
        if isHidden || isSuspended || isElsewhere { cards.pause() } else { cards.resume() }
    }

    /// A row scrolled into view: hydrate it too, so every displayed row gets its exact date and
    /// byline before it is clicked.
    func rowAppeared(_ article: Article) {
        guard !isBareCard(article) else { return cards.appeared(article) }
        guard mayHydrate, needsPage(article) else { return }
        appeared.append(article)
        hydrate()
    }

    /// Rows just scrolled to, then the first rows, then hidden stories only their page can place.
    private func nextHydrationBatch() -> [Article] {
        var batch: [Article] = [], ids = Set<String>(), pending = 0
        for article in appeared + results.prefix(Self.hydrationDepth) where batch.count < Self.hydrationBatch {
            if !isBareCard(article), needsPage(article), ids.insert(article.id).inserted { batch.append(article) }
        }
        // The rest of them come next.
        appeared.removeAll { ids.contains($0.id) || !needsPage($0) }
        for article in outcome.undecided where batch.count < Self.hydrationBatch && undecidedLeft > 0 {
            guard !queuedIDs.contains(article.id), !ids.contains(article.id) else { continue }
            let isRationed = PacedFetcher.isSlow(article.url)
            if isRationed, rationedLeft <= 0 { continue }
            // Stories that merely have the name in them are checked a few at a time, behind the rows on screen.
            let isPending = article.pendingAuthorVerification == true
            if isPending, pending >= Self.pendingBatch { continue }
            if isPending { pending += 1 }
            ids.insert(article.id)
            batch.append(article)
            undecidedLeft -= 1
            if isRationed { rationedLeft -= 1 }
        }
        queuedIDs.formUnion(ids)
        return batch
    }

    private var mayHydrate: Bool { !isSuspended && (!isHidden || readsCredits) }

    private func hydrate() {
        guard mayHydrate, !query.isEmpty else { return }
        cards.offer(results.prefix(SearchCardHydrationQueue.firstBatch).filter(isBareCard))
        let generation = generation
        postponed.start { [weak self] article in
            _ = await self?.read([article], isPatient: true, generation: generation)
        }
        guard hydrationTask == nil else { return }
        hydrationTask = Task { [weak self] in
            // Rows that scroll by together are read together.
            try? await Task.sleep(for: .milliseconds(200))
            while !Task.isCancelled, let self, generation == self.generation {
                await self.skipRead(generation: generation)
                let batch = self.nextHydrationBatch()
                guard !batch.isEmpty else {
                    self.hydrationTask = nil
                    // Stories whose page was not read yet wait for "Încarcă articole mai vechi".
                    self.updateActivity()
                    return
                }
                self.hydratingIDs.formUnion(batch.map(\.id))
                let unread = await self.read(batch, isPatient: self.readsCredits, generation: generation)
                guard !Task.isCancelled, generation == self.generation else { return }
                self.readIDs.formUnion(Set(batch.map(\.id)).subtracting(unread.postponed))
                self.hydratingIDs.subtract(unread.postponed)
                // No room for more pages of that site now: shown rows follow when there is, hidden
                // ones wait for "Încarcă articole mai vechi".
                let hidden = unread.postponed.intersection(self.outcome.undecided.map(\.id))
                self.queuedIDs.subtract(hidden)
                self.postponed.add(batch.filter { unread.postponed.contains($0.id) && !hidden.contains($0.id) })
                self.recompute()
                // Nothing loads any more (offline, or the site wants a pause): no point in going on.
                if unread.all.count == batch.count { self.undecidedLeft = 0 }
                if !hidden.isEmpty { self.rationedLeft = 0 }
            }
        }
    }

    /// Reads the pages of a few rows and applies what they say.
    private func read(_ batch: [Article], isPatient: Bool, generation: Int) async -> UnreadPages {
        // Keyword searches check each hit against the query once its page is read.
        let relevance = dateQuery == nil ? query.wordsOnly : nil, store = store
        return await hydrator.hydrate(batch, authors: true, images: query.videoOnly || query.period != .allTime,
                                      relevance: relevance, isPatient: isPatient) { [weak self] result in
            if result.mentionsQuery == false, await self?.evict(result.article.id, generation: generation) == true { return }
            // Date, byline, headline, thumbnail and video persisted together.
            let stored = await store?.storeHydrated([result.article], pageAuthors: [result.article.id: result.pageAuthor]) ?? [:]
            await self?.applyHydrated(result.article, authors: stored, generation: generation)
        }
    }

    /// Reading a month takes hours: pages read in an earlier search are not read again. The name
    /// found on them was kept.
    private func skipRead(generation: Int) async {
        guard readsCredits, let store else { return }
        let waiting = outcome.undecided.map(\.id).filter { !queuedIDs.contains($0) }
        let known = await store.authorLookup(ids: waiting)
        guard generation == self.generation, !known.isEmpty else { return }
        for (id, author) in known {
            queuedIDs.insert(id)
            readIDs.insert(id)
            if let author { pool[id] = pool[id]?.withAuthor(author) }
        }
        recompute()
    }

    private func applyHydrated(_ article: Article, authors: [String: String], generation: Int) {
        guard generation == self.generation else { return }
        confirmedIDs.insert(article.id)
        if let listed = pool[article.id], listed.hasVerifiedDate, places[article.id] == nil { places[article.id] = listed.publishedAt }
        pool[article.id] = pool[article.id].map { article.merged(with: $0) } ?? article
        readIDs.insert(article.id)
        recompute()
        onDatesFound?([article.id: article.hasVerifiedDate
            ? VerifiedDate(date: article.publishedAt, precision: article.effectiveDatePrecision) : nil])
        var bylines = authors
        if bylines.isEmpty, let author = article.author { bylines[article.id] = author }
        if !bylines.isEmpty { onAuthorsFound?(bylines) }
    }

    /// An outlet's hit whose own page never mentions the query (sidebar junk): dropped from this
    /// search and never stored for it. Local matches stay.
    private func evict(_ id: String, generation: Int) -> Bool {
        guard generation == self.generation else { return true }
        guard !localIDs.contains(id), !addressIDs.contains(id), query.mode != .author || pool[id]?.taggedPerson == nil else { return false }
        evictedIDs.insert(id)
        pool[id] = nil
        readIDs.insert(id)
        recompute()
        return true
    }

    /// Dates verified elsewhere (feed enrichment, Reader): rows here show them at once.
    func applyDates(_ found: [String: VerifiedDate]) {
        guard !query.isEmpty else { return }
        var isChanged = false
        for (id, date) in found {
            guard let article = pool[id], article.publishedAt != date.date || article.datePrecision != date.precision else { continue }
            pool[id] = article.withVerifiedDate(date.date, precision: date.precision)
            isChanged = true
        }
        if isChanged { recompute() }
    }

    // MARK: Results

    /// Filters, counts and sorts everything found, off the main actor. Arriving pages are gathered
    /// for a moment, and wait for the end of a scroll; what the user clicked is applied at once.
    private func recompute(now: Bool = false) {
        guard !query.isEmpty else { return }
        if now {
            recomputeTask?.cancel()
            recomputeTask = nil
        }
        guard recomputeTask == nil else { return }
        recomputeTask = Task { [weak self] in
            if !now {
                try? await Task.sleep(for: .milliseconds(150))
                await self?.waitForRest()
            }
            guard !Task.isCancelled, let self else { return }
            // Whatever arrives from here on asks for another pass.
            self.recomputeTask = nil
            self.recomputeCount += 1
            let count = self.recomputeCount
            var query = self.query
            var checksWords = false
            if let date = self.dateQuery {
                query.text = date.keywords
                if !date.hasKeywords { query.mode = .all }
                query.period = .customRange(from: date.day, to: date.day)
                checksWords = date.hasKeywords
            }
            let found = Array(self.pool.values), local = self.dateQuery == nil ? self.localIDs.union(self.addressIDs) : self.addressIDs
            let outcome = await ArchiveResults.built(found, local: local, query: query, checksWords: checksWords, places: self.places)
            guard count == self.recomputeCount else { return }
            self.show(outcome)
        }
    }

    private func show(_ outcome: ArchiveResults) {
        self.outcome = outcome
        let shown = dateQuery == nil ? outcome.articles : Array(outcome.articles.prefix(visibleLimit))
        if shown != results { results = shown }
        if dateQuery != nil { canLoadMore = outcome.articles.count > visibleLimit } else { updateActivity() }
        if !readIDs.isDisjoint(with: hydratingIDs) { hydratingIDs.subtract(readIDs) }
        hydrate()
    }
}
