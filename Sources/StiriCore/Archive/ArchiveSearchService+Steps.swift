import Foundation

/// Reading an outlet's archive one step at a time (see `ArchivePlanner` for the routes).
extension ArchiveSearchService {
    /// One listing page as read.
    struct LoadedPage: Sendable {
        var articles: [Article]
        /// More pages follow this one.
        var hasMore: Bool
        var lastPage: Int?
        var endpoint: Int

        /// Dates of all its stories, in the order of the page (newest first).
        var dates: [Date]

        /// The oldest story of the page. Listings now and then pin or re-date one story, so the
        /// extreme of the last three counts, not the page's last line.
        var oldest: Date? { dates.suffix(3).max() }
        var newest: Date? { dates.prefix(3).min() }
    }

    enum PageOutcome: Sendable {
        case page(LoadedPage)
        /// No such listing, or past its last page.
        case missing
        case failed(String)
    }

    /// Most requests one step may spend on addresses that turn out not to exist.
    private static let maxRoutesPerStep = 4

    /// Reads the next page of the outlet's archive for this search. Stories outside the period are
    /// left out; stories whose date the listing does not print are kept as unknown (their own page
    /// decides). Nothing is ever dated "now".
    public func step(source: NewsSource, query: SearchQuery, cursor start: ArchiveCursor, deep: Bool = false,
                     hints: ArchiveHints = ArchiveHints(), now: Date = .now) async -> ArchiveStep {
        var cursor = start
        // Custom sources without a live search are searched locally (index + latest feed items):
        // an empty, complete answer instead of a failure.
        guard ArchiveSearchProvider.hasRemoteSearch(source), let plan = await plan(source: source, query: query, hints: hints, now: now) else {
            return ArchiveStep(articles: ArchiveSearchProvider.hasRemoteSearch(source) ? nil : [], cursor: cursor,
                               state: ArchiveSearchProvider.hasRemoteSearch(source) ? .failed(Self.noAnswer) : .complete)
        }
        while cursor.positions.count < plan.routes.count { cursor.positions.append(ArchiveCursor.Position()) }

        var didRead = false, pause: String?
        for _ in 0..<Self.maxRoutesPerStep {
            guard !Task.isCancelled, let index = await ready(cursor.next(in: plan, deep: deep), cursor: cursor, plan: plan, deep: deep, period: query.period, now: now) else { break }
            if Self.neverWaits, let until = await turn(for: plan.routes[index], position: cursor.positions[index], period: query.period, now: now) {
                pause = ArchiveProgress.paused(until: until)
                break
            }
            didRead = true
            let route = plan.routes[index]
            switch await read(route, source: source, query: query, position: &cursor.positions[index], now: now) {
            case .failure(let reason):
                return ArchiveStep(articles: nil, cursor: cursor, state: .failed(reason), note: nil)
            case .success(let result):
                cursor.positions[index].found += result.articles.count
                cursor.positions[index].reads += 1
                // An address that does not exist is no result of its own: the next one is tried.
                if result.wasMissing { continue }
                return ArchiveStep(articles: result.articles, cursor: cursor, state: state(of: cursor, plan: plan), note: result.note)
            }
        }
        return ArchiveStep(articles: [], cursor: cursor, state: state(of: cursor, plan: plan), note: pause, didRead: didRead)
    }

    /// When the route's next page would get its turn, nil when that is now. Finding where a period
    /// begins takes several pages at once, so it needs room for them.
    private func turn(for route: ArchiveRoute, position: ArchiveCursor.Position, period: ArchiveDateFilter, now: Date) async -> Date? {
        guard case .listing(let listing) = route.kind, let url = listing.endpoints(position.page).first?.url else { return nil }
        let client = client
        let room = (route.before != nil || period.isPast(now: now)) && !position.isSeeked ? Self.seekRoom : 0
        let wait = await PacedFetcher.$leftFree.withValue(PacedFetcher.leftFree + room) { await client.expectedWait(for: url) }
        return wait > PacedFetcher.noticeableWait ? .now.addingTimeInterval(wait) : nil
    }

