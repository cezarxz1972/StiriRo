import Foundation
import Observation
import StiriCore

/// "Ediție pe dată": every article of one Bucharest calendar day from all six outlets, ranked
/// and clustered exactly like "Astăzi" and laid out with the same `TodayLayout`.
///
/// Tier 3 (local SQLite: feed cache, earlier archive visits, saved, history) shows at once; the
/// outlets' archives then stream in concurrently (`DateArchiveService`, 12 s per outlet), with a
/// debounced re-rank off the main actor. Picking another day cancels everything in flight. Only
/// the leads near the top are hydrated (real headline, photo, byline; 4 pages at once), and
/// everything found is stored in the search index under the usual storage caps.
@Observable
@MainActor
final class DateEditionModel {
    /// The chosen day (nil = the prompt is shown).
    private(set) var day: CalendarDay?
    /// What the date field shows / the user typed.
    var inputText = ""
    /// Set when the field could not be read as a date.
    private(set) var inputError: String?
    /// Ranked stories of the day (filters are applied by `AppModel.dateEditionLayout`).
    private(set) var stories: [RankedStory] = []
    private(set) var statuses: [NewsSource: SourceArchiveStatus] = [:]
    private(set) var counts: [NewsSource: Int] = [:]
    private(set) var isLoading = false
    private(set) var isRanking = false

    /// Called with bylines found while hydrating (already persisted), so every card shows them.
    @ObservationIgnored var onAuthorsFound: (([String: String]) -> Void)?
    /// Called with publication dates read while hydrating (nil = the page prints none).
    @ObservationIgnored var onDatesFound: (([String: VerifiedDate?]) -> Void)?

    @ObservationIgnored private var articles: [Article] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var rankTask: Task<Void, Never>?
    @ObservationIgnored private var hydrationTask: Task<Void, Never>?
    @ObservationIgnored private var retryTasks: [NewsSource: Task<Void, Never>] = [:]
    @ObservationIgnored private var hydrating: Set<String> = []
    @ObservationIgnored private var hydrated: Set<String> = []

    private let store: ArticleStore?
    private let archive: DateArchiveService
    private let ranking = RankingService()
    private let hydrator = ArticleHydrator()
    /// Leads hydrated per pass (the top of the page: hero, split, coverage, latest, sections).
    private static let hydrationDepth = 40

    init(store: ArticleStore?, archive: DateArchiveService) {
        self.store = store
        self.archive = archive
    }

    var today: CalendarDay { CalendarDay(containing: .now) }
    var canGoForward: Bool { day.map { $0 < today } ?? false }
    var totalCount: Int { counts.values.reduce(0, +) }

    func isHydrating(_ id: String) -> Bool { hydrating.contains(id) }

    // MARK: App idle

    @ObservationIgnored private var isSuspended = false

    /// The day's archives were still loading when the app went idle.
    @ObservationIgnored private var mustLoadAgain = false

    /// App went idle: the day's archives and lead hydration stop at once (what is shown stays) and
    /// go on when a window is visible again.
    func suspendForIdle() {
        guard !isSuspended else { return }
        isSuspended = true
        if isLoading || !retryTasks.isEmpty {
            mustLoadAgain = true
            task?.cancel()
            task = nil
            for task in retryTasks.values { task.cancel() }
            retryTasks = [:]
        }
        hydrationTask?.cancel()
        hydrationTask = nil
        hydrated.subtract(hydrating)
        hydrating = []
    }

    func resumeAfterIdle() {
        guard isSuspended else { return }
        isSuspended = false
        if mustLoadAgain, let day { readArchives(day) }
        mustLoadAgain = false
        scheduleHydration()
    }

    // MARK: Choosing a day

    /// Enter in the date field: Romanian or numeric dates, "ieri", "azi".
    func submit() {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let parsed = DateEdition.parseDay(text) else {
            inputError = DateQueryParser.parse(text) != nil
                ? "Data este în viitor."
                : "Nu am recunoscut data. Încearcă „15 februarie 2023”, „15.02.2023” sau „ieri”."
            return
        }
        select(parsed)
    }

    func select(_ newDay: CalendarDay) {
        let clamped = min(newDay, today)
        inputError = nil
        inputText = clamped.title
        guard clamped != day else { return }
        day = clamped
        load(clamped)
    }

    func step(by days: Int) {
        guard let day else { return }
        select(day.adding(days: days))
    }

    /// Back to the prompt.
    func clear() {
        cancelAll()
        generation += 1
        day = nil
        inputText = ""
        inputError = nil
        articles = []
        stories = []
        statuses = [:]
        counts = [:]
        isLoading = false
    }

    // MARK: Loading

    private func cancelAll() {
        task?.cancel()
        rankTask?.cancel()
        hydrationTask?.cancel()
        for task in retryTasks.values { task.cancel() }
        task = nil
        rankTask = nil
        hydrationTask = nil
        retryTasks = [:]
        hydrating = []
    }

    private func load(_ day: CalendarDay) {
        cancelAll()
        generation += 1
        articles = []
        stories = []
        counts = [:]
        hydrated = []
        mustLoadAgain = false
        readArchives(day)
    }

