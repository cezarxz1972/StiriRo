import Foundation

/// How one outlet answered a date-archive request (shown on its chip and as a quiet note).
public enum SourceArchiveStatus: Sendable, Equatable {
    /// Still fetching.
    case loading
    case found(Int)
    /// Some articles arrived, then the outlet hit its time budget ("Reîncearcă" completes it).
    case partial(Int)
    case empty
    /// Unreachable, timed out or unreadable.
    case failed
    /// The site asks for a pause; what it gave before that, and until when NewsRo leaves it alone.
    case refused(String, found: Int)
    /// The outlet has no public archive for this day (e.g. before its archive starts).
    case unavailable(String)

    public var isFailure: Bool {
        switch self {
        case .failed, .partial, .refused: true
        default: false
        }
    }
}

/// Every article of one Bucharest calendar day across the selected outlets.
public struct DateArchiveResult: Sendable {
    public var day: CalendarDay
    public var articles: [Article] = []
    public var statuses: [NewsSource: SourceArchiveStatus] = [:]
    /// See `DateArchiveUpdate.dropped`.
    public var dropped: Set<String> = []

    public init(day: CalendarDay) { self.day = day }
}

/// One outlet's progress (every batch it finds, then its final status).
public struct DateArchiveUpdate: Sendable {
    public var source: NewsSource
    /// Everything this outlet found so far (strictly within the day, deduplicated).
    public var articles: [Article]
    public var status: SourceArchiveStatus
    /// What is being read right now ("pagina 10118"), for the progress line.
    public var note: String?
    /// Stories that do not belong to the day after all: their own page says another one, or the site
    /// no longer has them. Whoever took them from an earlier batch or from the index lets them go.
    public var dropped: Set<String> = []
}

