import Foundation
import Observation
import StiriCore

/// "Briefing" for any day, time window and set of outlets.
///
/// - Today comes from what the app already has (ranked feed, Latest, local database): no request.
/// - A past day shows the local database at once, then asks the archives (`DateArchiveService`,
///   the reader behind "Ediție pe dată") of the selected outlets only. Each outlet is its own
///   task, so widening the selection fetches just the missing ones and „Reîncearcă" just the
///   failed ones.
/// - The last few days stay in `BriefingDayCache`; changing window or outlets there is local.
///
/// A day being read goes on to its end behind another app or in the Dock; leaving the page (or the
/// Mac falling asleep) cancels it, and coming back asks the outlets that had not answered. The pages
/// behind the lines are read only with the page in front. There is no timer.
@Observable
@MainActor
final class BriefingModel {
    /// What the page needs from the rest of the app, read when a briefing is built.
    struct Feed {
        var stories: [RankedStory] = []
        var articles: [Article] = []
        var homepageSlugs: [NewsSource: [String]] = [:]
        /// Enabled outlets, in display order.
        var sources: [NewsSource] = []
        var hideClickbait = false
    }

    /// nil = today, which moves on by itself at midnight.
    private(set) var pastDay: CalendarDay?
    var period: BriefingPeriod = .current() {
        didSet { if period != oldValue { build() } }
    }
    private(set) var selection = BriefingSourceSelection.all
    /// What the date field shows / the user typed.
    var inputText = CalendarDay(containing: .now).title
    private(set) var inputError: String?

    private(set) var briefing = DailyBriefing(day: CalendarDay(containing: .now), period: .current(),
                                              scope: BriefingScope(selection: .all, available: []))
    /// What each outlet's archive is reading right now ("pagina 10118").
    private(set) var notes: [NewsSource: String] = [:]
    /// Stories of the day in each part of the Știrile ProTV site.
    private(set) var subsiteCounts: [String: Int] = [:]
    /// Archive progress per outlet (past days only).
    private(set) var statuses: [NewsSource: SourceArchiveStatus] = [:]
    /// Something is still being read, ranked or built for this day.
    private(set) var isWorking = false

    @ObservationIgnored var feed: () -> Feed = { Feed() }
    /// Called with bylines and dates found while reading pages (already persisted).
    @ObservationIgnored var onAuthorsFound: (([String: String]) -> Void)?
    @ObservationIgnored var onDatesFound: (([String: VerifiedDate?]) -> Void)?

    /// Called with stories whose real headline was read (already persisted).
    @ObservationIgnored var onHeadlinesFound: (([Article]) -> Void)?

    private let store: ArticleStore?
    private let archive: DateArchiveService
    private let ranking = RankingService()
    private let hydrator: ArticleHydrator
    private let headlines: CardHeadlineReader
    /// Stories of the day whose page was read since it was chosen: a ranking that began before does
    /// not bring back what their address said.
    @ObservationIgnored private var pagesRead: [String: Article] = [:]

    @ObservationIgnored private var cache = BriefingDayCache()
    /// Today ranked from feed, Latest and database together (nil until ready: the feed's own ranking).
    @ObservationIgnored private var todayStories: [RankedStory]?
    @ObservationIgnored private var isShown = false
    @ObservationIgnored private var allowsNetwork = false
    @ObservationIgnored private var isInFront = false
    @ObservationIgnored private let postponed = PostponedPages()
    @ObservationIgnored private let reading = LongReading("Briefing")
    /// Changes with the day, so late answers for another day are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var fetches: [NewsSource: (id: Int, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var lastFetchID = 0
    /// Outlets asked again by the person: whatever is already kept, their archive answers.
    @ObservationIgnored private var retried: Set<NewsSource> = []
    /// Outlets the person stopped ("Oprește"): only „Reîncearcă" asks them again.
    @ObservationIgnored private var stopped: Set<NewsSource> = []
    @ObservationIgnored private var localTask: Task<Void, Never>?
    @ObservationIgnored private var rankTask: Task<Void, Never>?
    @ObservationIgnored private var buildTask: Task<Void, Never>?
    @ObservationIgnored private var hydrationTask: Task<Void, Never>?
    @ObservationIgnored private var hydrationID = 0
    /// Pages read, or being read, for the day on screen.
    @ObservationIgnored private var hydrated: Set<String> = []
    @ObservationIgnored private var hydrating: Set<String> = []

    /// Pages read per pass for real headlines, exact times and summaries.
    private static let hydrationBatch = 40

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

