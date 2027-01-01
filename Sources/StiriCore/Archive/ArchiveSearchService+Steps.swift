import Foundation
import Synchronization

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
        /// What tells the page from the others of its listing.
        var ids: [String] = []

        var span: ArchivePageSeeker.Span? {
            guard let newest, let oldest else { return nil }
            return .init(newest: newest, oldest: oldest, lastPage: lastPage)
        }
    }

    enum PageOutcome: Sendable {
        case page(LoadedPage)
        /// No such listing, or past its last page.
        case missing
        case failed(String)
        /// The site holds this kind of page back for a moment.
        case paused(until: Date)
    }

    /// Most routes one step may try that turn out to hold nothing.
    private static let maxRoutesPerStep = 4

    /// Reads the next page of the outlet's archive for this search. Stories outside the period are
    /// left out; stories whose date the listing does not print are kept as unknown (their own page
    /// decides). Nothing is ever dated "now".
    ///
    /// While stirileprotv.ro holds its lists back (`SiteGate`), none of them is asked for: the step
    /// gives what the month files, the index of this Mac and saved copies hold, says until when the
    /// lists rest (`ArchiveStep.limitedUntil`), and leaves their place in the cursor as it was.
    public func step(source: NewsSource, query: SearchQuery, cursor start: ArchiveCursor, deep: Bool = false,
                     hints: ArchiveHints = ArchiveHints(), now: Date = .now) async -> ArchiveStep {
        var cursor = start
        // Custom sources without a live search are searched locally (index + latest feed items):
        // an empty, complete answer instead of a failure.
        guard ArchiveSearchProvider.hasRemoteSearch(source), let plan = await plan(source: source, query: query, hints: hints, now: now) else {
            return ArchiveStep(articles: ArchiveSearchProvider.hasRemoteSearch(source) ? nil : [], cursor: cursor,
                               state: ArchiveSearchProvider.hasRemoteSearch(source) ? .failed(Self.noAnswer) : .complete)
        }
        cursor.follow(plan)

        // Files already on this Mac cost the outlet nothing: they answer first.
        if let stored = await readStored(plan, cursor: &cursor, source: source, period: query.period, deep: deep, now: now) {
            cursor.count(stored.articles, by: query.trimmed)
            return ArchiveStep(articles: stored.articles, cursor: cursor, state: state(of: cursor, plan: plan), note: stored.note, isFree: true)
        }

        var tries = 0
        var resting: [Int: Date] = [:]
        while tries < Self.maxRoutesPerStep, !Task.isCancelled, let index = cursor.next(in: plan, deep: deep, except: Set(resting.keys)) {
            switch await read(plan.routes[index], source: source, query: query, position: &cursor.positions[index], now: now) {
            case .failure(let reason):
                // Where routes take turns, the next try begins with another one.
                cursor.positions[index].reads += 1
                return ArchiveStep(articles: nil, cursor: cursor, state: .failed(reason), note: nil)
            case .paused(let until):
                resting[index] = until
            case .success(let result):
                tries += 1
                cursor.positions[index].found += result.articles.count
                cursor.positions[index].reads += 1
                cursor.count(result.articles, by: query.trimmed)
                await learnAuthorPage(at: index, of: plan, source: source, positions: cursor.positions, now: now)
                if result.hasNothing { continue }
                return ArchiveStep(articles: result.articles, cursor: cursor, state: state(of: cursor, plan: plan), note: result.note, limitedUntil: resting.values.max(),
                                   gaps: gaps(of: cursor, plan: plan))
            }
        }
        let until = resting.values.max()
        if until != nil, !Task.isCancelled, let found = await substitute(for: plan, cursor: &cursor, query: query, now: now) {
            cursor.count(found.articles, by: query.trimmed)
            return ArchiveStep(articles: found.articles, cursor: cursor, state: state(of: cursor, plan: plan), note: found.note, limitedUntil: until, isFree: found.isFree)
        }
        // Four addresses that hold nothing are no reason to stop looking at the others.
        let isAtEnd = Task.isCancelled || cursor.next(in: plan, deep: deep, except: Set(resting.keys)) == nil
        if isAtEnd, deep, query.mode == .author, !Task.isCancelled, let found = await discover(source: source, plan: plan, cursor: &cursor, query: query, now: now) {
            cursor.count(found.articles, by: query.trimmed)
            return ArchiveStep(articles: found.articles, cursor: cursor, state: found.failure.map(SourceHarvestState.failed) ?? state(of: cursor, plan: plan), note: found.note,
                               limitedUntil: until ?? plan.incompleteUntil, isFree: found.isFree, gaps: gaps(of: cursor, plan: plan))
        }
        return ArchiveStep(articles: [], cursor: cursor, state: state(of: cursor, plan: plan), note: nil, didRead: until == nil && tries > 0,
                           limitedUntil: until ?? plan.incompleteUntil, gaps: gaps(of: cursor, plan: plan))
    }

    /// The stretches of a reporter's page that were looked for and hold nothing.
    private func gaps(of cursor: ArchiveCursor, plan: ArchivePlan) -> [ArchiveGap] {
        plan.routes.indices.compactMap { index in
            let route = plan.routes[index], position = cursor.positions[index]
            guard route.author != nil, position.isDone, !position.isMissing, position.found == 0, let first = route.since ?? plan.period?.start,
                  let end = route.before ?? plan.period?.end else { return nil }
            return ArchiveGap(first: CalendarDay(containing: first), last: CalendarDay(containing: end.addingTimeInterval(-1)),
                              before: position.nearestBefore.map(CalendarDay.init(containing:)), after: position.nearestAfter.map(CalendarDay.init(containing:)))
        }
    }

    /// Something is left to read, at whatever depth. A reporter whose page could not be looked up is
    /// not one without stories.
    private func state(of cursor: ArchiveCursor, plan: ArchivePlan) -> SourceHarvestState {
        guard cursor.next(in: plan, deep: true, isWhole: true) == nil, plan.incompleteUntil == nil else { return .hasMore }
        if !plan.years.isEmpty, discovers, cursor.discovery.hasMore(for: plan, foundYears: cursor.foundYears) { return .hasMore }
        // Nobody can say that everything was read where there is no list to read.
        return plan.limit.map(SourceHarvestState.limited) ?? .complete
    }

    /// Page `page` of the outlet's first route (tests, diagnostics). nil = failed.
    public func fetchPage(source: NewsSource, query: String, page: Int, mode: SearchQuery.MatchMode = .all) async -> [Article]? {
        await step(source: source, query: SearchQuery(text: query, mode: mode), cursor: ArchiveCursor(page: page)).articles
    }

    struct Reading {
        var articles: [Article]
        var note: String?
        /// The route turned out to hold nothing for this search: the next one is tried at once.
        var hasNothing = false
    }

    enum ReadingResult {
        case success(Reading)
        case failure(String)
        /// The site holds these pages back; the next reading goes on from the same place.
        case paused(until: Date)
    }

    private func read(_ route: ArchiveRoute, source: NewsSource, query: SearchQuery, position: inout ArchiveCursor.Position, now: Date) async -> ReadingResult {
        switch route.kind {
        case .listing(let listing):
            return await readListing(listing, route: route, source: source, period: query.period, position: &position, now: now)
        case .sitemaps(let volumes, let perStep):
            return await readSitemaps(volumes, perStep: perStep, words: route.words, source: source, period: query.period, position: &position, now: now)
        case .observatorSitemaps:
            guard let volumes = await observatorArchive(now: now) else { return .failure(Self.noAnswer) }
            let wanted = volumes.filter { query.period.overlaps($0.first, $0.last) }
            return await readSitemaps(wanted, perStep: 2, words: route.words, source: source, period: query.period, position: &position, now: now)
        case .wayback(let years):
            return await readWayback(years, words: route.words, source: source, period: query.period, position: &position, now: now)
        }
    }

    // MARK: Wayback CDX keyword search (2008–2016)

    private func readWayback(_ years: [Int], words: [String], source: NewsSource, period: ArchiveDateFilter,
                             position: inout ArchiveCursor.Position, now: Date) async -> ReadingResult {
        guard let recovery else {
            position.isDone = true
            return .success(Reading(articles: [], hasNothing: true))
        }
        let index = position.page - 1
        guard years.indices.contains(index) else {
            position.isDone = true
            return .success(Reading(articles: [], hasNothing: true))
        }
        let year = years[index]
        let yearStart = CalendarDay.literal(year, 1, 1)
        let yearEnd = CalendarDay.literal(year, 12, 31)
        let first = period.start.map { max(yearStart, CalendarDay(containing: $0)) } ?? yearStart
        let last = period.end.map { min(yearEnd, CalendarDay(containing: $0.addingTimeInterval(-1))) } ?? yearEnd
        guard first <= last else {
            position.page += 1
            if position.page > years.count { position.isDone = true }
            return .success(Reading(articles: [], hasNothing: true))
        }
        let domain = NewsSearchURL.domain(of: source)
        guard let captures = await recovery.searchURLs(domain: domain, from: first, to: last, words: words, source: source, now: now) else {
            return .failure(Self.noAnswer)
        }
        position.page += 1
        if position.page > years.count { position.isDone = true }
        var seen = Set<String>()
        let articles: [Article] = captures.compactMap { capture in
            let slug = capture.url.deletingPathExtension().lastPathComponent.lowercased()
            let parts = slug.split(whereSeparator: { $0 == "-" || $0 == "_" })
            guard words.allSatisfy({ word in parts.contains { $0.hasPrefix(word) } }),
                  seen.insert(URLCanonicalizer.canonical(capture.url)).inserted else { return nil }
            let day = DateArchiveProvider.urlDay(capture.url)
            let article = ArticleListingParser.article(
                url: capture.url, title: nil, summary: "", imageURL: nil,
                published: day.map(DateArchiveProvider.noon) ?? capture.savedAt, author: nil,
                source: source, precision: day == nil ? .unknown : .day
            )
            return Self.isWithin(period, article) ? article : nil
        }
        return .success(Reading(articles: articles, note: "Wayback Machine \(year)", hasNothing: articles.isEmpty))
    }

    // MARK: Listings

    func readListing(_ listing: ArchiveRoute.Listing, route: ArchiveRoute, source: NewsSource, period: ArchiveDateFilter,
                             position: inout ArchiveCursor.Position, now: Date) async -> ReadingResult {
        let map = map(of: listing, endpoint: position.endpoint)
        // Where the period starts, when the first pages are all newer.
        if let end = route.before ?? (route.since == nil && period.isPast(now: now) ? period.end : nil), !position.isSeeked {
            let endpoint = position.endpoint
            if !(listing.endpoints(1)[safe: endpoint ?? 0]?.isDateFiltered ?? false) {
                let estimate = listing.estimate?(end, now) ?? listing.pagesPerDay.map { pace in
                    1 + Int(Double(DateArchiveProvider.daysBetween(CalendarDay(containing: end), CalendarDay(containing: now))) * pace)
                }
                // On the way there a page may already hold stories of the period. Where pages come one at a
                // time they are shown at once; the pages read until then are remembered, so the next step
                // goes on from them.
                let isSlow = source == .protv || route.pause != nil
                let known = position.glimpsed, glimpse = Mutex<(page: Int, articles: [Article])?>(nil)
                let result = await ArchivePageSeeker.seek(before: end, estimate: estimate, begins: listing.begins?.start, known: listingMaps[map]?.spans(now: now) ?? [:]) { page in
                    switch await self.load(page, of: listing, route: route, source: source, endpoint: endpoint) {
                    case .missing: return .beyondEnd
                    case .failed: return .failed
                    case .paused(let until): return .paused(until: until)
                    case .page(let loaded):
                        guard var span = loaded.span else { return page == 1 ? .failed : .beyondEnd }
                        if let same = await self.earlierPage(like: loaded, at: page, in: map) { return .repeats(page: same) }
                        // A list without links to other pages has only this one.
                        if source == .protv, !loaded.hasMore { span.lastPage = span.lastPage ?? page }
                        await self.remember(page, loaded, span: span, in: map, now: now)
                        if isSlow, !known.contains(page) {
                            let wanted = loaded.articles.filter { $0.hasVerifiedDate && $0.publishedAt < end && Self.isWithin(period, $0) }
                            if !wanted.isEmpty {
                                glimpse.withLock { $0 = (page, wanted) }
                                return .enough
                            }
                        }
                        return .span(span)
                    }
                }
                guard !Task.isCancelled else { return .failure(FetchOutcome.cancelledReason) }
                if let until = result.pausedUntil { return .paused(until: until) }
                if result.isUnfinished, let (page, articles) = glimpse.withLock({ $0 }) {
                    position.glimpsed.insert(page)
                    return .success(Reading(articles: articles, note: note(route, page, page)))
                }
                position.isSeeked = true
                position.page = max(position.page, result.page)
                position.note(listingMaps[map]?.dates ?? [], before: route.since ?? period.start, after: end)
                if !result.reachesPeriod {
                    // All of it is newer: another route may reach that far.
                    position.isDone = true
                    position.isMissing = !result.exists
                    return .success(Reading(articles: [], hasNothing: true))
                }
            }
        }
        var found: [Article] = []
        let first = position.page
        for _ in 0..<listing.pagesPerStep {
            guard !position.isDone, !Task.isCancelled else { break }
            let page = position.page
            switch await load(page, of: listing, route: route, source: source, endpoint: position.endpoint) {
            case .paused(let until):
                guard page > first else { return .paused(until: until) }
                return .success(Reading(articles: found, note: note(route, first, page - 1)))
            case .failed(let reason):
                // What the earlier pages of this step gave is kept; this page is asked for again next time.
                guard page > first else { return .failure(reason) }
                return .success(Reading(articles: found, note: note(route, first, page - 1)))
            case .missing:
                position.isDone = true
                position.isMissing = page == 1
                return .success(Reading(articles: found, hasNothing: page == 1))
            case .page(let loaded):
                position.endpoint = loaded.endpoint
                position.page = page + 1
                // The site answers a page past the end with its last one.
                if page > 1, earlierPage(like: loaded, at: page, in: map) != nil {
                    position.isDone = true
                    break
                }
                if let span = loaded.span { remember(page, loaded, span: span, in: map, now: now) }
                position.note(loaded.dates, before: route.since ?? period.start, after: route.before ?? period.end)
                // Everything from here on is older than the period.
                let isPastPeriod = if let start = route.since ?? period.start, let newest = loaded.dates.suffix(3).max() { newest < start } else { false }
                if !loaded.hasMore || isPastPeriod { position.isDone = true }
                found += loaded.articles.filter { article in
                    guard period != .allTime, article.hasVerifiedDate else { return true }
                    return period.contains(article.publishedAt)
                }
            }
        }
        // A year without a single post: the next one is asked for at once.
        let isEmpty = found.isEmpty && first == 1 && position.isDone && listing.endpoints(1)[safe: position.endpoint ?? 0]?.isDateFiltered == true
        return .success(Reading(articles: found, note: note(route, first, position.page - 1), hasNothing: isEmpty && route.list != nil))
    }

    // MARK: Pages already seen

    /// What the pages of one listing read so far said about their dates.
    struct ListingMap: Sendable {
        /// New stories push the old ones towards later pages; after this long the pages are read again.
        static let life: TimeInterval = 1800

        private var pages: [Int: (span: ArchivePageSeeker.Span, ids: [String], at: Date)] = [:]
        /// Of every story seen, for saying what lies on either side of an empty year.
        private(set) var dates: [Date] = []
        fileprivate(set) var usedAt = Date.distantPast

        func spans(now: Date) -> [Int: ArchivePageSeeker.Span] {
            pages.filter { abs(now.timeIntervalSince($0.value.at)) < Self.life }.mapValues(\.span)
        }

        func earlierPage(like ids: [String], at page: Int) -> Int? {
            ids.isEmpty ? nil : pages.filter { $0.key < page && $0.value.ids == ids }.keys.min()
        }

        mutating func add(_ page: Int, _ loaded: LoadedPage, span: ArchivePageSeeker.Span, now: Date) {
            if pages[page]?.ids != loaded.ids { dates += loaded.dates }
            pages[page] = (span, loaded.ids, now)
            usedAt = now
        }
    }

    private func map(of listing: ArchiveRoute.Listing, endpoint: Int?) -> String {
        listing.endpoints(1)[safe: endpoint ?? 0]?.url.absoluteString ?? ""
    }

    private func earlierPage(like loaded: LoadedPage, at page: Int, in map: String) -> Int? { listingMaps[map]?.earlierPage(like: loaded.ids, at: page) }

    private func remember(_ page: Int, _ loaded: LoadedPage, span: ArchivePageSeeker.Span, in map: String, now: Date) {
        listingMaps[map, default: ListingMap()].add(page, loaded, span: span, now: now)
        if listingMaps.count > 24, let oldest = listingMaps.min(by: { $0.value.usedAt < $1.value.usedAt })?.key { listingMaps[oldest] = nil }
    }

    /// "pagina 4", "arhiva video, paginile 4–6"; "2021, pagina 14" where the years are read side by side.
    private func note(_ route: ArchiveRoute, _ first: Int, _ last: Int) -> String {
        if let since = route.since {
            let year = CalendarDay(containing: since).year
            return (year == ArchiveDateFilter.earliestYear ? "anii vechi" : String(year)) + ", pagina \(last)"
        }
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
            let outcome: FetchOutcome
            do {
                outcome = FetchOutcome(try await client.get(endpoint.url, within: perSourceTimeout))
            } catch HTTPClient.HTTPError.paused(let until) {
                return .paused(until: until)
            } catch {
                outcome = FetchOutcome(error)
            }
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

    func refusal(for url: URL?) async -> String? {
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
                articles = DateArchiveProvider.agerpresListing(html: html, section: section, isWhole: listing.isWholeSection).map(\.article)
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
        let onPage = articles.count, ids = articles.map(\.id), dates = articles.filter(\.hasVerifiedDate).map(\.publishedAt)
        articles = claimed(articles, by: route, author: display)
        let fullPage = endpoint.format == .rss ? 8 : listing.fullPage
        return LoadedPage(articles: articles, hasMore: hasMore ?? (onPage >= fullPage), lastPage: lastPage, endpoint: 0, dates: dates, ids: ids)
    }

    /// What a route's page says about the stories on it: only those with the words asked for count,
    /// and those of a journalist's own page carry their name.
    nonisolated static func claimed(_ found: [Article], by route: ArchiveRoute, author: String?) -> [Article] {
        var articles = found.filter { !ProTVArchiveService.isForeign($0.url) }
        if !route.words.isEmpty {
            let query = SearchQuery(text: route.words.joined(separator: " "))
            articles = articles.filter { SearchMatcher.matchesWords($0, query: query) }
        }
        if let author { articles = AuthorQueryResolver.attribute(articles, to: author) }
        guard let person = route.taggedPerson else { return articles }
        return articles.map { article in
            var copy = article
            copy.taggedPerson = person
            return copy
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