/// Fetches all outlets' archives for one day concurrently, each in its own task with a strict
/// budget (12 s; longer for Știrile ProTV and Agerpres, which ask for a slow pace). One slow or failing outlet never delays the others, a timeout keeps what
/// already arrived (`.partial`), and cancelling the calling task (new date, Esc, leaving
/// search) cancels every request in flight. Tiers per outlet (see `DateArchiveSources`):
///
/// | Outlet     | Tier 1 (native)                         | Tier 2 (sitemap / listing)                         |
/// |------------|------------------------------------------|----------------------------------------------------|
/// | HotNews    | WordPress REST date window (paged)       | per-day sitemap                                   |
/// | Digi24     | news sitemap (last 2 days)               | monthly sitemap                                   |
/// | ProTV      | "Ultimele știri", opened at the day      | monthly sitemap (2017 on), then saved copies      |
/// | Observator | news sitemap (last 36 h)                 | numbered sitemaps, binary search, then pages      |
/// | Agerpres   | weekday digest `/stirile-zilei/<n>`      | section listings, interpolation search on pages   |
/// | Kanal D    | news sitemap (last 36 h)                 | yearly / per-section sitemaps, then pages         |
///
/// Tier 3 (the local SQLite archive) is merged by the caller. A past day an outlet gave whole is
/// remembered (`ArticleStore.archivedDay`): opened again, it comes from the index, without a request.
/// Știrile ProTV has its own reader (`ProTVArchive`), with more time: its stories stream in at once,
/// and what takes longer is only the search for copies of the ones it dropped.
///
/// Memory: a parsed monthly sitemap is a few thousand small entries; at most four are kept
/// (10 minutes) so stepping day by day does not download the same month again. Observator
/// sitemap start dates and the Agerpres page anchors are a few numbers.
public actor DateArchiveService {
    let client: any HTTPFetching
    /// Story pages, one a second after a first handful.
    let pages: PacedFetcher
    private let perSourceTimeout: Duration
    /// Closed months and years kept on disk (shared with the archive search); nil in tests.
    private let sitemaps: SitemapDiskCache?
    let store: ArticleStore?
    private let protv: ProTVArchive
    private let protvTimeout: Duration
    private var sitemapCache: [(url: URL, loaded: Date, entries: [SitemapEntry], validators: HTTPValidators)] = []
    /// A day older than this no longer changes.
    static let settledAfter = 3
    private var observatorFiles: [(number: Int, url: URL)] = []
    private var observatorStarts: [URL: Date] = [:]
    /// Agerpres listing pages seen: section → [(page, median day)].
    private var agerpresAnchors: [String: [(page: Int, day: CalendarDay)]] = [:]
    /// The first page known to be past a section's end.
    private var agerpresEnds: [String: Int] = [:]

    /// - Parameters:
    ///   - store: keeps what is found, and which days are complete; nil in tests.
    ///   - protv: the Știrile ProTV reader; by default one that uses `client`.
    ///   - protvTimeout: covers the pauses that site asks for; every request has a limit of its own.
    public init(client: any HTTPFetching = HTTPClient(timeout: 10), perSourceTimeout: Duration = .seconds(12), sitemaps: SitemapDiskCache? = nil,
                store: ArticleStore? = nil, protv: ProTVArchive? = nil, protvTimeout: Duration = .seconds(480)) {
        self.client = client
        pages = PacedFetcher(client: client, burst: 8)
        self.sitemaps = sitemaps
        self.perSourceTimeout = perSourceTimeout
        self.store = store
        self.protv = protv ?? ProTVArchive(client: client, sitemaps: sitemaps)
        self.protvTimeout = protvTimeout
    }

    /// - Parameter isFresh: ask the outlets even for a day already known whole ("Reîncearcă").
    public func articles(on day: CalendarDay, sources: [NewsSource] = NewsSource.allCases, isFresh: Bool = false, now: Date = .now,
                         onUpdate: (@Sendable (DateArchiveUpdate) async -> Void)? = nil) async -> DateArchiveResult {
        var result = DateArchiveResult(day: day)
        let today = CalendarDay(containing: now)
        guard day <= today else {
            for source in sources { result.statuses[source] = .unavailable("data este în viitor") }
            return result
        }
        let store = store
        let isPast = day < today.adding(days: -Self.settledAfter)
        let outcomes = await withTaskGroup(of: (NewsSource, [Article], SourceArchiveStatus, Set<String>).self) { group in
            for source in sources {
                group.addTask {
                    if isPast, !isFresh, let known = await store?.archivedDay(day, source: source, now: now) {
                        let status = SourceArchiveStatus.found(known.count)
                        await onUpdate?(DateArchiveUpdate(source: source, articles: known, status: status))
                        return (source, known, status, [])
                    }
                    let box = PartialArticles(day: day, source: source, onUpdate: onUpdate)
                    let note = await withTimeout(self.timeout(for: source)) { await self.fetch(source, day: day, now: now, into: box) }
                    let articles = await box.articles, dropped = await box.dropped
                    var status: SourceArchiveStatus
                    switch note {
                    case nil:   // timed out
                        status = articles.isEmpty ? .failed : await box.isListed ? .found(articles.count) : .partial(articles.count)
                    case .some(nil): status = articles.isEmpty ? .empty : .found(articles.count)
                    case .some(.some(let explained)):
                        status = articles.isEmpty ? explained : (explained == .failed ? .partial(articles.count) : .found(articles.count))
                    }
                    if status.isFailure, let reason = await self.client.refusal(for: Self.archivePage(of: source)) { status = .refused(reason, found: articles.count) }
                    await onUpdate?(DateArchiveUpdate(source: source, articles: articles, status: status, dropped: dropped))
                    if let store, !articles.isEmpty {
                        await store.storeDayArchive(articles)
                        if isPast, case .found = status { await store.recordArchiveDay(day, source: source, now: now) }
                    }
                    return (source, articles, status, dropped)
                }
            }
            var all: [(NewsSource, [Article], SourceArchiveStatus, Set<String>)] = []
            for await outcome in group { all.append(outcome) }
            return all
        }
        for (source, articles, status, dropped) in outcomes {
            result.articles += articles
            result.dropped.formUnion(dropped)
            result.statuses[source] = status
        }
        result.articles = SearchMatcher.merge(local: [], remote: result.articles)
            .sorted { ($0.publishedAt, $0.id) > ($1.publishedAt, $1.id) }
        return result
    }

    /// Where a day takes many pages: stirileprotv.ro allows a number of them in a few minutes,
    /// agerpres.ro wants a second between them (some thirty for a day, in all its sections), and the
    /// files of Observator and Kanal D leave stories whose own page has to be opened (`confirm`).
    private nonisolated func timeout(for source: NewsSource) -> Duration {
        switch source {
        case .protv: max(protvTimeout, perSourceTimeout)
        case .agerpres, .observator, .kanald: perSourceTimeout * 6
        default: perSourceTimeout
        }
    }

    /// A page of the kind a day is read from: the news of stirileprotv.ro stay open while its
    /// archive rests.
    private static func archivePage(of source: NewsSource) -> URL {
        source == .protv ? ProTVTimeline.url(page: 2) ?? source.homepageURL : source.homepageURL
    }

    /// nil = finished normally; a status explains an empty (or failed) answer.
    private func fetch(_ source: NewsSource, day: CalendarDay, now: Date, into box: PartialArticles) async -> SourceArchiveStatus? {
        switch source {
        case .hotnews: return await hotNews(day, into: box)
        case .digi24:
            guard day >= DateArchiveProvider.digi24FirstDay else { return .unavailable("arhiva publică începe în septembrie 2012") }
            var urls: [URL] = []
            if DateArchiveProvider.isRecent(day, now: now) { urls.append(DateArchiveProvider.digi24NewsSitemap) }
            urls += [DateArchiveProvider.digi24SitemapURL(for: day)].compactMap { $0 }
            return await sitemapDay(urls, day: day, source: .digi24, needsAll: !DateArchiveProvider.isRecent(day, now: now), into: box)
        case .protv:
            guard day >= ProTVTimeline.firstDay else { return .unavailable("arhiva publică începe în iulie 2008") }
            let result = await protv.fetchProTVArticles(forDateRange: day...day, now: now) { progress in
                await box.add(progress.articles, note: progress.note, isListed: progress.isListed, dropped: progress.dropped)
            }
            await box.add(result.articles, dropped: result.dropped)
            return result.isComplete ? nil : .failed
        case .kanald:
            guard day >= CalendarDay.literal(2017, 1, 1) else { return .unavailable("arhiva publică începe în 2017") }
            return await sitemapDay(DateArchiveProvider.kanalDSitemapURLs(for: day, now: now), day: day, source: .kanald,
                                    needsAll: !DateArchiveProvider.isRecent(day, now: now), into: box)
        case .observator: return await observator(day, now: now, into: box)
        case .agerpres: return await agerpres(day, now: now, into: box)
        default: return await custom(source, day: day, now: now, into: box)
        }
    }

    // MARK: Custom sources

    /// WordPress custom sources: the REST date window (like HotNews). Others: the feed itself
    /// when the day is recent (feeds hold the last day or two); older days come from the local
    /// archive merged by the caller, so they are never reported as failing.
    private func custom(_ source: NewsSource, day: CalendarDay, now: Date, into box: PartialArticles) async -> SourceArchiveStatus? {
        let client = client
        var worked = false
        if source.isWordPress {
            for page in 1...5 {
                guard !Task.isCancelled, let url = WordPressSite(source.homepageURL).dayURL(day, page: page) else { break }
                guard let data = try? await client.data(from: url) else { break }
                worked = true
                let batch = WordPressPostsParser.articles(from: data, source: source)
                await box.add(batch)
                if batch.count < 100 { break }
            }
        }
        if !worked || DateArchiveProvider.isRecent(day, now: now), case .rss(let feed) = source.feedKind,
           let data = try? await client.data(from: feed) {
            worked = true
            await box.add(CustomFeedParser.articles(from: data, source: source))
        }
        if worked { return nil }
        return source.isWordPress ? .failed : .unavailable("sursa nu are arhivă publică pe zile")
    }

    // MARK: HotNews (WordPress date window, then the per-day sitemap)

    private func hotNews(_ day: CalendarDay, into box: PartialArticles) async -> SourceArchiveStatus? {
        let client = client
        // Tier 2 runs alongside: one small request that lists every URL of the day.
        async let daySitemap = Self.hotNewsDaySitemap(day, client: client)
        var restWorked = false
        let perPage = 100
        for page in 1...5 {
            guard !Task.isCancelled, let url = DateArchiveProvider.hotNewsLightURL(for: day, page: page, perPage: perPage) else { break }
            // WordPress answers 400 past the last page; earlier pages already count.
            guard let data = try? await client.data(from: url) else { break }
            restWorked = true
            let batch = WordPressPostsParser.articles(from: data, source: .hotnews)
            await box.add(batch)
            if batch.count < perPage { break }
        }
        if let entries = await daySitemap {
            await box.add(DateArchiveProvider.daySitemapArticles(from: entries, day: day, source: .hotnews))
            return nil
        }
        return restWorked ? nil : .failed
    }

    @concurrent private nonisolated static func hotNewsDaySitemap(_ day: CalendarDay, client: any HTTPFetching) async -> [SitemapEntry]? {
        guard let url = DateArchiveProvider.hotNewsDaySitemapURL(for: day) else { return nil }
        guard case .entries(let entries, _) = await download(url, validators: nil, client: client) else { return nil }
        return entries
    }

    // MARK: Sitemaps (Digi24, Kanal D)

    /// - Parameter needsAll: a day with a file missing is not whole ("Reîncearcă" completes it). The
    ///   last days are in the news sitemap as well, so any file will do.
    private func sitemapDay(_ urls: [URL], day: CalendarDay, source: NewsSource, needsAll: Bool, into box: PartialArticles) async -> SourceArchiveStatus? {
        var loaded = 0, doubtful: [Article] = []
        // Up to four files at once (Kanal D's current year has one per section).
        await withTaskGroup(of: [SitemapEntry]?.self) { group in
            var queue = urls.makeIterator()
            func addNext() {
                guard let url = queue.next() else { return }
                group.addTask { await self.sitemap(url) }
            }
            for _ in 0..<4 { addNext() }
            while let entries = await group.next() {
                if let entries {
                    loaded += 1
                    let listed = DateArchiveProvider.listedDay(from: entries, day: day, source: source)
                    await box.add(listed.sure)
                    doubtful += listed.doubtful
                }
                if Task.isCancelled { group.cancelAll(); break }
                addNext()
            }
        }
        guard loaded > 0 else { return .failed }
        let isSettled = await confirm(doubtful, on: day, source: source, into: box)
        return isSettled && loaded >= (needsAll ? urls.count : 1) ? nil : .failed
    }

    private func sitemap(_ url: URL) async -> [SitemapEntry]? {
        let now = Date.now
        // Fresh for 10 minutes: long enough for day-by-day stepping, short enough for today's
        // files. After that the copy is revalidated, and a 304 keeps it without parsing again.
        let cached = sitemapCache.first { $0.url == url }
        if let cached, now.timeIntervalSince(cached.loaded) <= 600 { return cached.entries }
        let entries: [SitemapEntry], validators: HTTPValidators
        switch await Self.download(url, validators: cached?.validators, client: client) {
        case .unchanged:
            guard let cached else { return nil }
            (entries, validators) = (cached.entries, cached.validators)
        case .entries(let fresh, let newValidators): (entries, validators) = (fresh, newValidators)
        case .failed: return nil
        }
        sitemapCache.removeAll { $0.url == url }
        sitemapCache.append((url, now, entries, validators))
        if sitemapCache.count > 4 { sitemapCache.removeFirst() }
        return entries
    }

    private enum SitemapDownload: Sendable {
        case entries([SitemapEntry], HTTPValidators)
        case unchanged
        case failed
    }

    /// Download, gunzip and scan off the actor so outlets parse in parallel.
    @concurrent private nonisolated static func download(_ url: URL, validators: HTTPValidators?,
                                                         client: any HTTPFetching) async -> SitemapDownload {
        guard let response = try? await client.get(url, validators: validators, policy: .standard) else { return .failed }
        guard case .data(var data, let newValidators) = response else { return .unchanged }
        if Gzip.isGzip(data) {
            guard let inflated = Gzip.decompress(data) else { return .failed }
            data = inflated
        }
        let entries = SitemapParser.entries(data, of: url)
        return entries.isEmpty ? .failed : .entries(entries, newValidators)
    }

    // MARK: Observator (news sitemap, then binary search over numbered sitemaps)

    private func observator(_ day: CalendarDay, now: Date, into box: PartialArticles) async -> SourceArchiveStatus? {
        guard day >= DateArchiveProvider.observatorFirstArchiveDay else {
            return .unavailable("arhiva publică începe în 2020")
        }
        var loaded = false, isWhole = true
        if DateArchiveProvider.isRecent(day, now: now), let entries = await sitemap(DateArchiveProvider.observatorNewsSitemap) {
            loaded = true
            await box.add(DateArchiveProvider.articles(from: entries, day: day, source: .observator))
        }
        if observatorFiles.isEmpty, let data = try? await client.data(from: DateArchiveProvider.observatorIndex) {
            observatorFiles = DateArchiveProvider.observatorArticleSitemaps(fromIndex: data)
        }
        let files = observatorFiles
        guard !files.isEmpty else { return loaded ? nil : .failed }

        // Binary search with cheap 16 KB probes of each file's first entries.
        var low = 0, high = files.count - 1, chosen = 0
        while low <= high {
            guard !Task.isCancelled else { return loaded ? nil : .failed }
            let mid = (low + high) / 2
            guard let start = await observatorStart(files[mid].url) else { return loaded ? nil : .failed }
            if start < day.nextStart {
                chosen = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        var candidates = [chosen]
        // The day may begin in the previous file (its start is a median, give it 6 hours).
        if let start = observatorStarts[files[chosen].url], start > day.start.addingTimeInterval(-6 * 3600), chosen > 0 {
            candidates.insert(chosen - 1, at: 0)
        }
        var entries: [SitemapEntry] = []
        for index in candidates {
            guard let file = await sitemap(files[index].url) else {
                isWhole = false
                continue
            }
            loaded = true
            entries += file
        }
        let listed = DateArchiveProvider.listedDay(from: entries, day: day, source: .observator)
        await box.add(listed.sure)
        let isSettled = await confirm(listed.doubtful, on: day, source: .observator, into: box)
        return loaded && isWhole && isSettled ? nil : .failed
    }

    private func observatorStart(_ url: URL) async -> Date? {
        if let known = observatorStarts[url] { return known }
        guard let data = try? await client.prefix(url, maxBytes: 16_384) else { return nil }
        guard let start = DateArchiveProvider.representativeStart(of: SitemapParser.entries(data)) else { return nil }
        observatorStarts[url] = start
        return start
    }

    // MARK: Agerpres (weekday digest, then section listings)

    private func agerpres(_ day: CalendarDay, now: Date, into box: PartialArticles) async -> SourceArchiveStatus? {
        guard day >= DateArchiveProvider.agerpresFirstDay else { return .unavailable("arhiva publică începe în decembrie 2017") }
        if !day.isWeekend, let digest = await agerpresDigest(day) { await box.add(digest) }
        // Section listings complete the digest (and cover weekends and holidays).
        let today = CalendarDay(containing: now)
        let sections = DateArchiveProvider.agerpresSections
        let results = await withTaskGroup(of: [Article]?.self) { group in
            for section in sections {
                group.addTask { await self.agerpresSection(section, day: day, today: today) }
            }
            var all: [[Article]?] = []
            for await result in group {
                if let result { await box.add(result) }
                all.append(result)
            }
            return all
        }
        // A section that did not answer leaves the day incomplete ("Reîncearcă").
        return results.contains { $0 == nil } ? .failed : nil
    }

    /// nil = unreachable; [] = no digest that day.
    private func agerpresDigest(_ day: CalendarDay) async -> [Article]? {
        var number = DateArchiveProvider.agerpresEstimate(for: day)
        var tried = Set<Int>()
        for _ in 0..<6 {
            guard !Task.isCancelled, tried.insert(number).inserted,
                  let url = DateArchiveProvider.agerpresDigestURL(number: number) else { break }
            guard let data = try? await client.data(from: url) else { return nil }
            let html = String(decoding: data, as: UTF8.self)
            guard let covered = DateArchiveProvider.agerpresDigestDay(html: html) else {
                // A number that was never used (601): the next one, then the one before.
                guard let next = [number + 1, number - 1, number + 2].first(where: { $0 > 0 && !tried.contains($0) }), tried.count < 4 else { return nil }
                number = next
                continue
            }
            if covered == day { return DateArchiveProvider.agerpresArticles(html: html, day: day) }
            let correction = DateArchiveProvider.weekdaysBetween(covered, day)
            // Holidays have no digest: neighbours on both sides mean there is none for this day.
            if correction == 0 || tried.contains(number + correction) { return [] }
            number = max(1, number + correction)
        }
        return []
    }

    /// Interpolation search over `/<section>/<page>` (newest first) for the pages showing `day`,
    /// then the neighbouring pages while they still show it. At most ~11 requests per section.
    /// nil = the day's place was not found (unreachable, or too many tries); [] = no story that day.
    private func agerpresSection(_ section: String, day: CalendarDay, today: CalendarDay) async -> [Article]? {
        var observed = agerpresAnchors[section] ?? []
        var end = agerpresEnds[section]
        var low = 1, high = (end ?? 20_001) - 1
        // Earlier observations narrow the bounds.
        for anchor in observed {
            if anchor.day > day { low = max(low, anchor.page + 1) } else if anchor.day < day { high = min(high, anchor.page - 1) }
        }
        var hit: (page: Int, items: [(day: CalendarDay, article: Article)])?
        var isSettled = false
        for _ in 0..<10 {
            guard !Task.isCancelled else { break }
            guard low <= high else { isSettled = true; break }
            var page = DateArchiveProvider.nextListingPage(target: day, today: today, observed: observed,
                                                           pagesPerDay: DateArchiveProvider.agerpresPagesPerDay(section),
                                                           bounds: low...high)
            // Up against the end of the list, which holds no dates to go by: halfway.
            if let end, page == high, page == end - 1, low < high { page = (low + high + 1) / 2 }
            // "404": the site has no such section, and asking again will not bring it.
            guard let url = DateArchiveProvider.agerpresSectionURL(section, page: page) else { return [] }
            let answer: Data
            do { answer = try await client.data(from: url) } catch {
                if HTTPClient.isGone(error) { return [] }
                break
            }
            let items = Self.agerpresItems(answer, section: section)
            guard let median = DateArchiveProvider.medianDay(items.map(\.day)), median >= DateArchiveProvider.agerpresFirstDay else {
                end = page
                high = page - 1
                continue
            }
            observed.append((page, median))
            if items.contains(where: { $0.day == day }) {
                hit = (page, items)
                break
            }
            if median > day { low = page + 1 } else { high = page - 1 }
        }
        agerpresAnchors[section] = Array(observed.suffix(24))
        agerpresEnds[section] = end
        guard let hit else { return isSettled || low > high ? [] : nil }
        var articles = hit.items.filter { $0.day == day }.map(\.article)
        // Newer pages (lower numbers) while the day continues at their bottom, older ones while
        // it continues at their top.
        for (step, limit) in [(-1, 3), (1, 3)] {
            var page = hit.page + step
            for _ in 0..<limit {
                guard page >= 1, !Task.isCancelled, let items = await agerpresPage(section, page: page) else { break }
                let matching = items.filter { $0.day == day }.map(\.article)
                guard !matching.isEmpty else { break }
                articles += matching
                page += step
            }
        }
        return articles
    }

    private func agerpresPage(_ section: String, page: Int) async -> [(day: CalendarDay, article: Article)]? {
        guard let url = DateArchiveProvider.agerpresSectionURL(section, page: page),
              let data = try? await client.data(from: url) else { return nil }
        return Self.agerpresItems(data, section: section)
    }

    private static func agerpresItems(_ data: Data, section: String) -> [(day: CalendarDay, article: Article)] {
        DateArchiveProvider.agerpresListing(html: String(decoding: data, as: UTF8.self), section: section)
    }
}

/// What one outlet found so far, kept outside its task so a timeout keeps the partial answer.
actor PartialArticles {
    let day: CalendarDay
    let source: NewsSource
    let onUpdate: (@Sendable (DateArchiveUpdate) async -> Void)?
    private var byID: [String: Article] = [:]
    private var order: [String] = []
    private(set) var isListed = false
    private(set) var dropped: Set<String> = []

    init(day: CalendarDay, source: NewsSource, onUpdate: (@Sendable (DateArchiveUpdate) async -> Void)?) {
        self.day = day
        self.source = source
        self.onUpdate = onUpdate
    }

    var articles: [Article] { order.compactMap { byID[$0] } }

    /// Strict day filter, then merge: a real title (REST, news sitemap) replaces a slug one.
    /// - Parameters:
    ///   - isListed: the outlet's own lists were read to the end.
    ///   - dropped: stories of earlier batches that are not of this day after all.
    func add(_ batch: [Article], note: String? = nil, isListed: Bool = false, dropped: Set<String> = []) async {
        if isListed { self.isListed = true }
        let strict = DateArchiveProvider.filter(batch, to: day)
        let isNews = !dropped.isSubset(of: self.dropped)
        guard !strict.isEmpty || note != nil || isNews else { return }
        if isNews {
            self.dropped.formUnion(dropped)
            order.removeAll(where: dropped.contains)
            for id in dropped { byID[id] = nil }
        }
        self.dropped.subtract(strict.map(\.id))
        for article in strict {
            if let existing = byID[article.id] {
                byID[article.id] = existing.merged(with: article)
            } else {
                order.append(article.id)
                byID[article.id] = article
            }
        }
        await onUpdate?(DateArchiveUpdate(source: source, articles: articles, status: .loading, note: note, dropped: dropped))
    }
}