    // MARK: Lines on screen

    /// Today's lines come from the feeds, which the app completes itself.
    /// - Returns: whether the line's page is read here.
    func lineAppeared(_ article: Article) -> Bool { !isToday && headlines.appeared(article) }
    func lineDisappeared(_ article: Article) { headlines.disappeared(article.id) }

    /// Headlines read elsewhere (enrichment, "Ediție pe dată") for the lines of the past day on screen.
    func applyHeadlines(_ found: [String: Article]) {
        guard !isToday, let entry = cache.day(day) else { return }
        let new = entry.articles.filter { $0.needsTitleHydration && found[$0.id] != nil }.compactMap { found[$0.id] }
        guard !new.isEmpty else { return }
        let pages = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        pagesRead.merge(pages) { _, new in new }
        cache.update(day) { $0.patch(pages) }
        build()
    }

    var today: CalendarDay { CalendarDay(containing: .now) }
    var day: CalendarDay { pastDay ?? today }
    var isToday: Bool { day == today }

    /// Selected outlets whose archive timed out or did not answer.
    var failedSources: [NewsSource] {
        briefing.scope.sources.filter { statuses[$0]?.isFailure == true }
    }
    var isLoadingArchives: Bool { statuses.values.contains(.loading) }

    /// "Arhivă Știrile ProTV · 14 mai 2012 · pagina 10118 · 18 articole găsite", while a day is read.
    var progressLine: String? {
        guard !isToday, let source = ArchiveProgress.slowest(statuses, notes: notes) else { return nil }
        return ArchiveProgress.line(source, on: day, note: notes[source], found: cache.day(day)?.articles.count { $0.source == source } ?? 0)
    }

    // MARK: Day

    /// Enter in the date field.
    func submit() {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let parsed = DateEdition.parseDay(text) else {
            inputError = DateQueryParser.parse(text) != nil
                ? "Data este în viitor."
                : "Nu am recunoscut data. Încearcă „15 feb 2023”, „15.02.2023” sau „ieri”."
            return
        }
        select(parsed)
    }

    func select(_ newDay: CalendarDay) {
        let clamped = min(newDay, today)
        inputError = nil
        inputText = clamped.title
        guard clamped != briefing.day || clamped != day else { return }
        cancelAll()
        generation += 1
        postponed.clear()
        headlines.begin()
        pagesRead = [:]
        hydrated = []
        retried = []
        stopped = []
        subsiteCounts = [:]
        let wasToday = pastDay == nil
        pastDay = clamped == today ? nil : clamped
        // "Seara" is about now: another day opens whole, and today comes back at this hour.
        if wasToday != (pastDay == nil) { period = pastDay == nil ? .current() : .allDay }
        briefing = DailyBriefing(day: clamped, period: period, scope: briefing.scope)
        load()
    }

    func step(by days: Int) { select(day.adding(days: days)) }

    /// The same day in another year (28 February for a 29th that year does not have).
    func select(year: Int) {
        if let target = day.inYear(year) { select(target) }
    }

    // MARK: Outlets

    func click(_ source: NewsSource) { changeSelection { $0.click(source) } }
    func toggle(_ source: NewsSource) {
        let available = feed().sources
        changeSelection { $0.toggle(source, available: available) }
    }
    func selectOnly(_ source: NewsSource) { changeSelection { $0.selectOnly(source) } }
    func selectAllSources() { changeSelection { $0.reset() } }
    /// Parts of the Știrile ProTV site, while that outlet is picked.
    func setSubsites(_ ids: Set<String>) { changeSelection { $0.setSubsites(ids) } }

    private func changeSelection(_ change: (inout BriefingSourceSelection) -> Void) {
        var updated = selection
        change(&updated)
        guard updated != selection else { return }
        selection = updated
        fetchMissing()
        build()
    }

    /// „Reîncearcă": asks again every selected outlet that failed.
    func retryFailed() {
        stopped = []
        guard failedSources.contains(.protv) else { return connectionReturned() }
        Task { [weak self] in
            // The person asks now: a pause of the site is no reason to wait.
            await SiteGate.shared.resetArchiveCooldowns()
            self?.connectionReturned()
        }
    }

    /// Online again: the outlets that did not answer for the day on the page are asked once more.
    func connectionReturned() {
        headlines.retryFailed(briefing.sections.flatMap(\.items).map(\.article))
        let failed = failedSources.filter { !stopped.contains($0) }
        guard !isToday, !failed.isEmpty else { return }
        cache.update(day) { entry in
            for source in failed { entry.statuses[source] = nil }
        }
        retried.formUnion(failed)
        fetchMissing()
    }

