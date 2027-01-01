import Foundation

/// Gathering the headlines: which lists are read, in which order, and how far each got.
extension TitleArchive {
    /// One list to read to its end.
    struct Job: Sendable {
        enum Kind: Sendable {
            /// Sitemap files read together.
            case sitemaps(SitemapVolume)
            /// The outlet's numbered files, named by an index.
            case observator
            /// Pages of a section or of a REST list: from where `before` is (looked up once, near the
            /// listing's own estimate), else from the first, back to `until` or the last.
            case listing(ArchiveRoute.Listing, before: Date?, until: Date?)
            /// What the Wayback Machine saved in one year.
            case wayback(year: Int)
        }

        var key: String
        var source: NewsSource
        var label: String
        var kind: Kind
        /// Thousands of pages: read only on the charger. The rest is a few minutes for all outlets.
        var isLong: Bool
        /// When the list stopped growing, nil while it still does.
        var closed: Date?
        /// Pause after each request, beside the client's own pace.
        var pause: Duration = .zero
    }

    /// `waiting`: the site wants no more pages for now; the list goes on from there at its next turn.
    enum Outcome: Sendable, Equatable { case finished, stopped, refused, waiting }

    /// A site that asks for a longer pause than this (Știrile ProTV, most of the time) is come back
    /// to, and the lists of the others are read meanwhile.
    static let patience: TimeInterval = 5

    /// Lists that still grow are read again after a day.
    static let reread: TimeInterval = 24 * 3600
    static let finished = "gata"
    /// Agerpres has no list of its older stories, only sections of 15 a page: a year back.
    static let agerpresReach: TimeInterval = 365 * 24 * 3600
    static let firstWaybackYear = 2008

    // MARK: Plan

    /// Everything there is to read: Știrile ProTV whole, then the quick lists of the other outlets,
    /// then their long ones.
    static func jobs(now: Date) -> [Job] {
        func wayback(_ source: NewsSource) -> [Job] {
            let thisYear = CalendarDay(containing: now).year
            return (firstWaybackYear...max(firstWaybackYear, thisYear)).map { year in
                Job(key: "wayback-\(source.id)-\(year)", source: source, label: "Wayback Machine \(year)", kind: .wayback(year: year), isLong: true,
                    closed: CalendarDay(year: year, month: 12, day: 31).flatMap { $0.nextStart <= now ? $0.nextStart : nil }, pause: .seconds(4))
            }
        }
        func sitemaps(_ source: NewsSource, _ volumes: [SitemapVolume], pause: Duration = .zero) -> [Job] {
            volumes.map { volume in
                Job(key: "sitemap-\(source.id)-\(volume.first.year)-\(volume.first.month)", source: source, label: ArchiveSearchService.span(volume.first, volume.last),
                    kind: .sitemaps(volume), isLong: false, closed: volume.closedSince(now: now), pause: pause)
            }
        }

        var quick: [Job] = [], long: [Job] = []

        // Știrile ProTV: a file per month since 2017, before that the list of everything, back to 2008.
        var protv = sitemaps(.protv, ProTVArchiveService.sitemapVolumes(for: .allTime, now: now))
        let turn = ProTVArchiveService.firstSitemapMonth.start
        protv.append(Job(key: "lista-protv", source: .protv, label: "Ultimele știri", kind: .listing(.init(
            endpoints: { page in ProTVTimeline.url(page: page).map { [.init(url: $0, format: .html)] } ?? [] },
            pager: (.page, ProTVTimeline.path), fullPage: 40,
            estimate: { ProTVTimeline.estimate(before: $0, now: $1) }), before: turn, until: nil), isLong: true, closed: turn))
        protv += wayback(.protv)

        quick += sitemaps(.digi24, SitemapVolume.months(from: DateArchiveProvider.digi24FirstDay, period: .allTime, now: now) { DateArchiveProvider.digi24SitemapURL(for: $0) })
        quick.append(Job(key: "sitemap-observator", source: .observator, label: "arhiva", kind: .observator, isLong: false))
        // robots.txt asks for ten seconds between requests.
        quick += sitemaps(.kanald, ArchivePlanner.kanalDVolumes(for: .allTime, now: now), pause: .seconds(10))

        for month in SitemapVolume.months(from: CalendarDay.literal(2008, 1, 1), period: .allTime, now: now, url: { _ in URL(string: "https://hotnews.ro") }) {
            let window = WordPressSite.window(.customRange(from: month.first, to: month.last))
            long.append(Job(key: "luna-hotnews-\(month.first.year)-\(month.first.month)", source: .hotnews, label: ArchiveSearchService.span(month.first, month.last), kind: .listing(.init(
                endpoints: { page in
                    URL(string: "https://hotnews.ro/wp-json/wp/v2/posts?per_page=\(ArchiveSearchProvider.hotnewsPageSize)&page=\(page)&orderby=date&order=desc\(window)&_fields=date,date_gmt,link,title")
                        .map { [.init(url: $0, format: .wordpressJSON)] } ?? []
                }, fullPage: ArchiveSearchProvider.hotnewsPageSize), before: nil, until: nil), isLong: true, closed: month.closedSince(now: now)))
        }
        for section in DateArchiveProvider.agerpresSections {
            // Newer stories reach NewsRo through the feed.
            long.append(Job(key: "sectiune-agerpres-\(section)", source: .agerpres, label: section, kind: .listing(.init(
                endpoints: { page in DateArchiveProvider.agerpresSectionURL(section, page: page).map { [.init(url: $0, format: .html)] } ?? [] },
                fullPage: 5, agerpresSection: section), before: nil, until: now.addingTimeInterval(-agerpresReach)), isLong: true, closed: .distantPast))
        }
        for source in sources where source != .protv { long += wayback(source) }
        return protv + quick + long
    }