    private func readArchives(_ day: CalendarDay) {
        let generation = generation
        statuses = Dictionary(uniqueKeysWithValues: NewsSource.allCases.map { ($0, SourceArchiveStatus.loading) })
        isLoading = true
        task = Task { [weak self, store, archive] in
            // Tier 3: what this Mac already has for the day, at once.
            if let store {
                let local = await store.articles(on: day, limit: DateEdition.articleLimit)
                guard !Task.isCancelled else { return }
                self?.ingest(local, generation: generation)
            }
            // Short debounce so stepping through days does not fire every request.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let result = await archive.articles(on: day) { [weak self] update in
                await self?.ingest(update, generation: generation)
            }
            guard let self, !Task.isCancelled, generation == self.generation else { return }
            for (source, status) in result.statuses { self.statuses[source] = status }
            self.isLoading = false
            self.ingest(result.articles, generation: generation)
            let found = result.articles
            Task { [store] in await store?.storeDayArchive(found) }
        }
    }

    private func ingest(_ update: DateArchiveUpdate, generation: Int) {
        guard generation == self.generation else { return }
        statuses[update.source] = update.status
        ingest(update.articles, generation: generation)
    }

    private func ingest(_ batch: [Article], generation: Int) {
        guard generation == self.generation, !batch.isEmpty else { return }
        articles = SearchMatcher.merge(local: articles, remote: batch)
        scheduleRank()
    }

    /// "Reîncearcă" for one outlet.
    func retry(_ source: NewsSource) {
        guard let day else { return }
        let generation = generation
        statuses[source] = .loading
        retryTasks[source]?.cancel()
        retryTasks[source] = Task { [weak self, archive, store] in
            let result = await archive.articles(on: day, sources: [source]) { [weak self] update in
                await self?.ingest(update, generation: generation)
            }
            guard let self, generation == self.generation else { return }
            if let status = result.statuses[source] { self.statuses[source] = status }
            self.retryTasks[source] = nil
            await store?.storeDayArchive(result.articles)
        }
    }

    // MARK: Ranking (same pipeline as Astăzi)

    private func scheduleRank() {
        guard let day else { return }
        rankTask?.cancel()
        let generation = generation
        isRanking = true
        rankTask = Task { [weak self, ranking, store] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            var input = self.articles
            if let store { input = await store.applyingAuthors(input) }
            let ranked = await ranking.rank(day: day, articles: input)
            guard !Task.isCancelled, generation == self.generation else { return }
            self.articles = input
            self.stories = ranked
            self.counts = Dictionary(grouping: DateEdition.articles(input, on: day), by: \.source).mapValues(\.count)
            self.isRanking = false
            self.scheduleHydration()
        }
    }

    // MARK: Hydration of the leads on the page

    private func scheduleHydration() {
        guard !isSuspended, hydrationTask == nil else { return }
        // Headline, byline, thumbnail, and an exact time for leads whose date is unknown or only a
        // day estimate (sitemap interpolation), so every card shows "13 Dec 2026 · 21:37".
        let candidates = stories.prefix(Self.hydrationDepth).map(\.lead).filter { lead in
            !hydrated.contains(lead.id)
                && (ArticleHydrator.needsHydration(lead, authors: true, images: true) || lead.effectiveDatePrecision <= .day)
        }
        guard !candidates.isEmpty else { return }
        let ids = candidates.map(\.id)
        hydrated.formUnion(ids)
        hydrating.formUnion(ids)
        let generation = generation
        hydrationTask = Task { [weak self, hydrator, store] in
            await hydrator.hydrate(candidates, authors: true, images: true, relevance: nil) { [weak self] result in
                // The page was read: headline, exact date and byline ("none" included) are stored
                // together (search index, feed cache, bylines).
                let article = result.article
                let stored = await store?.storeHydrated([article], pageAuthors: [article.id: result.pageAuthor]) ?? [:]
                await self?.applyHydrated(article, authors: stored, generation: generation)
            }
            // A pause (app idle) already reset this batch's bookkeeping.
            guard let self, !Task.isCancelled, generation == self.generation else { return }
            self.hydrating.subtract(ids)
            self.hydrationTask = nil
            // Leads that moved up while this batch ran.
            self.scheduleHydration()
        }
    }

    private func applyHydrated(_ article: Article, authors: [String: String], generation: Int) {
        guard generation == self.generation else { return }
        hydrating.remove(article.id)
        articles = SearchMatcher.merge(local: [article], remote: articles)
        // Patch the story in place: no re-rank, so cards do not jump around.
        stories = stories.map { story in
            guard story.allArticles.contains(where: { $0.id == article.id }) else { return story }
            let replace = { (copy: Article) in copy.id == article.id ? article.merged(with: copy) : copy }
            return RankedStory(lead: replace(story.lead), related: story.related.map(replace),
                               breakdown: story.breakdown, homepageRank: story.homepageRank)
        }
        if !authors.isEmpty { onAuthorsFound?(authors) }
        onDatesFound?([article.id: article.hasVerifiedDate
            ? VerifiedDate(date: article.publishedAt, precision: article.effectiveDatePrecision) : nil])
    }

    /// Dates verified elsewhere (enrichment, Reader, search) for the day's copies.
    func applyDates(_ found: [String: VerifiedDate]) {
        guard day != nil, articles.contains(where: { found[$0.id] != nil }) else { return }
        articles = articles.map { article in
            found[article.id].map { article.withVerifiedDate($0.date, precision: $0.precision) } ?? article
        }
    }

    /// Bylines found elsewhere (enrichment, Reader) for the day's copies.
    func applyAuthors(_ found: [String: String]) {
        guard day != nil, articles.contains(where: { found[$0.id] != nil }) else { return }
        articles = articles.map { article in found[article.id].map(article.withAuthor) ?? article }
    }
}