    /// While the site must be left alone for a while, a route that asks nothing of its pages (the
    /// sitemaps, mostly on disk already) goes first, so the wait is not spent looking at nothing.
    private func ready(_ index: Int?, cursor: ArchiveCursor, plan: ArchivePlan, deep: Bool, period: ArchiveDateFilter, now: Date) async -> Int? {
        guard let index, await turn(for: plan.routes[index], position: cursor.positions[index], period: period, now: now) != nil else { return index }
        return plan.routes.indices.first { other in
            guard !cursor.positions[other].isDone, deep || !plan.routes[other].isDeep, case .sitemaps = plan.routes[other].kind else { return false }
            return true
        } ?? index
    }

    /// Something is left to read, at whatever depth.
    private func state(of cursor: ArchiveCursor, plan: ArchivePlan) -> SourceHarvestState {
        cursor.next(in: plan, deep: true) == nil ? .complete : .hasMore
    }

    /// Page `page` of the outlet's first route (tests, diagnostics). nil = failed.
    public func fetchPage(source: NewsSource, query: String, page: Int, mode: SearchQuery.MatchMode = .all) async -> [Article]? {
        await step(source: source, query: SearchQuery(text: query, mode: mode), cursor: ArchiveCursor(page: page)).articles
    }

    private struct Reading {
        var articles: [Article]
        var note: String?
        var wasMissing = false
    }

    private enum ReadingResult {
        case success(Reading)
        case failure(String)
    }

    private func read(_ route: ArchiveRoute, source: NewsSource, query: SearchQuery, position: inout ArchiveCursor.Position, now: Date) async -> ReadingResult {
        switch route.kind {
        case .listing(let listing):
            return await readListing(listing, route: route, source: source, period: query.period, position: &position, now: now)
        case .sitemaps(let volumes, let perPage):
            return await readSitemaps(volumes, perPage: perPage, route: route, source: source, period: query.period, position: &position, now: now)
        case .observatorSitemaps:
            guard let volumes = await observatorArchive(now: now) else { return .failure(Self.noAnswer) }
            let wanted = volumes.filter { query.period.overlaps($0.first, $0.last) }
            return await readSitemaps(wanted, perPage: 2, route: route, source: source, period: query.period, position: &position, now: now)
        }
    }

    // MARK: Listings

    private func readListing(_ listing: ArchiveRoute.Listing, route: ArchiveRoute, source: NewsSource, period: ArchiveDateFilter,
                             position: inout ArchiveCursor.Position, now: Date) async -> ReadingResult {
        // Where the period starts, when the first pages are all newer.
        if let end = route.before ?? (period.isPast(now: now) ? period.end : nil), !position.isSeeked {
            let endpoint = position.endpoint
            if !(listing.endpoints(1)[safe: endpoint ?? 0]?.isDateFiltered ?? false) {
                let estimate = listing.estimate?(end, now) ?? listing.pagesPerDay.map { pace in
                    1 + Int(Double(DateArchiveProvider.daysBetween(CalendarDay(containing: end), CalendarDay(containing: now))) * pace)
                }
                let result = await ArchivePageSeeker.seek(before: end, estimate: estimate) { page in
                    switch await self.load(page, of: listing, route: route, source: source, endpoint: endpoint) {
                    case .missing: return .beyondEnd
                    case .failed: return .failed
                    case .page(let loaded):
                        guard let newest = loaded.newest, let oldest = loaded.oldest else { return page == 1 ? .failed : .beyondEnd }
                        return .span(.init(newest: newest, oldest: oldest, lastPage: loaded.lastPage))
                    }
                }
                guard !Task.isCancelled else { return .failure(FetchOutcome.cancelledReason) }
                position.isSeeked = true
                position.page = max(position.page, result.page)
                if !result.reachesPeriod {
                    position.isDone = true
                    position.isMissing = !result.exists
                    return .success(Reading(articles: [], note: nil))
                }
            }
        }
        var found: [Article] = []
        let first = position.page
        for _ in 0..<listing.pagesPerStep {
            guard !position.isDone, !Task.isCancelled else { break }
            let page = position.page
            if Self.neverWaits, page > first, await turn(for: route, position: position, period: period, now: now) != nil { break }
            switch await load(page, of: listing, route: route, source: source, endpoint: position.endpoint) {
            case .failed(let reason):
                // What the earlier pages of this step gave is kept; this page is asked for again next time.
                guard page > first else { return .failure(reason) }
                return .success(Reading(articles: found, note: note(route, first, page - 1)))
            case .missing:
                position.isDone = true
                position.isMissing = page == 1
                return .success(Reading(articles: found, wasMissing: page == 1))
            case .page(let loaded):
                position.endpoint = loaded.endpoint
                position.page = page + 1
                // Everything from here on is older than the period.
                let isPastPeriod = if let start = period.start, let newest = loaded.dates.suffix(3).max() { newest < start } else { false }
                if !loaded.hasMore || isPastPeriod { position.isDone = true }
                found += loaded.articles.filter { article in
                    guard period != .allTime, article.hasVerifiedDate else { return true }
                    return period.contains(article.publishedAt)
                }
            }
        }
        return .success(Reading(articles: found, note: note(route, first, position.page - 1)))
    }