    /// Fast offline Știrile ProTV archive (2008–present) without crawling "Ultimele știri":
    /// monthly sitemaps for 2017–present (paced via `ProTVRequestPacer`) and Wayback Machine CDX
    /// for 2008–2016 (zero requests to `stirileprotv.ro`). Shares progress keys with `jobs(now:)`
    /// so runs are resumable and never duplicate work.
    static func protvFastOfflineJobs(now: Date) -> [Job] {
        let sitemaps = ProTVArchiveService.sitemapVolumes(for: .allTime, now: now).map { volume in
            Job(key: "sitemap-\(NewsSource.protv.id)-\(volume.first.year)-\(volume.first.month)", source: .protv,
                label: ArchiveSearchService.span(volume.first, volume.last), kind: .sitemaps(volume),
                isLong: false, closed: volume.closedSince(now: now))
        }
        let lastPreSitemapYear = ProTVArchiveService.firstSitemapMonth.year - 1
        let wayback = (firstWaybackYear...max(firstWaybackYear, lastPreSitemapYear)).map { year in
            Job(key: "wayback-\(NewsSource.protv.id)-\(year)", source: .protv, label: "Wayback Machine \(year)",
                kind: .wayback(year: year), isLong: false,
                closed: CalendarDay(year: year, month: 12, day: 31).flatMap { $0.nextStart <= now ? $0.nextStart : nil },
                pause: .seconds(4))
        }
        return sitemaps + wayback
    }

    /// The site a job asks, for leaving it alone after a refusal.
    private static func site(of job: Job) -> String {
        if case .wayback = job.kind { return "web.archive.org" }
        return job.source.id
    }

    func isDone(_ job: Job, now: Date) -> Bool {
        guard let progress = progress(job.key), progress.value == Self.finished else { return false }
        // A copy taken before the list was closed (plus a day of late edits) is still an open one.
        if let closed = job.closed, progress.at > closed.addingTimeInterval(24 * 3600) { return true }
        return now.timeIntervalSince(progress.at) < Self.reread
    }

    // MARK: Reading

