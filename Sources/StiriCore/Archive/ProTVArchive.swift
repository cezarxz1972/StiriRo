import Foundation

/// Any stretch of the Știrile ProTV archive, from 28 July 2008 to today, by date, part of the site,
/// words, journalist or video.
///
/// Four ways in, tried so that the first story shows at once and the slow ones only complete it:
///
/// 1. **Local**: stories of the period already indexed on this Mac (`ArticleStore`).
/// 2. **Sitemap**: from 2017 on, one small file names every story of a month.
/// 3. **Ultimele știri**: the site's own list of everything, with real headlines, times, pictures and
///    video marks, opened right at the day asked for (`ProTVTimeline`).
///    From 2017 on, what the file has and the list does not is opened to learn when it appeared:
///    the file gives the time of the last edit, and still names stories the site dropped (`settle`).
/// 4. **Copies**: addresses the Wayback Machine saved around those days that no list shows, checked on
///    the site first (`ProTVRecovery`). For years up to 2019, and wherever the lists gave little.
///
/// Reading is slow on purpose (`PacedFetcher`), stops with the calling task, and never leaves
/// stirileprotv.ro except for the Wayback Machine. While the site holds its list back, the other
/// ways still give what they have.
public actor ProTVArchive {
    public enum Tier: Int, Sendable, CaseIterable, Comparable {
        case local = 1, sitemap, list, copies
        public static func < (a: Tier, b: Tier) -> Bool { a.rawValue < b.rawValue }
        public var title: String {
            switch self {
            case .local: "index local"
            case .sitemap: "sitemap"
            case .list: "Ultimele știri"
            case .copies: "Wayback Machine"
            }
        }
    }

    /// What was found so far, for a page that fills as it goes.
    public struct Progress: Sendable {
        /// Everything found that fits, newest first.
        public var articles: [Article]
        /// The day being read, and where ("pagina 10118", "data exactă a 3 știri", "copii din Wayback Machine").
        public var day: CalendarDay?
        public var note: String?
        /// The site's own lists were read to the end; only saved copies are still looked for.
        public var isListed = false
        /// Stories given before that turned out to be of another day, or lost.
        public var dropped: Set<String> = []
    }

    public struct Result: Sendable {
        public var articles: [Article] = []
        /// Stories given on the way that turned out to be of another day, or lost.
        public var dropped: Set<String> = []
        /// The ways that gave at least one of the stories.
        public var tiers: Set<Tier> = []
        /// Pages asked of stirileprotv.ro.
        public var pages = 0
        public var recovery = ProTVRecovery.Report()
        /// Every list that covers the period was read to its end.
        public var isComplete = false
        /// Why something is missing.
        public var failure: String?
        public init() {}
    }

    /// Fewer stories than this in a day: the lists may have missed some.
    static let sparseDay = 12
    /// Saved addresses opened for a day the lists cover, and for one they do not.
    static let completeLimit = 8, sparseLimit = 12
    /// Stories only the month's file names that are opened in one search.
    static let settledLimit = 6
    /// Saved addresses opened in one search, however long its period.
    static let recoveryBudget = 16
    /// Most pages of a journalist's topic read for one period.
    static let topicPages = 12
    /// Up to this year stories were dropped from the site now and then.
    static let lastRecoveredYear = 2019

    private let store: ArticleStore?
    private let timeline: ProTVTimeline
    private let sitemaps: SitemapDiskCache
    private let client: any HTTPFetching
    private let recovery: ProTVRecovery?
    /// Days whose saved copies were already looked through.
    private var recovered: Set<CalendarDay> = []
    /// Addresses the site no longer has a story at, or not under that address.
    private var gone: Set<String> = []

    /// - Parameter recovery: nil leaves the Wayback Machine out.
    public init(client: any HTTPFetching, store: ArticleStore? = nil, sitemaps: SitemapDiskCache? = nil, recovery: ProTVRecovery? = nil) {
        self.client = client
        self.store = store
        self.sitemaps = sitemaps ?? SitemapDiskCache(directory: nil, client: client)
        self.recovery = recovery
        timeline = ProTVTimeline(client: client)
    }

    /// Every story of the period that fits, newest first.
    /// - Parameters:
    ///   - days: both ends included.
    ///   - subsites: ids from `ProTVEcosystemRegistry`; empty means the whole site.
    ///   - query: words the headline must have.
    ///   - author: a journalist named by the byline, the headline, or their topic page on the site.
    ///   - onUpdate: called with everything found so far whenever something was.
    public func fetchProTVArticles(forDateRange days: ClosedRange<CalendarDay>, subsites: Set<String> = [], query: String = "", author: String = "",
                                   videoOnly: Bool = false, now: Date = .now, onUpdate: (@Sendable (Progress) async -> Void)? = nil) async -> Result {
        var result = Result()
        let first = max(days.lowerBound, ProTVTimeline.firstDay), last = min(days.upperBound, CalendarDay(containing: now))
        guard first <= last else {
            result.isComplete = true
            return result
        }
        let collector = Collector(filter: Filter(days: first...last, subsites: ProTVEcosystemRegistry.including(subsites), words: query, author: author, videoOnly: videoOnly),
                                  onUpdate: onUpdate)

        // 1. What this Mac already has.
        let newestFirst = (0...max(0, DateArchiveProvider.daysBetween(first, last))).map { last.adding(days: -$0) }
        if let store {
            for day in newestFirst where !Task.isCancelled {
                await collector.add(await store.articles(on: day, source: .protv), tier: .local, day: day, note: nil)
            }
        }

        // 2 and 3. The month's file and the site's own list, side by side. A journalist's topic page
        // holds stories whose headline does not name them.
        async let filed = readSitemaps(from: first, to: last, into: collector, now: now)
        async let tagged: Void = readTopic(of: author, from: first, to: last, into: collector)
        do {
            let report = try await timeline.read(from: first, to: last, now: now) { stories, page in
                await collector.add(stories, tier: .list, day: stories.last.map { CalendarDay(containing: $0.publishedAt) }, note: "pagina \(page.number)")
            }
            result.pages = report.pages
            result.isComplete = report.isComplete
        } catch HTTPClient.HTTPError.paused(let until) {
            result.failure = ArchiveProgress.pausedPages(until: until)
        } catch {
            if !Task.isCancelled { result.failure = ArchiveSearchService.noAnswer }
        }
        let isListRead = result.isComplete, isFiled = await filed
        await tagged
        if isFiled { result.isComplete = true }
        if isListRead, last >= ProTVArchiveService.firstSitemapMonth, !Task.isCancelled { await settle(collector, now: now) }

        // 4. What the lists no longer show.
        if let recovery, !Task.isCancelled {
            await collector.finishLists(isComplete: result.isComplete, note: "copii din Wayback Machine")
            var budget = Self.recoveryBudget
            for day in newestFirst where budget > 0 && !Task.isCancelled {
                if let wanted = await recoveryLimit(on: day, isAlone: first == last, collector: collector, now: now) {
                    let limit = min(wanted, budget)
                    let found = await recovery.recover(from: day, to: day, known: { [store] ids in
                        let listed = await collector.seen
                        return listed.intersection(ids).union(await store?.datedIDs(among: ids) ?? [])
                    }, limit: limit, now: now) { story in
                        await collector.add([story], tier: .copies, day: day, note: "copii din Wayback Machine")
                    }
                    result.recovery.add(found)
                    budget -= found.checked
                    if found.isAnswered { recovered.insert(day) }
                }
            }
        }
        (result.articles, result.dropped) = await collector.found()
        result.tiers = await collector.tiers
        return result
    }

    /// How many saved addresses are worth opening for a day; nil for none. In a longer period only
    /// the days that look thin are completed.
    private func recoveryLimit(on day: CalendarDay, isAlone: Bool, collector: Collector, now: Date) async -> Int? {
        // The archive needs a few days to save what is new, and the feeds have it anyway.
        guard !recovered.contains(day), day.adding(days: 7) < CalendarDay(containing: now) else { return nil }
        let listed = await collector.count(on: day)
        if listed < Self.sparseDay { return Self.sparseLimit }
        return isAlone && day.year <= Self.lastRecoveredYear ? Self.completeLimit : nil
    }

    // MARK: Sitemaps

    /// The list of the period was read whole, so a story only the month's file has appeared on
    /// another day and was edited on this one, was moved to another address, or is no longer on the
    /// site. Its page tells which: it gets its own time, or it leaves the period.
    private func settle(_ collector: Collector, now: Date) async {
        var doubtful = await collector.unlisted
        guard !doubtful.isEmpty else { return }
        // Pages opened before.
        if let store {
            let known = await store.settlingDates(doubtful).filter { $0.effectiveDatePrecision > .day }
            await collector.add(known, tier: .local, day: nil, note: nil)
            let ids = Set(known.map(\.id))
            doubtful.removeAll { ids.contains($0.id) }
        }
        let known = doubtful.filter { gone.contains($0.id) }
        for story in known { await collector.remove(story.id) }
        if !known.isEmpty { await collector.report(day: nil, note: nil) }
        doubtful.removeAll { gone.contains($0.id) }
        // Advertising last.
        let queue = (doubtful.filter { !$0.isNoise } + doubtful.filter(\.isNoise)).prefix(Self.settledLimit)
        guard !queue.isEmpty else { return }
        await collector.finishLists(isComplete: true, note: queue.count == 1 ? "data exactă a unei știri" : "data exactă a \(queue.count) știri")
        let reader = recovery ?? ProTVRecovery(pages: client) { _ in throw URLError(.unsupportedURL) }
        await withTaskGroup(of: (Article, ProTVRecovery.Look).self) { group in
            for story in queue { group.addTask { (story, await reader.look(at: story.url, edited: story.publishedAt, now: now)) } }
            for await (story, look) in group {
                switch look {
                case .story(let found):
                    // Its own page says everything; under another address it is a story the list may have.
                    await collector.remove(story.id)
                    await collector.add([found], tier: found.archivedCopyURL == nil ? .sitemap : .copies, day: nil, note: nil)
                    await store?.indexMetadata([found])
                    if found.id != story.id {
                        gone.insert(story.id)
                        await store?.forgetDate(of: story.id)
                        await collector.report(day: nil, note: nil)
                    }
                case .gone:
                    gone.insert(story.id)
                    await collector.remove(story.id)
                    await store?.forgetDate(of: story.id)
                    await collector.report(day: nil, note: nil)
                case .undated, .unanswered: break
                }
            }
        }
    }

    /// true when files covering the whole period were read.
    private func readSitemaps(from first: CalendarDay, to last: CalendarDay, into collector: Collector, now: Date) async -> Bool {
        guard last >= ProTVArchiveService.firstSitemapMonth else { return false }
        let volumes = ProTVArchiveService.sitemapVolumes(for: .customRange(from: first, to: last), now: now)
        var read = 0
        for volume in volumes {
            guard !Task.isCancelled, let url = volume.urls.first else { break }
            let start = first.start, end = last.nextStart
            guard let entries = await sitemaps.entries(url, closedSince: volume.closedSince(now: now), now: now, where: { $0.date.map { $0 >= start && $0 < end } ?? false })
            else { continue }
            read += 1
            await collector.add(SitemapMatcher.articles(from: entries, volume: volume, source: .protv), tier: .sitemap, day: nil, note: nil)
        }
        return read == volumes.count && first >= ProTVArchiveService.firstSitemapMonth
    }

    // MARK: Journalists

    /// Stories the site filed under a person's name (`/stiri-despre/paula-herlo/`), back to 2008:
    /// until November 2020 it signed everything "Redacția".
    private func readTopic(of name: String, from first: CalendarDay, to last: CalendarDay, into collector: Collector) async {
        let words = SearchMatcher.terms(name)
        guard words.count > 1 else { return }
        let slug = words.joined(separator: "-"), client = client
        @Sendable func load(_ page: Int) async throws -> (stories: [Article], last: Int) {
            guard let url = ProTVArchiveService.topicURL(slug: slug, page: page) else { throw ProTVTimeline.Failure.unreadable }
            let html = String(decoding: try await client.data(from: url), as: UTF8.self)
            return (ProTVCards.articles(html: html), ListingPager(html: html, parameter: .page, path: slug).last ?? page)
        }
        let start = await ArchivePageSeeker.seek(before: last.nextStart, begins: ProTVTimeline.firstDay.start) { page in
            do {
                let (stories, last) = try await load(page)
                guard let newest = stories.first?.publishedAt, let oldest = stories.last?.publishedAt else { return .beyondEnd }
                return .span(.init(newest: newest, oldest: oldest, lastPage: last))
            } catch HTTPClient.HTTPError.status {
                return .beyondEnd
            } catch HTTPClient.HTTPError.paused(let until) {
                return .paused(until: until)
            } catch {
                return .failed
            }
        }
        guard start.reachesPeriod, start.pausedUntil == nil else { return }
        let person = AuthorNormalizer.name(fromAuthorSlug: slug)
        var page = start.page
        while !Task.isCancelled, page < start.page + Self.topicPages, let (stories, lastPage) = try? await load(page) {
            await collector.add(stories.map { story in
                var story = story
                story.taggedPerson = person
                return story
            }, tier: .list, day: stories.last.map { CalendarDay(containing: $0.publishedAt) }, note: "subiectul \(person ?? slug), pagina \(page)")
            guard page < lastPage, let oldest = stories.last?.publishedAt, oldest >= first.start else { return }
            page += 1
        }
    }

    public func releaseMemory() async { await timeline.releaseMemory() }

    // MARK: Gathering

    struct Filter: Sendable {
        var days: ClosedRange<CalendarDay>
        var subsites: Set<String>
        var words: String
        var author: String
        var videoOnly: Bool

        func accepts(_ article: Article) -> Bool {
            guard article.source == .protv, article.hasVerifiedDate, days.contains(CalendarDay(containing: article.publishedAt)) else { return false }
            if !subsites.isEmpty { guard let id = article.subsite?.id, subsites.contains(id) else { return false } }
            if !words.isEmpty, !SearchMatcher.matchesWords(article, query: SearchQuery(text: words)) { return false }
            if !author.isEmpty {
                guard AuthorQueryResolver.matches(article.author, query: author) || AuthorQueryResolver.matches(article.taggedPerson, query: author)
                        || SearchMatcher.matchesWords(article, query: SearchQuery(text: author, mode: .title)) else { return false }
            }
            return !videoOnly || article.showsVideo
        }
    }

    /// Stories from every way, merged by address: a real headline replaces the one made of an
    /// address, an exact time replaces a day.
    actor Collector {
        private let filter: Filter
        private let onUpdate: (@Sendable (Progress) async -> Void)?
        private var byID: [String: Article] = [:]
        private var perDay: [CalendarDay: Int] = [:]
        private var listed: Set<String> = []
        private(set) var tiers: Set<Tier> = []
        private var isListed = false
        /// Every story ever given to `onUpdate`.
        private var given: Set<String> = []

        init(filter: Filter, onUpdate: (@Sendable (Progress) async -> Void)?) {
            self.filter = filter
            self.onUpdate = onUpdate
        }

        /// Everything seen, whether it fits or not.
        var seen: Set<String> { Set(byID.keys) }
        var articles: [Article] { byID.values.filter(filter.accepts).sorted { ($0.publishedAt, $0.id) > ($1.publishedAt, $1.id) } }
        func count(on day: CalendarDay) -> Int { perDay[day] ?? 0 }
        /// Stories that fit, dated to the day by the month's file alone.
        var unlisted: [Article] {
            articles.filter { $0.effectiveDatePrecision == .day && !listed.contains($0.id) && CalendarDay(containing: $0.publishedAt) >= ProTVArchiveService.firstSitemapMonth }
        }
        func remove(_ id: String) { byID[id] = nil }

        /// What fits now, and what was given before and no longer does.
        func found() -> (articles: [Article], dropped: Set<String>) {
            let articles = articles, ids = Set(articles.map(\.id))
            given.formUnion(ids)
            return (articles, given.subtracting(ids))
        }

        func report(day: CalendarDay?, note: String?) async {
            guard let onUpdate else { return }
            let (articles, dropped) = found()
            await onUpdate(Progress(articles: articles, day: day, note: note, isListed: isListed, dropped: dropped))
        }

        func add(_ batch: [Article], tier: Tier, day: CalendarDay?, note: String?) async {
            var isChanged = false
            if tier == .list { listed.formUnion(batch.map(\.id)) }
            for article in batch where article.source == .protv {
                if let known = byID[article.id] {
                    var merged = known.merged(with: article)
                    // The month's file still names what the site dropped.
                    if tier == .sitemap { merged.archivedCopyURL = known.archivedCopyURL }
                    if merged != known { isChanged = true }
                    byID[article.id] = merged
                } else {
                    byID[article.id] = article
                    if article.hasVerifiedDate { perDay[CalendarDay(containing: article.publishedAt), default: 0] += 1 }
                    isChanged = true
                }
                if filter.accepts(article) { tiers.insert(tier) }
            }
            if isChanged || note != nil { await report(day: day, note: note) }
        }

        func finishLists(isComplete: Bool, note: String) async {
            isListed = isComplete
            await report(day: nil, note: note)
        }
    }
}

extension ProTVRecovery.Report {
    mutating func add(_ other: ProTVRecovery.Report) {
        candidates += other.candidates
        checked += other.checked
        live += other.live
        copies += other.copies
        isAnswered = isAnswered || other.isAnswered
    }
}