    /// "pagina 4", "arhiva video, paginile 4–6"
    private func note(_ route: ArchiveRoute, _ first: Int, _ last: Int) -> String {
        guard case .listing(let listing) = route.kind, listing.isVideoArchive else { return "pagina \(last)" }
        return "\(route.label), " + (first < last ? "paginile \(first)–\(last)" : "pagina \(last)")
    }

    /// One page of a listing: the first of its addresses that answers.
    private func load(_ page: Int, of listing: ArchiveRoute.Listing, route: ArchiveRoute, source: NewsSource, endpoint fixed: Int?) async -> PageOutcome {
        let endpoints = listing.endpoints(page)
        // Later pages keep to the address that gave the first one: another route counts its pages
        // differently, and stories would be skipped.
        let order = fixed.map { [$0] } ?? Array(endpoints.indices)
        var failure: String?, status: Int?
        var isMissing = false
        for index in order {
            guard let endpoint = endpoints[safe: index], !Task.isCancelled else { continue }
            if let known = recentPages.first(where: { $0.url == endpoint.url && !$0.page.dates.isEmpty }) { return .page(known.page) }
            // The pause between two pages that the site asks programs for in robots.txt.
            if let pause = route.pause, page > 1 { try? await Task.sleep(for: pause) }
            guard !Task.isCancelled else { break }
            let client = client
            let outcome = await FetchOutcome.attempt(client, endpoint.url, within: perSourceTimeout)
            switch outcome {
            case .data(let data, _, let code):
                guard var loaded = await Self.parse(data, page: page, listing: listing, endpoint: endpoint, route: route, source: source) else {
                    // The outlet answered with some other page: it has no such listing.
                    isMissing = true
                    continue
                }
                loaded.endpoint = index
                await record(source, endpoint: endpoint, status: code, count: loaded.articles.count, error: failure)
                // A route that answers but finds nothing leaves the word to the next one.
                if loaded.articles.isEmpty, page == 1, index != order.last { isMissing = true; continue }
                if !endpoint.isDateFiltered { remember(endpoint.url, loaded) }
                return .page(loaded)
            case .failed(let code, let reason):
                status = code ?? status
                // Past the last page (404; WordPress says 400), or no such topic or author.
                if (code == 404 || code == 410) && (page > 1 || !listing.isSearch) || (code == 400 && page > 1) { isMissing = true } else { failure = failure ?? "\(endpoint.label): \(reason)" }
            case .notModified:
                continue
            }
        }
        if failure == nil, isMissing { return .missing }
        if let first = endpoints.first { await record(source, endpoint: first, status: status, count: 0, error: failure ?? "Indisponibil") }
        // A site that wants a person to pass a check is left alone (`SiteGate`), and says so.
        let check = HTTPClient.HTTPError.browserCheckReason
        guard failure?.contains(check) == true else { return .failed(Self.noAnswer) }
        return .failed(await refusal(for: endpoints.first?.url) ?? check)
    }

    private func refusal(for url: URL?) async -> String? {
        guard let url else { return nil }
        return await client.refusal(for: url)
    }

