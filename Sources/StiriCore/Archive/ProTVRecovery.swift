import Foundation

/// The last way to a story of Știrile ProTV: addresses the Wayback Machine saved around a day that
/// the site's own lists do not show.
///
/// The archive says when it *saved* a page, which is not when the page was *published*, and most of
/// what it saves on a day is older. So every address is opened, on stirileprotv.ro first, and kept
/// only when the page itself is dated in the period asked for. When the site no longer has it (404,
/// 410, or an answer that is some other page), the saved copy is read the same way and the story is
/// marked as recovered (`Article.archivedCopyURL`). While the site rests (`SiteGate`) the copy is read
/// instead, and nothing is said about the story being gone. Nothing is ever dated by its copy.
///
/// The number of pages opened is small and fixed: this completes a day, it does not crawl the site.
public actor ProTVRecovery {
    public struct Report: Sendable, Equatable {
        /// Saved addresses that no list had shown.
        public var candidates = 0
        public var checked = 0
        /// Stories of the period still on the site.
        public var live = 0
        /// Stories of the period only the archive still has.
        public var copies = 0
        /// The archive's list could be read.
        public var isAnswered = false
        public init() {}
    }

    /// Days after a story appeared within which the archive usually saved it.
    static let window = 4
    static let maxConcurrent = 4
    /// After a refusal the archive is left alone this long.
    static let pause: TimeInterval = 1800
    static let listRetry: Duration = .seconds(3)

    private let pages: any HTTPFetching
    private let wayback: @Sendable (URL) async throws -> Data
    private var pausedUntil = Date.distantPast
    /// Its lists of copies answer 503 now and then while the copies themselves are still given.
    private var listsPausedUntil = Date.distantPast
    private static let listPause: TimeInterval = 300

    /// - Parameters:
    ///   - pages: reads stirileprotv.ro (at the pace the caller keeps).
    ///   - wayback: reads web.archive.org.
    public init(pages: any HTTPFetching, wayback: @escaping @Sendable (URL) async throws -> Data = ProTVRecovery.liveWayback) {
        self.pages = pages
        self.wayback = wayback
    }

    public static let liveWayback: @Sendable (URL) async throws -> Data = { try await WaybackCatalog.Client().data(from: $0) }

    /// Copies of one page of the site as it was around each of these days, one after another. When the
    /// archive does not answer it is left alone for a while.
    func copies(of page: URL, around days: [CalendarDay], now: Date, onCopy: @Sendable (_ html: String) async -> Void) async {
        for day in days where !Task.isCancelled && now >= pausedUntil {
            do {
                let copy = WaybackService.rawSnapshotURL(timestamp: WaybackCatalog.timestamp(DateArchiveProvider.noon(of: day)), original: page)
                await onCopy(String(decoding: try await wayback(copy), as: UTF8.self))
            } catch {
                // The page was never saved.
                if HTTPClient.isGone(error) { return }
                if !Task.isCancelled { pausedUntil = now.addingTimeInterval(Self.pause) }
            }
        }
    }

    /// The copies the archive has of one page and of its further pages, one a month at most.
    func captures(of page: URL, from first: CalendarDay, to last: CalendarDay, now: Date) async -> [WaybackCatalog.Capture] {
        guard now >= max(pausedUntil, listsPausedUntil), let list = WaybackCatalog.url(copiesOf: page, from: first, to: last) else { return [] }
        for isLast in [false, true] {
            do {
                return WaybackCatalog.copies(try await wayback(list), of: page)
            } catch {
                if Task.isCancelled || HTTPClient.isGone(error) { return [] }
                guard case HTTPClient.HTTPError.status(500...599) = error, !isLast else { break }
                try? await Task.sleep(for: Self.listRetry)
            }
        }
        if !Task.isCancelled { listsPausedUntil = now.addingTimeInterval(Self.listPause) }
        return []
    }

    /// Searches the Wayback Machine CDX index for `domain` in `[first, last]` matching `words` in
    /// the URL slug (up to 3,000 hits in one request, zero requests to the news site itself).
    /// Returns `nil` when the archive did not answer.
    func searchURLs(domain: String, from first: CalendarDay, to last: CalendarDay, words: [String], source: NewsSource, now: Date = .now) async -> [WaybackCatalog.Capture]? {
        guard now >= max(pausedUntil, listsPausedUntil),
              let list = WaybackCatalog.url(domain: domain, from: first, days: DateArchiveProvider.daysBetween(first, last) + 1, words: words)
        else { return nil }
        for isLast in [false, true] {
            do {
                guard let captures = WaybackCatalog.captures(try await wayback(list), source: source)?.captures else { break }
                return captures
            } catch {
                if Task.isCancelled { return nil }
                if HTTPClient.isGone(error) { return [] }
                guard case HTTPClient.HTTPError.status(500...599) = error, !isLast else { break }
                try? await Task.sleep(for: Self.listRetry)
            }
        }
        if !Task.isCancelled { listsPausedUntil = now.addingTimeInterval(Self.listPause) }
        return nil
    }

    /// One saved page as it was; nil when the archive does not give it.
    func page(_ capture: WaybackCatalog.Capture, now: Date) async -> String? {
        guard now >= pausedUntil else { return nil }
        do {
            return String(decoding: try await wayback(capture.copyURL), as: UTF8.self)
        } catch {
            if !Task.isCancelled, !HTTPClient.isGone(error) { pausedUntil = now.addingTimeInterval(Self.pause) }
            return nil
        }
    }

    /// - Parameters:
    ///   - words: only addresses with all these words, newest copies first; without them the ones saved first.
    ///   - known: ids that are already on the list, or whose date is known to be another.
    ///   - limit: most pages opened.
    public func recover(from first: CalendarDay, to last: CalendarDay, words: [String] = [], known: @Sendable ([String]) async -> Set<String>, limit: Int, now: Date = .now,
                        onStory: @escaping @Sendable (Article) async -> Void) async -> Report {
        var report = Report()
        guard limit > 0, now >= pausedUntil,
              let list = WaybackCatalog.url(domain: "stirileprotv.ro", from: first, days: DateArchiveProvider.daysBetween(first, last) + Self.window, words: words)
        else { return report }
        guard let data = try? await wayback(list), let captures = WaybackCatalog.captures(data, source: .protv)?.captures else {
            if !Task.isCancelled { pausedUntil = now.addingTimeInterval(Self.pause) }
            return report
        }
        report.isAnswered = true
        let skipped = await known(captures.map { URLCanonicalizer.canonical($0.url) })
        let candidates = captures.filter { !skipped.contains(URLCanonicalizer.canonical($0.url)) }
            .sorted { words.isEmpty ? $0.timestamp < $1.timestamp : $0.timestamp > $1.timestamp }
        report.candidates = candidates.count
        let pages = pages, wayback = wayback
        await withTaskGroup(of: Article?.self) { group in
            var queue = candidates.prefix(limit).makeIterator()
            func addNext() {
                guard let capture = queue.next() else { return }
                group.addTask { await Self.story(capture, from: first, to: last, pages: pages, wayback: wayback) }
            }
            for _ in 0..<Self.maxConcurrent { addNext() }
            while let story = await group.next() {
                report.checked += 1
                if let story {
                    if story.archivedCopyURL == nil { report.live += 1 } else { report.copies += 1 }
                    await onStory(story)
                }
                if Task.isCancelled { group.cancelAll(); break }
                addNext()
            }
        }
        return report
    }

    /// The story behind one saved address, nil when its own page is not from the period.
    @concurrent static func story(_ capture: WaybackCatalog.Capture, from first: CalendarDay, to last: CalendarDay, pages: any HTTPFetching,
                                  wayback: @Sendable (URL) async throws -> Data) async -> Article? {
        guard case .story(let article) = await look(at: capture, from: first, to: last, pages: pages, wayback: wayback) else { return nil }
        return article
    }

    /// What an address turned out to be.
    enum Look: Sendable {
        case story(Article)
        /// The page is there, but says no date of the period.
        case undated
        /// The site has no such page, and no copy of it could be read.
        case gone
        /// Unreachable is not gone: nothing is claimed about it.
        case unanswered
    }

    @concurrent static func look(at capture: WaybackCatalog.Capture, from first: CalendarDay, to last: CalendarDay, pages: any HTTPFetching,
                                 wayback: @Sendable (URL) async throws -> Data) async -> Look {
        var isResting = false
        do {
            let html = String(decoding: try await pages.data(from: capture.url), as: UTF8.self)
            // The site may file it under another address by now; the lists use that one.
            if !isElsewhere(html) {
                return article(html: html, url: canonical(html) ?? capture.url, capture: capture, from: first, to: last, isCopy: false).map(Look.story) ?? .undated
            }
        } catch let error where HTTPClient.isGone(error) {
            // Gone from the site.
        } catch HTTPClient.HTTPError.paused {
            // Not gone, only out of reach for now: its copy says the same.
            isResting = true
        } catch {
            return .unanswered
        }
        guard !Task.isCancelled else { return .unanswered }
        guard let data = try? await wayback(capture.copyURL) else { return Task.isCancelled || isResting ? .unanswered : .gone }
        return article(html: String(decoding: data, as: UTF8.self), url: capture.url, capture: capture, from: first, to: last, isCopy: !isResting).map(Look.story)
            ?? (isResting ? .unanswered : .gone)
    }

    /// An address the site's month file names and its list does not: see `ProTVArchive.settle`.
    /// - Parameter edited: the time the file gives, never before the story appeared.
    func look(at url: URL, edited: Date, now: Date) async -> Look {
        let isResting = now < pausedUntil
        let wayback = wayback
        return await Self.look(at: .init(url: url, original: url, timestamp: WaybackCatalog.timestamp(edited), savedAt: edited),
                               from: ProTVTimeline.firstDay, to: CalendarDay(containing: now), pages: pages) { copy in
            guard !isResting else { throw URLError(.cannotConnectToHost) }
            return try await wayback(copy)
        }
    }

    /// The answer is the homepage or a section the site sent the request to instead of a story.
    static func isElsewhere(_ html: String) -> Bool {
        guard let address = ListingPager(html: html, parameter: .page, path: "").canonical, ProTVEcosystemRegistry.isAllowed(address) else { return false }
        return !address.path().hasSuffix(".html") && !ProTVArchiveService.isVideoPage(address)
    }

    private static func canonical(_ html: String) -> URL? {
        guard let address = ListingPager(html: html, parameter: .page, path: "").canonical, ProTVEcosystemRegistry.isAllowed(address),
              address.path().hasSuffix(".html") else { return nil }
        return address
    }

    static func article(html: String, url: URL, capture: WaybackCatalog.Capture, from first: CalendarDay, to last: CalendarDay, isCopy: Bool) -> Article? {
        let facts = PageMetadataParser.parse(html: html, url: url)
        var published = facts.publishedAt, precision = facts.publishedPrecision ?? .second
        if published == nil, let printed = printedDate(html: html, title: facts.title ?? "") {
            published = printed.date
            precision = DatePrecision(printed.precision)
        }
        guard let published else { return nil }
        let day = CalendarDay(containing: published)
        // A date after the copy was made cannot be the story's.
        guard day >= first, day <= last, published <= capture.savedAt.addingTimeInterval(24 * 3600) else { return nil }
        guard let title = facts.title ?? heading(html), title.count >= 8 else { return nil }
        var article = ArticleListingParser.article(url: url, title: title, summary: facts.summary ?? "", imageURL: facts.imageURL, published: published,
                                                   author: AuthorNormalizer.normalize(facts.author), source: .protv, precision: precision).withVideo(facts.video)
        if isCopy { article.archivedCopyURL = capture.copyURL }
        return article
    }

    /// The date an old page prints beside its headline ("Luni, 14 Mai 2012 19:32"), for copies made
    /// before the site said it in its metadata.
    static func printedDate(html: String, title: String) -> RomanianDateParser.Result? {
        guard let start = MarkupScan.starts(of: "<h1", in: html, limit: 1).first else { return nil }
        let before = html.utf8.index(start, offsetBy: -1500, limitedBy: html.startIndex) ?? html.startIndex
        let after = html.utf8.index(start, offsetBy: 5000, limitedBy: html.endIndex) ?? html.endIndex
        // After the headline first: what stands above it may be today's date in the page header.
        return ArticleListingParser.date(in: html[start..<after], title: title) ?? ArticleListingParser.date(in: html[before..<start], title: title)
    }

    static func heading(_ html: String) -> String? {
        MarkupScan.matches(of: /<h1\b[^>]*>(.*?)<\/h1>/.dotMatchesNewlines().ignoresCase(), startingWith: "<h1", in: html, limit: 1).first
            .map { HTMLText.plainText(String($0.output.1)) }
    }
}
