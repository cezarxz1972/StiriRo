import Foundation

/// How one outlet answered a date-archive request (shown as a subtle note, never an alert).
public enum SourceArchiveStatus: Sendable, Equatable {
    case found(Int)
    case empty
    /// Unreachable, timed out or unreadable.
    case failed
    /// The outlet has no public archive for this day (e.g. weekend digest, before its archive).
    case unavailable(String)
}

/// Every article of one Bucharest calendar day across the selected outlets.
public struct DateArchiveResult: Sendable {
    public var day: CalendarDay
    public var articles: [Article] = []
    public var statuses: [NewsSource: SourceArchiveStatus] = [:]

    public init(day: CalendarDay) { self.day = day }
}

/// Fetches all outlets' archives for one day concurrently off the main actor, each within a
/// strict budget (8 s). One slow or failing outlet never delays or breaks the others, and
/// cancelling the calling task (new keystroke, Esc, clear) cancels every request in flight.
///
/// Memory: a parsed monthly sitemap is ~3–5k small entries; at most three are kept so stepping
/// day by day does not download the same month again. Observator sitemap start dates are kept
/// (a few dates) so its binary search is instant after the first query.
public actor DateArchiveService {
    private let client: HTTPClient
    private let perSourceTimeout: Duration
    private var sitemapCache: [(url: URL, loaded: Date, entries: [SitemapEntry])] = []
    private var observatorFiles: [(number: Int, url: URL)] = []
    private var observatorStarts: [URL: Date] = [:]

    public init(client: HTTPClient = HTTPClient(timeout: 8), perSourceTimeout: Duration = .seconds(8)) {
        self.client = client
        self.perSourceTimeout = perSourceTimeout
    }

    public func articles(on day: CalendarDay, sources: [NewsSource] = NewsSource.allCases, now: Date = .now) async -> DateArchiveResult {
        var result = DateArchiveResult(day: day)
        let today = CalendarDay(containing: now)
        guard day <= today else {
            for source in sources { result.statuses[source] = .unavailable("data este în viitor") }
            return result
        }
        let timeout = perSourceTimeout
        let outcomes = await withTaskGroup(of: (NewsSource, [Article]?, SourceArchiveStatus?).self) { group in
            for source in sources {
                group.addTask {
                    let outcome = await withTimeout(timeout) {
                        await self.fetch(source, day: day, now: now)
                    }
                    guard let outcome else { return (source, nil, .failed) }
                    return (source, outcome.0, outcome.1)
                }
            }
            var all: [(NewsSource, [Article]?, SourceArchiveStatus?)] = []
            for await outcome in group { all.append(outcome) }
            return all
        }
        for (source, articles, note) in outcomes {
            guard let articles else {
                result.statuses[source] = note ?? .failed
                continue
            }
            let strict = DateArchiveProvider.filter(articles, to: day)
            result.articles += strict
            result.statuses[source] = strict.isEmpty ? (note ?? .empty) : .found(strict.count)
        }
        result.articles = SearchMatcher.merge(local: [], remote: result.articles)
            .sorted { ($0.publishedAt, $0.id) > ($1.publishedAt, $1.id) }
        return result
    }

    /// nil articles = failed. The status, when given, explains an empty or failed answer.
    private func fetch(_ source: NewsSource, day: CalendarDay, now: Date) async -> ([Article]?, SourceArchiveStatus?) {
        switch source {
        case .hotnews: return await hotNews(day)
        case .digi24: return await sitemapDay([DateArchiveProvider.digi24SitemapURL(for: day)].compactMap { $0 }, day: day, source: .digi24,
                                              earliest: CalendarDay(year: 2012, month: 6, day: 1)!)
        case .protv: return await sitemapDay([DateArchiveProvider.proTVSitemapURL(for: day)].compactMap { $0 }, day: day, source: .protv,
                                             earliest: CalendarDay(year: 2017, month: 1, day: 1)!)
        case .kanald: return await sitemapDay(DateArchiveProvider.kanalDSitemapURLs(for: day, now: now), day: day, source: .kanald,
                                              earliest: CalendarDay(year: 2017, month: 1, day: 1)!)
        case .observator: return await observator(day)
        case .agerpres: return await agerpres(day)
        }
    }

    // MARK: HotNews (WordPress date window)

    private func hotNews(_ day: CalendarDay) async -> ([Article]?, SourceArchiveStatus?) {
        var articles: [Article] = []
        let perPage = 50
        for page in 1...4 {
            guard !Task.isCancelled, let url = DateArchiveProvider.hotNewsURL(for: day, page: page, perPage: perPage) else { break }
            guard let data = try? await client.getData(url) else {
                // WordPress answers 400 past the last page; earlier pages already count.
                return page == 1 ? (nil, .failed) : (articles, nil)
            }
            let batch = WordPressPostsParser.articles(from: data, source: .hotnews)
            articles += batch
            if batch.count < perPage { break }
        }
        return (articles, nil)
    }

    // MARK: Sitemaps (Digi24, ProTV, Kanal D)

    private func sitemapDay(_ urls: [URL], day: CalendarDay, source: NewsSource, earliest: CalendarDay) async -> ([Article]?, SourceArchiveStatus?) {
        guard day >= earliest else { return ([], .unavailable("arhiva publică începe în \(earliest.year)")) }
        var articles: [Article] = []
        var anyLoaded = false
        for url in urls {
            guard !Task.isCancelled else { break }
            guard let entries = await sitemap(url) else { continue }
            anyLoaded = true
            articles += DateArchiveProvider.articles(from: entries, day: day, source: source)
        }
        return anyLoaded ? (articles, nil) : (nil, .failed)
    }

    private func sitemap(_ url: URL) async -> [SitemapEntry]? {
        let now = Date.now
        sitemapCache.removeAll { now.timeIntervalSince($0.loaded) > 600 }
        if let cached = sitemapCache.first(where: { $0.url == url }) { return cached.entries }
        guard let entries = await Self.download(url, client: client) else { return nil }
        // Kept 10 minutes: long enough for day-by-day stepping, short enough for today's files.
        sitemapCache.removeAll { $0.url == url }
        sitemapCache.append((url, now, entries))
        if sitemapCache.count > 3 { sitemapCache.removeFirst() }
        return entries
    }

    /// Download, gunzip and scan off the actor so outlets parse in parallel.
    @concurrent private nonisolated static func download(_ url: URL, client: HTTPClient) async -> [SitemapEntry]? {
        guard var data = try? await client.getData(url), !data.isEmpty else { return nil }
        if Gzip.isGzip(data) {
            guard let inflated = Gzip.decompress(data) else { return nil }
            data = inflated
        }
        let entries = SitemapParser.entries(data)
        return entries.isEmpty ? nil : entries
    }

    // MARK: Observator (binary search over chronological numbered sitemaps)

    private func observator(_ day: CalendarDay) async -> ([Article]?, SourceArchiveStatus?) {
        guard day >= DateArchiveProvider.observatorFirstArchiveDay else {
            return ([], .unavailable("arhiva publică începe în 2020"))
        }
        if observatorFiles.isEmpty {
            guard let data = try? await client.getData(DateArchiveProvider.observatorIndex) else { return (nil, .failed) }
            observatorFiles = DateArchiveProvider.observatorArticleSitemaps(fromIndex: data)
        }
        let files = observatorFiles
        guard !files.isEmpty else { return (nil, .failed) }

        // Binary search with cheap Range probes of each file's first entries.
        var low = 0, high = files.count - 1, chosen = 0
        while low <= high {
            guard !Task.isCancelled else { return (nil, .failed) }
            let mid = (low + high) / 2
            guard let start = await observatorStart(files[mid].url) else { return (nil, .failed) }
            if start < day.nextStart {
                chosen = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        var candidates = [chosen]
        if let start = observatorStarts[files[chosen].url], start > day.start, chosen > 0 { candidates.insert(chosen - 1, at: 0) }
        var articles: [Article] = []
        var loaded = false
        for index in candidates {
            guard let entries = await sitemap(files[index].url) else { continue }
            loaded = true
            articles += DateArchiveProvider.articles(from: entries, day: day, source: .observator)
        }
        return loaded ? (articles, nil) : (nil, .failed)
    }

    private func observatorStart(_ url: URL) async -> Date? {
        if let known = observatorStarts[url] { return known }
        guard let data = try? await client.getData(url, headers: ["Range": "bytes=0-8191"]) else { return nil }
        guard let start = DateArchiveProvider.representativeStart(of: SitemapParser.entries(data.prefix(8192))) else { return nil }
        observatorStarts[url] = start
        return start
    }

    // MARK: Agerpres (weekday digest)

    private func agerpres(_ day: CalendarDay) async -> ([Article]?, SourceArchiveStatus?) {
        guard !day.isWeekend else { return ([], .unavailable("rezumatul zilei apare doar în zilele lucrătoare")) }
        var number = DateArchiveProvider.agerpresEstimate(for: day)
        var tried = Set<Int>()
        for _ in 0..<5 {
            guard !Task.isCancelled, tried.insert(number).inserted,
                  let url = DateArchiveProvider.agerpresDigestURL(number: number) else { break }
            guard let data = try? await client.getData(url) else { return (nil, .failed) }
            let html = String(decoding: data, as: UTF8.self)
            guard let covered = DateArchiveProvider.agerpresDigestDay(html: html) else { return (nil, .failed) }
            if covered == day { return (DateArchiveProvider.agerpresArticles(html: html, day: day), nil) }
            let correction = DateArchiveProvider.weekdaysBetween(covered, day)
            // Holidays have no digest: neighbours on both sides mean there is none for this day.
            if correction == 0 || tried.contains(number + correction) {
                return ([], .unavailable("nu a publicat rezumatul acestei zile"))
            }
            number = max(1, number + correction)
        }
        return ([], .unavailable("nu a publicat rezumatul acestei zile"))
    }
}