    private func remember(_ url: URL, _ page: LoadedPage) {
        recentPages.append((url, page))
        if recentPages.count > 6 { recentPages.removeFirst() }
    }

    private func record(_ source: NewsSource, endpoint: ArchiveSearchProvider.Endpoint, status: Int?, count: Int, error: String?) async {
        await health.record(SourceHealthSnapshot(source: source, channel: .archive, httpStatus: status, itemCount: count, strategy: endpoint.strategy,
                                                 endpoint: endpoint.label, error: count > 0 && endpoint.strategy == .primary ? nil : error))
    }

    /// nil when the answer is not the listing asked for.
    @concurrent nonisolated static func parse(_ data: Data, page: Int, listing: ArchiveRoute.Listing, endpoint: ArchiveSearchProvider.Endpoint,
                                              route: ArchiveRoute, source: NewsSource) async -> LoadedPage? {
        var articles: [Article]
        var lastPage: Int?, hasMore: Bool?
        var display = route.author
        if endpoint.format == .html {
            let html = String(decoding: data, as: UTF8.self)
            if let pagerRule = listing.pager {
                let pager = ListingPager(html: html, parameter: pagerRule.parameter, path: pagerRule.path)
                // Observator sends an unknown topic to its homepage.
                if let canonical = pager.canonical, canonical.path().count <= 1 { return nil }
                if let last = pager.last {
                    lastPage = max(last, page)
                    hasMore = page < last
                } else if source == .protv {
                    // This layout always links its other pages: no links, no other page.
                    hasMore = false
                }
            }
            if let section = listing.agerpresSection {
                articles = DateArchiveProvider.agerpresListing(html: html, section: section).map(\.article)
            } else if listing.isVideoArchive {
                articles = ProTVArchiveService.videoArchiveArticles(html: html)
            } else {
                articles = ArchiveSearchProvider.parse(data, format: .html, source: source)
            }
            if let name = route.author {
                let heading = AuthorQueryResolver.heading(authorPage: html, query: name)
                if listing.checksHeading, heading == nil { return nil }
                display = heading ?? AuthorQueryResolver.typedName(name)
            }
            if articles.isEmpty, listing.agerpresSection == nil, !listing.isVideoArchive {
                // The outlet changed its page: read every story link on it instead. Such a page
                // also holds other lists, so nothing on it is credited to the journalist and only
                // stories that carry the subject's words are kept.
                let query = SearchQuery(text: listing.subject)
                articles = GenericListingParser.articles(html: html, source: source)
                    .filter { listing.subject.isEmpty || SearchMatcher.matchesWords($0, query: query) }
                display = nil
            }
        } else {
            articles = ArchiveSearchProvider.parse(data, format: endpoint.format, source: source)
        }
        let onPage = articles.count, dates = articles.filter(\.hasVerifiedDate).map(\.publishedAt)
        articles = articles.filter { !ProTVArchiveService.isForeign($0.url) }
        if !route.words.isEmpty {
            let query = SearchQuery(text: route.words.joined(separator: " "))
            articles = articles.filter { SearchMatcher.matchesWords($0, query: query) }
        }
        if let display { articles = AuthorQueryResolver.attribute(articles, to: display) }
        if let person = route.taggedPerson {
            articles = articles.map { article in
                var copy = article
                copy.taggedPerson = person
                return copy
            }
        }
        let fullPage = endpoint.format == .rss ? 8 : listing.fullPage
        return LoadedPage(articles: articles, hasMore: hasMore ?? (onPage >= fullPage), lastPage: lastPage, endpoint: 0, dates: dates)
    }

    // MARK: Sitemaps

