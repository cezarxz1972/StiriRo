import Foundation
import Observation
import StiriCore

/// "Ediție pe dată": every article of one Bucharest calendar day from all six outlets, ranked
/// and clustered exactly like "Astăzi" and laid out with the same `TodayLayout`.
///
/// Local SQLite (feed cache, earlier archive visits, saved, history) shows at once; the outlets'
/// archives then stream in concurrently (`DateArchiveService`: 12 s per outlet, longer for Știrile
/// ProTV, whose list is read page by page and which can be narrowed to parts of its site), with a
/// debounced re-rank off the main actor. Picking another day cancels everything in flight. Cards
/// found by their address alone get their real headline when they are looked at, wherever on the page
/// (`CardHeadlineReader`); the leads near the top get their photo and byline (4 pages at once), and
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
    /// What each outlet is reading right now ("pagina 10118").
    private(set) var notes: [NewsSource: String] = [:]
    /// Parts of the Știrile ProTV site; empty = every story of the day. Kept from day to day.
    private(set) var subsites: Set<String> = []
    /// Stories of the day in each part of that site.
    private(set) var subsiteCounts: [String: Int] = [:]
    private(set) var isLoading = false { didSet { reading.isOn = isLoading } }
    private(set) var isRanking = false

    /// Called with bylines found while hydrating (already persisted), so every card shows them.
    @ObservationIgnored var onAuthorsFound: (([String: String]) -> Void)?
    /// Called with publication dates read while hydrating (nil = the page prints none).
    @ObservationIgnored var onDatesFound: (([String: VerifiedDate?]) -> Void)?

    /// Called with stories whose real headline was read (already persisted).
    @ObservationIgnored var onHeadlinesFound: (([Article]) -> Void)?

    @ObservationIgnored private var articles: [Article] = []
    /// Stories of the day whose page was read since it was chosen. A ranking that began before does
    /// not bring back what their address said.
    @ObservationIgnored private var pagesRead: [String: Article] = [:]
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
    private let hydrator: ArticleHydrator
    private let headlines: CardHeadlineReader
    /// Leads hydrated per pass (the top of the page: hero, split, coverage, latest, sections).
    private static let hydrationDepth = 40

    init(store: ArticleStore?, archive: DateArchiveService, hydrator: ArticleHydrator = ArticleHydrator()) {
        self.store = store
        self.archive = archive
        self.hydrator = hydrator
        headlines = CardHeadlineReader(hydrator: hydrator, store: store)
        headlines.setPaused(true)
        headlines.onRead = { [weak self] article, authors in
            guard let self else { return }
            self.applyHydrated(article, authors: authors, generation: self.generation)
            self.onHeadlinesFound?([article])
        }
    }

    var today: CalendarDay { CalendarDay(containing: .now) }
    var canGoForward: Bool { day.map { $0 < today } ?? false }
    var totalCount: Int { counts.values.reduce(0, +) }

    /// "Arhivă Știrile ProTV · 14 mai 2012 · pagina 10118 · 18 articole găsite", while a day is read.
    var progressLine: String? {
        guard let day, let source = ArchiveProgress.slowest(statuses, notes: notes) else { return nil }
        return ArchiveProgress.line(source, on: day, note: notes[source], found: counts[source] ?? 0)
    }

    func isHydrating(_ id: String) -> Bool { hydrating.contains(id) }

    // MARK: Cards on screen

    /// - Returns: whether the card's page is read here.
    func cardAppeared(_ article: Article) -> Bool { headlines.appeared(article) }
    func cardDisappeared(_ article: Article) { headlines.disappeared(article.id) }

    /// The edition is on screen, or gave way to another page: headlines are read only for who sees them.
    func pageShown(_ isShown: Bool) {
        self.isShown = isShown
        paceHeadlines()
    }

    private func paceHeadlines() { headlines.setPaused(!isShown || isHidden || isSuspended) }

    // MARK: Hidden and asleep

    @ObservationIgnored private var isShown = false
    @ObservationIgnored private let postponed = PostponedPages()
    @ObservationIgnored private let reading = LongReading("Ediție pe dată")
    /// No window can be seen.
    @ObservationIgnored private var isHidden = false
    /// The Mac sleeps.
    @ObservationIgnored private var isSuspended = false
    /// The day's archives were still loading when it fell asleep.
    @ObservationIgnored private var mustLoadAgain = false
    /// Outlets the person stopped ("Oprește"): only "Reîncearcă" asks them again.
    @ObservationIgnored private var stopped: Set<NewsSource> = []
    /// The connection came back while the day was still loading.
    @ObservationIgnored private var mustRetryFailed = false

    /// No window can be seen. The day asked for is read on to its end; the pages that only complete
    /// its cards wait.
    func windowsHidden() {
        isHidden = true
        paceHeadlines()
        stopHydration()
    }

    func windowsShown() {
        guard isHidden else { return }
        isHidden = false
        paceHeadlines()
        scheduleHydration()
    }

    private func stopHydration() {
        hydrationTask?.cancel()
        hydrationTask = nil
        postponed.pause()
        hydrated.subtract(hydrating)
        hydrating = []
    }

    /// The Mac goes to sleep: the day's archives stop at once (what is shown stays) and go on when
    /// it wakes.
    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        paceHeadlines()
        if isLoading || !retryTasks.isEmpty {
            mustLoadAgain = true
            task?.cancel()
            task = nil
            for task in retryTasks.values { task.cancel() }
            retryTasks = [:]
        }
        stopHydration()
    }

    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        paceHeadlines()
        if mustLoadAgain, let day { readArchives(day) }
        mustLoadAgain = false
        scheduleHydration()
    }

    /// Online again: the outlets that did not answer for the day on the page are asked once more.
    func connectionReturned() {
        guard !isSuspended else { return }
        headlines.retryFailed(stories.map(\.lead))
        guard !isLoading else {
            mustRetryFailed = true
            return
        }
        for (source, status) in statuses where status.isFailure && !stopped.contains(source) { retry(source, isAsked: false) }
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

    /// The same day in another year (28 February for a 29th that year does not have).
    func select(year: Int) {
        guard let day else { return }
        if let target = day.inYear(year) { select(target) }
    }

    /// Parts of the Știrile ProTV site. The day is already here whole, so nothing is asked again.
    func setSubsites(_ ids: Set<String>) {
        guard ids != subsites else { return }
        subsites = ids
        scheduleHydration()
    }

    /// The day's stories, or those of the chosen parts of the Știrile ProTV site.
    var shownStories: [RankedStory] {
        subsites.isEmpty ? stories : stories.compactMap { $0.focused(onSubsites: subsites) }
    }

    /// "Oprește": what was found stays, and "Reîncearcă" goes on.
    func stopReading() {
        guard isLoading || !retryTasks.isEmpty else { return }
        task?.cancel()
        task = nil
        for task in retryTasks.values { task.cancel() }
        retryTasks = [:]
        for (source, status) in statuses where status == .loading {
            statuses[source] = .partial(counts[source] ?? 0)
            stopped.insert(source)
        }
        notes = [:]
        isLoading = false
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
        notes = [:]
        subsites = []
        subsiteCounts = [:]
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
        postponed.clear()
        headlines.begin()
        pagesRead = [:]
        retryTasks = [:]
        hydrating = []
    }

    private func load(_ day: CalendarDay) {
        cancelAll()
        generation += 1
        articles = []
        stories = []
        counts = [:]
        notes = [:]
        subsiteCounts = [:]
        hydrated = []
        mustLoadAgain = false
        readArchives(day)
    }

    private func readArchives(_ day: CalendarDay) {
        let generation = generation
        statuses = Dictionary(uniqueKeysWithValues: NewsSource.allCases.map { ($0, SourceArchiveStatus.loading) })
        stopped = []
        mustRetryFailed = false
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
                // What a stopped outlet still says ("nu a răspuns") is not news.
                guard !Task.isCancelled else { return }
                await self?.ingest(update, generation: generation)
            }
            guard let self, !Task.isCancelled, generation == self.generation else { return }
            for (source, status) in result.statuses { self.statuses[source] = status }
            self.notes = [:]
            self.task = nil
            self.isLoading = false
            self.ingest(result.articles, dropped: result.dropped, generation: generation)
            let found = result.articles
            Task { [store] in await store?.storeDayArchive(found) }
            if self.mustRetryFailed { self.connectionReturned() }
        }
    }

    private func ingest(_ update: DateArchiveUpdate, generation: Int) {
        guard generation == self.generation else { return }
        statuses[update.source] = update.status
        notes[update.source] = update.status == .loading ? update.note : nil
        ingest(update.articles, dropped: update.dropped, generation: generation)
    }

    private func ingest(_ batch: [Article], dropped: Set<String> = [], generation: Int) {
        guard generation == self.generation else { return }
        let before = articles.count
        if !dropped.isEmpty { articles.removeAll { dropped.contains($0.id) } }
        guard !batch.isEmpty || articles.count != before else { return }
        articles = SearchMatcher.merge(local: articles, remote: batch)
        scheduleRank()
    }

    /// "Reîncearcă" for one outlet.
    /// - Parameter isAsked: the person pressed it; false when the connection came back.
    func retry(_ source: NewsSource, isAsked: Bool = true) {
        guard let day else { return }
        let generation = generation
        statuses[source] = .loading
        stopped.remove(source)
        retryTasks[source]?.cancel()
        retryTasks[source] = Task { [weak self, archive, store] in
            // The person asks now: a pause of the site is no reason to wait.
            if isAsked, source == .protv { await SiteGate.shared.resetArchiveCooldowns() }
            let result = await archive.articles(on: day, sources: [source], isFresh: true) { [weak self] update in
                // What a stopped outlet still says ("nu a răspuns") is not news.
                guard !Task.isCancelled else { return }
                await self?.ingest(update, generation: generation)
            }
            guard let self, !Task.isCancelled, generation == self.generation else { return }
            if let status = result.statuses[source] { self.statuses[source] = status }
            self.notes[source] = nil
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
            if let store {
                input = await store.applyingAuthors(input)
                // Read on an earlier visit: a month file that lists the story under the day of its last
                // edit does not know its headline, and SQLite has it under its real day.
                let bare = input.filter(\.needsTitleHydration)
                if !bare.isEmpty { input = SearchMatcher.merge(local: await store.enriching(bare).filter { !$0.needsTitleHydration }, remote: input) }
            }
            let ranked = await ranking.rank(day: day, articles: input)
            guard !Task.isCancelled, generation == self.generation else { return }
            self.articles = input.map { self.pagesRead[$0.id]?.merged(with: $0) ?? $0 }
            self.stories = self.pagesRead.isEmpty ? ranked : ranked.map { $0.updated(with: self.pagesRead) }
            let ofDay = DateEdition.articles(input, on: day)
            self.counts = Dictionary(grouping: ofDay, by: \.source).mapValues(\.count)
            self.subsiteCounts = ProTVEcosystemRegistry.counts(in: ofDay)
            self.isRanking = false
            self.scheduleHydration()
        }
    }

    // MARK: Hydration of the leads on the page

    private func scheduleHydration() {
        guard !isSuspended, !isHidden else { return }
        let generation = generation
        headlines.offer(shownStories.prefix(SearchCardHydrationQueue.firstBatch).map(\.lead))
        postponed.start { [weak self] article in _ = await self?.read([article], isPatient: true, generation: generation) }
        guard hydrationTask == nil else { return }
        // Byline, thumbnail, and an exact time for leads whose date is unknown or only a
        // day estimate (sitemap interpolation), so every card shows "13 Dec 2026 · 21:37".
        let candidates = shownStories.prefix(Self.hydrationDepth).map(\.lead).filter { lead in
            !hydrated.contains(lead.id) && !lead.needsTitleHydration
                && (ArticleHydrator.listNeedsPage(lead, images: true) || ArticleHydrator.wantsExactTime(lead))
        }
        guard !candidates.isEmpty else { return }
        let ids = candidates.map(\.id)
        hydrated.formUnion(ids)
        hydrating.formUnion(ids)
        hydrationTask = Task { [weak self] in
            let unread = await self?.read(candidates, isPatient: false, generation: generation)
            // A pause (window hidden) already reset this batch's bookkeeping.
            guard let self, !Task.isCancelled, generation == self.generation else { return }
            self.hydrating.subtract(ids)
            self.hydrationTask = nil
            self.postponed.add(candidates.filter { unread?.postponed.contains($0.id) == true })
            // Leads that moved up while this batch ran.
            self.scheduleHydration()
        }
    }

    /// Reads the pages of a few leads and applies what they say.
    private func read(_ leads: [Article], isPatient: Bool, generation: Int) async -> UnreadPages {
        await hydrator.hydrate(leads, authors: true, images: true, relevance: nil, isPatient: isPatient) { [weak self, store] result in
            // The page was read: headline, exact date and byline ("none" included) are stored
            // together (search index, feed cache, bylines).
            let article = result.article
            let stored = await store?.storeHydrated([article], pageAuthors: [article.id: result.pageAuthor]) ?? [:]
            await self?.applyHydrated(article, authors: stored, generation: generation)
        }
    }

    private func applyHydrated(_ article: Article, authors: [String: String], generation: Int) {
        guard generation == self.generation else { return }
        hydrating.remove(article.id)
        show([article.id: article])
        if !authors.isEmpty { onAuthorsFound?(authors) }
        onDatesFound?([article.id: article.hasVerifiedDate
            ? VerifiedDate(date: article.publishedAt, precision: article.effectiveDatePrecision) : nil])
    }

    /// Patches the stories in place: no re-rank, so cards do not jump around.
    private func show(_ pages: [String: Article]) {
        pagesRead.merge(pages) { _, new in new }
        articles = articles.map { pages[$0.id]?.merged(with: $0) ?? $0 }
        stories = stories.map { $0.updated(with: pages) }
    }

    /// Headlines read elsewhere (enrichment, Briefing) for the day's copies.
    func applyHeadlines(_ found: [String: Article]) {
        guard day != nil else { return }
        let new = articles.filter { $0.needsTitleHydration && found[$0.id] != nil }.compactMap { found[$0.id] }
        if !new.isEmpty { show(Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })) }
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