    /// "Oprește": what was found stays on the page, and „Reîncearcă" goes on.
    func stopReading() {
        guard !isToday, !fetches.isEmpty else { return }
        let fetched = Array(fetches.keys)
        stopped.formUnion(fetched)
        for fetch in fetches.values { fetch.task.cancel() }
        fetches = [:]
        notes = [:]
        cache.update(day) { entry in
            for source in fetched { entry.statuses[source] = .partial(entry.articles.count { $0.source == source }) }
        }
        refreshStatuses()
        updateWorking()
    }

    // MARK: What changed elsewhere

    /// A new ranking of the feed.
    func feedChanged() {
        guard isShown, isToday else { return }
        loadToday()
        build()
    }

    /// Outlets enabled, disabled or removed, or „Fără clickbait" switched.
    func filtersChanged() {
        selection = selection.normalized(for: feed().sources)
        guard isShown else { return }
        fetchMissing()
        build()
    }

    /// Dates read elsewhere (Reader) for lines of the past day on screen.
    func applyDates(_ found: [String: VerifiedDate]) {
        guard !isToday, let entry = cache.day(day) else { return }
        var updated: [String: Article] = [:]
        for article in entry.articles {
            guard let date = found[article.id] else { continue }
            let dated = article.withVerifiedDate(date.date, precision: date.precision)
            if dated != article { updated[article.id] = dated }
        }
        guard !updated.isEmpty else { return }
        cache.update(day) { $0.patch(updated) }
        build()
    }

    // MARK: Activity

    /// - Parameters:
    ///   - isShown: Briefing is the page in a window that can be seen.
    ///   - allowsNetwork: Briefing is the page, seen or not, and the Mac is awake. Losing it cancels
    ///     every request at once.
    ///   - isInFront: and the person works in it.
    func setActivity(isShown: Bool, allowsNetwork: Bool, isInFront: Bool) {
        let appeared = isShown && !self.isShown, resumed = allowsNetwork && !self.allowsNetwork || isInFront && !self.isInFront
        let stopped = !allowsNetwork && self.allowsNetwork
        self.isShown = isShown
        self.allowsNetwork = allowsNetwork
        self.isInFront = isInFront
        headlines.setPaused(!isShown || !allowsNetwork || !isInFront)
        if stopped { cancelNetwork() } else if !isInFront { postponed.pause() }
        if appeared {
            if inputError == nil { inputText = day.title }
            load()
        } else if resumed {
            fetchMissing()
            build()
        }
        updateWorking()
    }

    /// Minimized, hidden or asleep: only the day on the page stays in memory.
    func releaseMemory() {
        cache.removeAll(except: pastDay)
        updateWorking()
    }

    // MARK: Loading

    private func cancelAll() {
        localTask?.cancel()
        rankTask?.cancel()
        buildTask?.cancel()
        localTask = nil
        rankTask = nil
        buildTask = nil
        cancelNetwork()
    }

    /// Cancelled outlets have no answer recorded, so `fetchMissing` asks them again later.
    private func cancelNetwork() {
        for fetch in fetches.values { fetch.task.cancel() }
        fetches = [:]
        notes = [:]
        hydrationTask?.cancel()
        hydrationTask = nil
        postponed.pause()
        hydrated.subtract(hydrating)
        hydrating = []
        refreshStatuses()
    }

    private func load() {
        if isToday {
            refreshStatuses()
            loadToday()
        } else {
            loadLocalDay()
            fetchMissing()
        }
        build()
    }

    private func loadToday() {
        localTask?.cancel()
        let generation = generation, day = day, feed = feed()
        localTask = Task { [weak self, store, ranking] in
            let local = await store?.articles(on: day, limit: DateEdition.articleLimit) ?? []
            let articles = await Self.articles(of: day, in: feed.articles, and: local)
            guard !Task.isCancelled else { return }
            let stories = await ranking.rank(articles: articles, homepageSlugs: feed.homepageSlugs)
            guard let self, !Task.isCancelled, generation == self.generation else { return }
            self.todayStories = stories
            self.localTask = nil
            self.build()
        }
    }