    /// How long the site of this list wants to be left alone before its next page.
    private func turn(_ job: Job) async -> TimeInterval {
        if case .wayback = job.kind { return 0 }
        guard let url = URL(string: Self.base(job.source)) else { return 0 }
        return await client.expectedWait(for: url)
    }

    /// Reads one page at a time until cancelled.
    /// - Parameters:
    ///   - mayRun: whether a quick (false) or a long (true) list may be read right now.
    ///   - rounds: how often the plan is gone through (tests).
    public func build(rounds: Int = .max, mayRun: @Sendable (_ isLong: Bool) async -> Bool) async {
        defer { status.current = nil }
        for round in 0..<rounds {
            let now = Date.now, jobs = Self.jobs(now: now)
            let (isComplete, isHeldBack) = await runJobs(jobs, now: now, mayRun: mayRun)
            guard !Task.isCancelled else { return }
            guard round + 1 < rounds else { return }
            if isHeldBack {
                // The person searched: on with it soon after they finish.
                repeat { try? await Task.sleep(for: .seconds(30)) } while !(await mayRun(false)) && !Task.isCancelled
            } else {
                // What may not be read now is looked at again in a few minutes; a whole archive only
                // needs the newest lists, once in a while.
                try? await Task.sleep(for: .seconds(isComplete ? 3600 : 300))
            }
            guard !Task.isCancelled else { return }
        }
    }

    /// Builds the complete Știrile ProTV offline archive (2008–present) in one resumable pass:
    /// monthly sitemaps for 2017–present (paced via `ProTVRequestPacer`) and Wayback Machine CDX
    /// for 2008–2016 (zero requests to `stirileprotv.ro`), skipping "Ultimele știri".
    public func buildProTVOfflineArchive(now: Date = .now, mayRun: @Sendable () async -> Bool = { true }) async {
        defer { status.current = nil }
        let jobs = Self.protvFastOfflineJobs(now: now)
        _ = await runJobs(jobs, now: now) { _ in await mayRun() }
    }

    private func runJobs(_ jobs: [Job], now: Date, mayRun: @Sendable (_ isLong: Bool) async -> Bool) async -> (isComplete: Bool, isHeldBack: Bool) {
        status.total = jobs.count
        status.done = jobs.count { isDone($0, now: now) }
        var isComplete = true, isHeldBack = false
        var left = jobs.filter { !isDone($0, now: now) }
        while !left.isEmpty {
            guard !Task.isCancelled else { return (false, isHeldBack) }
            // The first list whose site may be asked now, a quick one if there is any.
            var waits: [String: TimeInterval] = [:], next: Int?
            for (index, job) in left.enumerated() {
                let site = Self.site(of: job)
                if waits[site] == nil { waits[site] = await turn(job) }
                guard waits[site, default: 0] <= Self.patience else { continue }
                if next == nil || !job.isLong { next = index }
                if !job.isLong { break }
            }
            guard let next else {
                status.current = "\(left[0].source.displayName), își așteaptă rândul"
                try? await Task.sleep(for: .seconds(waits.values.min() ?? Self.patience))
                continue
            }
            let job = left.remove(at: next), site = Self.site(of: job)
            guard pausedUntil[site].map({ $0 <= .now }) ?? true else { isComplete = false; continue }
            guard await mayRun(job.isLong) else {
                isComplete = false
                if !job.isLong { isHeldBack = true }
                continue
            }
            switch await read(job, mayRun: mayRun) {
            case .finished: status.done += 1
            case .stopped: isComplete = false
            case .waiting: left.insert(job, at: next)
            case .refused:
                isComplete = false
                pausedUntil[site] = Date.now.addingTimeInterval(1800)
            }
        }
        status.current = nil
        return (isComplete, isHeldBack)
    }