    private func readSitemaps(_ volumes: [SitemapVolume], perPage: Int, route: ArchiveRoute, source: NewsSource, period: ArchiveDateFilter,
                              position: inout ArchiveCursor.Position, now: Date) async -> ReadingResult {
        let from = (position.page - 1) * perPage
        guard from < volumes.count else {
            position.isDone = true
            return .success(Reading(articles: [], wasMissing: true))
        }
        let batch = Array(volumes[from..<min(from + perPage, volumes.count)])
        let sitemaps = sitemaps, words = route.words
        let jobs = batch.flatMap { volume in volume.urls.map { (volume, $0) } }
        let results = await withTaskGroup(of: [Article]?.self) { group in
            var queue = jobs.makeIterator()
            func addNext() {
                guard let (volume, url) = queue.next() else { return }
                group.addTask {
                    guard let entries = await sitemaps.entries(url, closedSince: volume.closedSince(now: now), now: now, where: { SitemapMatcher.matches($0, words: words) })
                    else { return nil }
                    return SitemapMatcher.articles(from: entries, volume: volume, source: source)
                }
            }
            for _ in 0..<4 { addNext() }
            var all: [[Article]?] = []
            while let result = await group.next() {
                all.append(result)
                if Task.isCancelled { group.cancelAll(); break }
                addNext()
            }
            return all
        }
        guard !Task.isCancelled else { return .failure(FetchOutcome.cancelledReason) }
        guard results.contains(where: { $0 != nil }) else { return .failure(await refusal(for: jobs.first?.1) ?? Self.noAnswer) }
        position.page += 1
        if from + perPage >= volumes.count { position.isDone = true }
        let articles = results.compactMap { $0 }.flatMap { $0 }.filter { article in
            guard period != .allTime, article.hasVerifiedDate else { return true }
            return period.contains(article.publishedAt)
        }
        let first = batch.last?.first, last = batch.first?.last
        return .success(Reading(articles: articles, note: first.flatMap { first in last.map { "arhiva \(Self.span(first, $0))" } }))
    }

    /// "sep – dec 2021", "2023".
    static func span(_ first: CalendarDay, _ last: CalendarDay) -> String {
        let names = CalendarDay.shortMonthNames
        if first.year != last.year { return "\(first.year)–\(last.year)" }
        if first.month == 1, last.month == 12 { return String(first.year) }
        return first.month == last.month ? "\(names[first.month - 1]) \(first.year)" : "\(names[first.month - 1]) – \(names[last.month - 1]) \(first.year)"
    }

    /// Observator's 25 files hold 10,000 stories each in the order of their ids. What each covers
    /// is read from its first few entries (16 KB), once per launch.
    private func observatorArchive(now: Date) async -> [SitemapVolume]? {
        if let observatorVolumes { return observatorVolumes }
        guard let index = try? await client.data(from: DateArchiveProvider.observatorIndex) else { return nil }
        let files = DateArchiveProvider.observatorArticleSitemaps(fromIndex: index)
        guard !files.isEmpty else { return nil }
        let client = client
        let starts = await withTaskGroup(of: (Int, Date?).self) { group in
            var queue = files.makeIterator()
            func addNext() {
                guard let file = queue.next() else { return }
                group.addTask {
                    let head = try? await client.prefix(file.url, maxBytes: 16_384)
                    return (file.number, head.flatMap { DateArchiveProvider.representativeStart(of: SitemapParser.entries($0)) })
                }
            }
            for _ in 0..<3 { addNext() }
            var found: [Int: Date] = [:]
            while let (number, start) = await group.next() {
                if let start { found[number] = start }
                if Task.isCancelled { group.cancelAll(); break }
                addNext()
            }
            return found
        }
        guard !Task.isCancelled, !starts.isEmpty else { return nil }
        // The first file gathers everything from before 2020 under later edit dates.
        var volumes: [SitemapVolume] = []
        var last = CalendarDay(containing: now)
        for file in files.reversed() {
            let start = file.number == files.first?.number ? CalendarDay(year: ArchiveDateFilter.earliestYear, month: 1, day: 1)
                : starts[file.number].map(CalendarDay.init(containing:))
            guard let first = start, first <= last else { continue }
            volumes.append(SitemapVolume(urls: [file.url], first: first, last: last))
            last = first
        }
        observatorVolumes = volumes
        return volumes
    }

    // MARK: Plans and lookups