    private func loadLocalDay() {
        let entry = cache.day(day)
        if entry?.needsRanking == true { rank(after: .zero) }
        guard entry?.hasLocalArticles != true, localTask == nil else { return }
        let generation = generation, day = day
        localTask = Task { [weak self, store] in
            let local = await store?.articles(on: day, limit: DateEdition.articleLimit) ?? []
            guard let self, !Task.isCancelled, generation == self.generation else { return }
            self.localTask = nil
            self.cache.update(day) { entry in
                entry.hasLocalArticles = true
                entry.add(local)
            }
            self.rank(after: .zero)
        }
    }

    /// Brings the running requests in line with the selection: outlets no longer selected are
    /// cancelled, selected ones that never answered for this day are asked.
    private func fetchMissing() {
        guard !isToday, allowsNetwork else {
            updateWorking()
            return
        }
        let wanted = selection.sources(in: feed().sources)
        for (source, fetch) in fetches where !wanted.contains(source) {
            fetch.task.cancel()
            fetches[source] = nil
            notes[source] = nil
        }
        for source in cache.missingSources(on: day, from: wanted) where fetches[source] == nil { fetch(source) }
        refreshStatuses()
        updateWorking()
    }

    private func fetch(_ source: NewsSource) {
        lastFetchID += 1
        let id = lastFetchID, generation = generation, day = day, isFresh = retried.remove(source) != nil
        let task = Task { [weak self, archive, store] in
            // Stepping quickly through days or outlets sends nothing until it settles.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let result = await archive.articles(on: day, sources: [source], isFresh: isFresh) { [weak self] update in
                await self?.ingest(update, id: id, generation: generation)
            }
            guard !Task.isCancelled else { return }
            self?.finishFetch(source, id: id, result: result, generation: generation)
            await store?.storeDayArchive(result.articles)
        }
        fetches[source] = (id, task)
    }

    private func ingest(_ update: DateArchiveUpdate, id: Int, generation: Int) {
        guard generation == self.generation, fetches[update.source]?.id == id else { return }
        notes[update.source] = update.status == .loading ? update.note : nil
        guard !update.articles.isEmpty || !update.dropped.isEmpty else { return }
        cache.update(day) { entry in
            entry.remove(update.dropped)
            entry.add(update.articles)
        }
        rank(after: .milliseconds(200))
    }

    private func finishFetch(_ source: NewsSource, id: Int, result: DateArchiveResult, generation: Int) {
        guard generation == self.generation, fetches[source]?.id == id else { return }
        fetches[source] = nil
        notes[source] = nil
        cache.update(day) { entry in
            entry.remove(result.dropped)
            entry.add(result.articles)
            entry.statuses[source] = result.statuses[source] ?? .failed
        }
        refreshStatuses()
        rank(after: .milliseconds(200))
    }

    private func refreshStatuses() {
        var current: [NewsSource: SourceArchiveStatus] = isToday ? [:] : cache.day(day)?.statuses ?? [:]
        for source in fetches.keys { current[source] = .loading }
        if current != statuses { statuses = current }
    }

    private func updateWorking() {
        // Archives waiting for the app to come back to the front count too: "no news" would be wrong.
        let isWaiting = !isToday && !allowsNetwork && !cache.missingSources(on: day, from: selection.sources(in: feed().sources)).isEmpty
        reading.isOn = !fetches.isEmpty
        let working = localTask != nil || rankTask != nil || buildTask != nil || !fetches.isEmpty || isWaiting
        if working != isWorking { isWorking = working }
    }

    // MARK: Ranking and building (off the main actor)

    /// Batches arriving close together are ranked once.
    private func rank(after delay: Duration) {
        rankTask?.cancel()
        let generation = generation, day = day
        rankTask = Task { [weak self, ranking, store] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let articles = self?.cache.day(day)?.articles else { return }
            var input = await store?.applyingAuthors(articles) ?? articles
            // Headlines read on an earlier visit, whatever day the outlet's files put the story under.
            let bare = input.filter(\.needsTitleHydration)
            if let store, !bare.isEmpty {
                input = SearchMatcher.merge(local: await store.enriching(bare).filter { !$0.needsTitleHydration }, remote: input)
            }
            let stories = await ranking.rank(day: day, articles: input)
            guard let self, !Task.isCancelled, generation == self.generation else { return }
            let pages = self.pagesRead
            self.cache.update(day) { entry in
                entry.stories = stories
                entry.patch(pages)
                entry.needsRanking = false
            }
            self.rankTask = nil
            self.build()
        }
        updateWorking()
    }

    /// Rebuilds the page from the stories in memory. The one on screen stays until it is ready.
    private func build() {
        guard isShown else { return }
        buildTask?.cancel()
        let feed = feed(), day = day, period = period, selection = selection
        let stories = isToday ? todayStories ?? feed.stories : cache.day(day)?.stories ?? []
        buildTask = Task { [weak self] in
            let (built, parts) = await Self.makeBriefing(stories: stories, day: day, period: period, selection: selection,
                                                         sources: feed.sources, hideClickbait: feed.hideClickbait)
            guard let self, !Task.isCancelled else { return }
            self.briefing = built
            if parts != self.subsiteCounts { self.subsiteCounts = parts }
            self.buildTask = nil
            self.updateWorking()
            self.hydrateLines()
        }
        updateWorking()
    }

    @concurrent private nonisolated static func articles(of day: CalendarDay, in feed: [Article], and local: [Article]) async -> [Article] {
        DateEdition.articles(SearchMatcher.merge(local: feed, remote: local), on: day)
    }

    @concurrent private nonisolated static func makeBriefing(
        stories: [RankedStory], day: CalendarDay, period: BriefingPeriod, selection: BriefingSourceSelection,
        sources: [NewsSource], hideClickbait: Bool
    ) async -> (DailyBriefing, [String: Int]) {
        let briefing = DailyBriefingBuilder().build(stories: stories, targetDate: day.start, period: period, selectedSourceIDs: selection.sourceIDs,
                                                    subsites: selection.subsites, availableSources: sources, hideClickbait: hideClickbait)
        let counts = ProTVEcosystemRegistry.counts(in: stories.lazy.flatMap(\.allArticles).filter { period.covers($0, on: day) })
        return (briefing, counts)
    }

    // MARK: Reading the pages behind the lines

    /// Archives often give only a URL and a day. The pages of the lines fill in the exact
    /// time, summary and byline (4 at once), each page once; a line without a real headline is read when
    /// it is on screen (`CardHeadlineReader`). Today's lines come
    /// from the feeds, which the app already completes in the background.
    private func hydrateLines() {
        guard allowsNetwork, isInFront, !isToday, briefing.day == day else { return }
        let generation = generation
        headlines.offer(briefing.sections.flatMap(\.items).prefix(SearchCardHydrationQueue.firstBatch).map(\.article))
        postponed.start { [weak self] article in _ = await self?.read([article], isPatient: true, generation: generation) }
        guard hydrationTask == nil else { return }
        let lines = briefing.sections.flatMap(\.items).map(\.article).filter { article in
            !hydrated.contains(article.id) && !article.needsTitleHydration
                && (ArticleHydrator.listNeedsPage(article) || ArticleHydrator.wantsExactTime(article))
        }.prefix(Self.hydrationBatch)
        guard !lines.isEmpty else { return }
        let ids = Set(lines.map(\.id)), articles = Array(lines)
        hydrated.formUnion(ids)
        hydrating = ids
        hydrationID += 1
        let id = hydrationID
        hydrationTask = Task { [weak self, hydrator] in
            // `hydrated` decides what is read; the hydrator would skip pages that failed before.
            await hydrator.reset()
            let unread = await self?.read(articles, isPatient: false, generation: generation)
            guard let self, !Task.isCancelled, id == self.hydrationID else { return }
            self.hydrating = []
            self.hydrationTask = nil
            self.postponed.add(articles.filter { unread?.postponed.contains($0.id) == true })
            // Exact times may move lines to another window; new ones are read next.
            self.build()
        }
    }

    /// Reads the pages of a few lines and applies what they say.
    private func read(_ lines: [Article], isPatient: Bool, generation: Int) async -> UnreadPages {
        await hydrator.hydrate(lines, authors: true, relevance: nil, isPatient: isPatient) { [weak self, store] result in
            let article = result.article
            let authors = await store?.storeHydrated([article], pageAuthors: [article.id: result.pageAuthor]) ?? [:]
            await self?.applyHydrated(article, authors: authors, generation: generation)
        }
    }

    private func applyHydrated(_ article: Article, authors: [String: String], generation: Int) {
        guard generation == self.generation else { return }
        hydrating.remove(article.id)
        pagesRead[article.id] = article
        cache.update(day) { $0.patch([article.id: article]) }
        // The end of the pass builds again, so nothing is lost when one is already running.
        if buildTask == nil { build() }
        if !authors.isEmpty { onAuthorsFound?(authors) }
        onDatesFound?([article.id: article.hasVerifiedDate
            ? VerifiedDate(date: article.publishedAt, precision: article.effectiveDatePrecision) : nil])
    }
}