    func read(_ job: Job, mayRun: @Sendable (Bool) async -> Bool = { _ in true }) async -> Outcome {
        status.current = "\(job.source.displayName), \(job.label)"
        switch job.kind {
        case .sitemaps(let volume):
            var stories: [Story] = []
            for url in volume.urls {
                guard await mayRun(job.isLong) else { return .stopped }
                guard let found = await sitemap(url, volume: volume, source: job.source) else { return Task.isCancelled ? .stopped : .refused }
                stories += found
                try? await Task.sleep(for: job.pause)
            }
            guard !Task.isCancelled else { return .stopped }
            return await addGently(stories, source: job.source, progress: (job.key, Self.finished)) ? .finished : .stopped
        case .observator:
            return await readObservator(job, mayRun: mayRun)
        case .listing(let listing, let before, let until):
            return await readListing(job, listing, before: before, until: until, mayRun: mayRun)
        case .wayback(let year):
            return await readWayback(job, year: year, mayRun: mayRun)
        }
    }

    private func sitemap(_ url: URL, volume: SitemapVolume, source: NewsSource) async -> [Story]? {
        let data: Data
        do {
            data = try await client.data(from: url)
        } catch HTTPClient.HTTPError.status(let code) where code == 404 || code == 410 {
            return [] // The outlet has no such file.
        } catch {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        let began = ContinuousClock.now
        let stories = await Self.stories(sitemap: data, of: url, volume: volume, source: source)
        await rest(after: .now - began)
        return stories
    }

    /// Off the actor: a search never waits for a file to be read.
    @concurrent static func stories(sitemap data: Data, of url: URL, volume: SitemapVolume, source: NewsSource) async -> [Story]? {
        guard let plain = Gzip.isGzip(data) ? Gzip.decompress(data) : data else { return nil }
        let entries = SitemapParser.entries(plain, of: url)
        guard !entries.isEmpty else { return nil }
        return entries.compactMap { entry in
            guard isStory(entry.url, source: source) else { return nil }
            // As in `SitemapMatcher`: outside the file's own days the date is a later edit.
            let day = entry.date.map(CalendarDay.init(containing:))
            let isKnown = day.map { $0 >= volume.first && $0 <= volume.last } ?? false
            return Story(url: entry.url, title: entry.title, published: isKnown ? entry.date ?? volume.last.start : volume.last.start,
                         precision: isKnown ? .day : .unknown)
        }
    }

    /// A story's address, with a headline in it: at least three words.
    static func isStory(_ url: URL, source: NewsSource) -> Bool {
        guard url.host() != nil, DateArchiveProvider.isArticle(url, source: source), !ProTVArchiveService.isForeign(url) else { return false }
        let slug = url.deletingPathExtension().lastPathComponent
        return slug.split(whereSeparator: { $0 == "-" || $0 == "_" }).count { $0.contains { $0.isLetter } } >= 3
    }

    private func readObservator(_ job: Job, mayRun: @Sendable (Bool) async -> Bool) async -> Outcome {
        guard let index = try? await client.data(from: DateArchiveProvider.observatorIndex) else { return Task.isCancelled ? .stopped : .refused }
        let files = DateArchiveProvider.observatorArticleSitemaps(fromIndex: index)
        guard let first = files.first?.number, let last = files.last?.number else { return .refused }
        let today = CalendarDay(containing: .now), beginning = CalendarDay.literal(ArchiveDateFilter.earliestYear, 1, 1)
        for file in files {
            let key = "\(job.key)-\(file.number)"
            if file.number != last, progress(key) != nil { continue }
            guard await mayRun(job.isLong) else { return .stopped }
            // The first file gathers everything from before 2020 under later edit dates.
            let volume = file.number == first ? SitemapVolume(urls: [file.url], first: beginning, last: DateArchiveProvider.observatorFirstArchiveDay.adding(days: -1))
                : SitemapVolume(urls: [file.url], first: DateArchiveProvider.observatorFirstArchiveDay, last: today)
            guard let stories = await sitemap(file.url, volume: volume, source: job.source) else { return Task.isCancelled ? .stopped : .refused }
            guard await addGently(stories, source: job.source, progress: (key, Self.finished)) else { return .stopped }
        }
        add([], source: job.source, progress: (job.key, Self.finished))
        return .finished
    }

    private func readListing(_ job: Job, _ listing: ArchiveRoute.Listing, before: Date?, until: Date?, mayRun: @Sendable (Bool) async -> Bool) async -> Outcome {
        // New stories only push older ones to later pages, so going on from a page never skips any.
        let route = ArchiveRoute(label: job.label, kind: .listing(listing))
        var page = 1
        if let known = progress(job.key).flatMap({ Int($0.value) }) {
            page = known
        } else if let before {
            let client = client
            let start = await ArchivePageSeeker.seek(before: before, estimate: listing.estimate?(before, .now)) { page in
                guard let endpoint = listing.endpoints(page).first else { return .failed }
                do {
                    let data = try await client.data(from: endpoint.url)
                    guard let loaded = await ArchiveSearchService.parse(data, page: page, listing: listing, endpoint: endpoint, route: route, source: job.source),
                          let newest = loaded.newest, let oldest = loaded.oldest else { return page == 1 ? .failed : .beyondEnd }
                    return .span(.init(newest: newest, oldest: oldest, lastPage: loaded.lastPage))
                } catch HTTPClient.HTTPError.status(let code) where [404, 410].contains(code) {
                    return .beyondEnd
                } catch {
                    return .failed
                }
            }
            guard !Task.isCancelled else { return .stopped }
            page = start.page
        }
        while !Task.isCancelled, await mayRun(job.isLong) {
            guard await turn(job) <= Self.patience else {
                add([], source: job.source, progress: (job.key, String(page)))
                return .waiting
            }
            status.current = "\(job.source.displayName), \(job.label), pagina \(page)"
            guard let endpoint = listing.endpoints(page).first else { return .refused }
            let data: Data
            do {
                data = try await client.data(from: endpoint.url)
            } catch HTTPClient.HTTPError.status(let code) where [400, 404, 410].contains(code) && page > 1 {
                // Past the last page.
                add([], source: job.source, progress: (job.key, Self.finished))
                return .finished
            } catch {
                return Task.isCancelled ? .stopped : .refused
            }
            let began = ContinuousClock.now
            guard let loaded = await ArchiveSearchService.parse(data, page: page, listing: listing, endpoint: endpoint, route: route, source: job.source) else { return .refused }
            let isLast = !loaded.hasMore || until.map { limit in loaded.oldest.map { $0 < limit } ?? false } ?? false
            page += 1
            let stories = loaded.articles.map { Story(url: $0.url, title: $0.title, published: $0.publishedAt, precision: $0.hasVerifiedDate ? ($0.datePrecision ?? .minute) : .unknown) }
            add(stories, source: job.source, progress: (job.key, isLast ? Self.finished : String(page)))
            if isLast { return .finished }
            await rest(after: .now - began)
            try? await Task.sleep(for: job.pause)
        }
        return .stopped
    }

    private func readWayback(_ job: Job, year: Int, mayRun: @Sendable (Bool) async -> Bool) async -> Outcome {
        let domain = NewsSearchURL.domain(of: job.source)
        var resumeKey = progress(job.key).flatMap { $0.value == Self.finished ? nil : $0.value }
        while !Task.isCancelled, await mayRun(job.isLong) {
            guard let url = WaybackCatalog.url(domain: domain, year: year, resumeKey: resumeKey), let data = try? await wayback(url),
                  let page = WaybackCatalog.parse(data, source: job.source) else { return Task.isCancelled ? .stopped : .refused }
            // The same key again would go round in circles.
            let next = page.resumeKey == resumeKey ? nil : page.resumeKey
            guard await addGently(page.stories, source: job.source, progress: (job.key, next ?? Self.finished)) else { return .stopped }
            guard let next else { return .finished }
            resumeKey = next
            try? await Task.sleep(for: job.pause)
        }
        return .stopped
    }
}