    /// nil when a lookup the plan needs could not be made.
    func plan(source: NewsSource, query: SearchQuery, hints: ArchiveHints, now: Date) async -> ArchivePlan? {
        let key = PlanKey(source: source, words: SearchMatcher.terms(query.text), mode: query.mode, period: query.period, subsites: query.subsites, isBrowsing: query.isBrowsing)
        if let known = plans.first(where: { $0.key == key }) { return known.plan }
        var lookups = ArchivePlanner.Lookups()
        if !query.isBrowsing, query.mode == .author || source == .protv {
            guard let found = await lookUp(source: source, name: query.trimmed, isAuthor: query.mode == .author, hints: hints, now: now) else { return nil }
            lookups = found
        }
        let plan = ArchivePlanner.plan(source: source, query: query, lookups: lookups, now: now)
        plans.append((key, plan))
        if plans.count > 40 { plans.removeFirst(10) }
        return plan
    }

    private func lookUp(source: NewsSource, name: String, isAuthor: Bool, hints: ArchiveHints, now: Date) async -> ArchivePlanner.Lookups? {
        var lookups = ArchivePlanner.Lookups()
        let client = client
        switch source {
        case .hotnews:
            guard let url = ArchiveSearchProvider.hotNewsAuthorLookupURL(name: name) else { return lookups }
            guard let data = try? await client.data(from: url, within: perSourceTimeout) else { return nil }
            lookups.hotNewsAuthor = ArchiveSearchProvider.hotNewsAuthorTerm(in: data, name: name)
        case .protv:
            // The topic list changes little: read once a month. Without it the words typed are tried as they are.
            if let list = await sitemaps.entries(ProTVArchiveService.topicListURL, closedSince: ProTVArchiveService.firstSitemapMonth.start, now: now) {
                let words = SearchMatcher.terms(name)
                var topics = ProTVArchiveService.topics(in: ProTVArchiveService.topicSlugs(in: list), words: words)
                // Not every topic is on the list.
                let typed = words.joined(separator: "-")
                if !topics.whole.contains(typed) { topics.whole.insert(typed, at: 0) }
                lookups.topics = topics
            }
            // A full name typed among all fields may be a reporter's: headlines never carry it, so only
            // their own page finds what they signed. The list says whether the site has one.
            guard isAuthor || SearchMatcher.terms(name).count > 1 else { return lookups }
            // Finds people by surname alone; full names work without it, so a failure is no obstacle.
            let entries = await sitemaps.entries(ProTVArchiveService.authorListURL, closedSince: nil, now: now) ?? []
            let slugs = AuthorQueryResolver.slugs(in: ProTVArchiveService.authorSlugs(in: entries), matching: name)
            // Among all fields only a person counts: "pro-tv-1" is the newsroom's own page.
            lookups.knownSlugs = isAuthor ? slugs : slugs.filter { !$0.hasPrefix("pro-tv") }
        case .observator:
            // The address ends in a number: from the outlet's list, or for someone newer from one of
            // their stories.
            lookups.observatorAuthorPages = ObservatorAuthors.pages(of: name)
            for story in (lookups.observatorAuthorPages.isEmpty ? hints.signedStories[.observator] ?? [] : []).prefix(2) {
                guard let data = try? await client.data(from: story, within: perSourceTimeout) else { continue }
                if let page = Self.observatorAuthorPage(in: String(decoding: data, as: UTF8.self), name: name) {
                    lookups.observatorAuthorPages = [page]
                    break
                }
            }
        default:
            guard source.isWordPress, let url = WordPressSite(source.homepageURL).usersURL(name: name) else { return lookups }
            // Many sites close their author list: the author's feed is used then.
            if let data = try? await client.data(from: url, within: perSourceTimeout) {
                lookups.wordPressAuthor = WordPressSite.authorID(in: data, name: name)
            }
        }
        return lookups
    }

    /// `/autori/iulia-iancu-id133.html` of the journalist, from one of their stories.
    static func observatorAuthorPage(in html: String, name: String) -> URL? {
        for match in MarkupScan.matches(of: /\/autori\/([a-z0-9\-]+-id\d+)\.html/, startingWith: "/autori/", in: html, limit: 8) {
            guard let person = AuthorNormalizer.name(fromAuthorSlug: String(match.output.1)), AuthorQueryResolver.matches(person, query: name) else { continue }
            return URL(string: "https://observatornews.ro/autori/\(match.output.1).html")
        }
        return nil
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
