import Foundation

/// The all-time archive of Știrile ProTV (stirileprotv.ro), checked live in December 2026.
///
/// Where its stories can be found, and how far back:
/// - **Author pages** `/autor/<nume-prenume>/?page=N`: 48 stories per page, newest first, exact
///   `<time datetime>`, back to November 2020. Older stories are signed only "Redacția Știrile
///   ProTV". Past the last page the site answers 404.
/// - **Topic pages** `/stiri-despre/<subiect>/?page=N`: same layout, back to 2014. A topic the site
///   does not have answers 404. Reporters often have one too, from before their author page starts.
/// - **Monthly sitemaps** `/sitemap/YYYY.MM.xml`, January 2017 to today: every story of the month
///   (2,200–3,500), address and time only. Words are matched in the address, which is the headline
///   without diacritics.
/// - **Author list** `/sitemap-authors.xml` (117 journalists): finds "Saghin" → `sabrina-saghin`.
/// - `/cautare/…` is off limits to programs in the site's robots.txt, so it is not used.
///
/// Its sister site in the Republic of Moldova (protv.md and everything under it) is another
/// newsroom and never part of this archive; see `isForeign`.
public enum ProTVArchiveService {
    static let base = "https://stirileprotv.ro"
    /// Oldest monthly sitemap.
    static let firstSitemapMonth = CalendarDay.literal(2017, 1, 1)

    // MARK: Only stirileprotv.ro

    /// protv.md or any address under it, also when written as `stirileprotv.ro.protv.md`.
    public static func isForeign(host: String?) -> Bool {
        guard var host = host?.lowercased() else { return false }
        while host.hasSuffix(".") { host.removeLast() }
        return host == "protv.md" || host.hasSuffix(".protv.md")
    }

    /// The address belongs to protv.md, directly or carried inside a redirect or share link
    /// (`https://stirileprotv.ro/redirect?url=https%3A%2F%2Fprotv.md%2F…`).
    public static func isForeign(_ url: URL) -> Bool {
        if isForeign(host: url.host()) { return true }
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return false }
        return items.contains { item in
            guard let value = item.value, value.contains("protv.md"), let target = URL(string: value) else { return false }
            return isForeign(host: target.host())
        }
    }

    /// A story of Știrile ProTV itself.
    public static func isStory(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased(), host == "stirileprotv.ro" || host.hasSuffix(".stirileprotv.ro"), !isForeign(url) else { return false }
        return DateArchiveProvider.isArticle(url, source: .protv)
    }

    // MARK: Addresses

    public static func authorURL(slug: String, page: Int) -> URL? {
        URL(string: "\(base)/autor/\(slug)/" + (page > 1 ? "?page=\(page)" : ""))
    }

    public static func topicURL(slug: String, page: Int) -> URL? {
        URL(string: "\(base)/stiri-despre/\(slug)/" + (page > 1 ? "?page=\(page)" : ""))
    }

    public static let authorListURL = URL(string: "\(base)/sitemap-authors.xml")!

    /// Slugs of `/autor/<slug>/` addresses in the author list.
    public static func authorSlugs(in entries: [SitemapEntry]) -> [String] {
        entries.compactMap { entry in
            let parts = entry.url.path().split(separator: "/").map(String.init)
            return !isForeign(entry.url) && parts.count == 2 && parts[0] == "autor" ? parts[1] : nil
        }
    }

    /// The monthly sitemaps that overlap a period, newest first.
    public static func sitemapVolumes(for period: ArchiveDateFilter, now: Date = .now) -> [SitemapVolume] {
        SitemapVolume.months(from: firstSitemapMonth, period: period, now: now) { DateArchiveProvider.proTVSitemapURL(for: $0) }
    }
}

/// One stretch of time covered by an outlet's sitemap file (or a few files read together).
public struct SitemapVolume: Sendable, Hashable {
    public var urls: [URL]
    public var first: CalendarDay
    public var last: CalendarDay

    public init(urls: [URL], first: CalendarDay, last: CalendarDay) {
        self.urls = urls
        self.first = first
        self.last = last
    }

    /// When the stretch ended, nil while it is still being written.
    func closedSince(now: Date) -> Date? { last.nextStart <= now ? last.nextStart : nil }

    /// One volume per month from `first` to today that overlaps the period, newest first.
    static func months(from first: CalendarDay, period: ArchiveDateFilter, now: Date, url: (CalendarDay) -> URL?) -> [SitemapVolume] {
        let today = CalendarDay(containing: now)
        let newest = min(period.lastDay ?? today, today), oldest = max(period.firstDay ?? first, first)
        var result: [SitemapVolume] = []
        var month = CalendarDay(year: newest.year, month: newest.month, day: 1)
        while let start = month, start.lastOfMonth >= oldest {
            if let address = url(start) { result.append(SitemapVolume(urls: [address], first: start, last: start.lastOfMonth)) }
            month = start.month == 1 ? CalendarDay(year: start.year - 1, month: 12, day: 1) : CalendarDay(year: start.year, month: start.month - 1, day: 1)
        }
        return result
    }
}

/// Finds stories in sitemaps by the words of their address (the headline without diacritics) or
/// headline, and turns them into articles.
public enum SitemapMatcher {
    /// Every word starts some word of the slug or of the headline.
    public static func matches(_ entry: SitemapEntry, words: [String]) -> Bool {
        guard !words.isEmpty else { return true }
        let slug = entry.url.deletingPathExtension().lastPathComponent.lowercased()
        let parts = slug.split(whereSeparator: { $0 == "-" || $0 == "_" })
        if words.allSatisfy({ word in parts.contains { $0.hasPrefix(word) } }) { return true }
        guard let title = entry.title else { return false }
        return SearchMatcher.containsAll(words, in: RomanianText.normalize(title))
    }

    /// `lastmod` is the publication time for most stories and the time of a later edit for some.
    /// Within the volume's own days it is trusted to the day (the page gives the exact time);
    /// outside them the date is unknown, never guessed.
    public static func articles(from entries: [SitemapEntry], volume: SitemapVolume, source: NewsSource) -> [Article] {
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard DateArchiveProvider.isArticle(entry.url, source: source), !ProTVArchiveService.isForeign(entry.url),
                  seen.insert(URLCanonicalizer.canonical(entry.url)).inserted else { return nil }
            let day = entry.date.map(CalendarDay.init(containing:))
            let isKnown = day.map { $0 >= volume.first && $0 <= volume.last } ?? false
            let title = entry.title ?? SitemapParser.title(fromSlug: entry.url)
            return ArticleListingParser.article(url: entry.url, title: title, summary: "", imageURL: entry.imageURL,
                                                published: isKnown ? entry.date ?? volume.last.start : volume.last.start, author: nil,
                                                source: source, precision: isKnown ? .day : .unknown)
        }
    }
}
