import Foundation

/// The all-time archive of Știrile ProTV (stirileprotv.ro), checked live in December 2026.
///
/// Where its stories can be found, and how far back:
/// - **Author pages** `/autor/<nume-prenume>/?page=N`: 48 stories per page, newest first, exact
///   `<time datetime>`, back to November 2020. Older stories are signed only "Redacția Știrile
///   ProTV". Past the last page the site answers 404.
/// - **Topic pages** `/stiri-despre/<subiect>/?page=N`: same layout, back to 2008. A topic the site
///   does not have answers 404. Reporters often have one too, from before their author page starts.
/// - **Monthly sitemaps** `/sitemap/YYYY.MM.xml`, January 2017 to today: every story of the month
///   (2,200–3,500), address and time only. Words are matched in the address, which is the headline
///   without diacritics.
/// - **Author list** `/sitemap-authors.xml` (117 journalists): finds "Saghin" → `sabrina-saghin`.
/// - **"Arhiva video"** `/video/arhiva/?page=N`: every clip since 2008, headline and picture only.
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
        ProTVEcosystemRegistry.isAllowed(url) && isStoryPath(url.path())
    }

    /// Pages of the site that hold lists or notices, never a story.
    private static let otherPages = ["/video/", "/stiri-despre/", "/autor/", "/autori/", "/cautare/", "/tag/", "/taguri/", "/ultimele-stiri/", "/sitemap", "/img/", "/build/", "/rss"]

    /// `/stiri/politic/titlul-stirii.html`, and `/titlul-stirii.html` for the stories published
    /// outside any section (some every year since 2009). Notices such as `/contact.html` have no
    /// headline in their address.
    static func isStoryPath(_ path: String) -> Bool {
        guard path.hasSuffix(".html"), !otherPages.contains(where: path.hasPrefix) else { return false }
        let parts = path.split(separator: "/")
        guard let last = parts.last else { return false }
        return parts.count > 1 || last.split(separator: "-").count >= 4
    }

    // MARK: Dates

    /// Until the end of 2010 the site kept only the day of a story: its time always reads 00:00 (01:00
    /// in the summer of 2008).
    static let firstExactDay = CalendarDay.literal(2011, 1, 1)

    /// A date as the site gives it, with how much of it is real: "2010-05-14T00:00:00" is a day,
    /// not midnight, and what stands before the site's first story (a few say 1 January 2000) is no
    /// date at all. Dates of other sites, and later ones, are returned as they are.
    static func settled(_ date: VerifiedDate, of url: URL) -> VerifiedDate? {
        guard date.date < firstExactDay.start, ProTVEcosystemRegistry.isAllowed(url) else { return date }
        let day = CalendarDay(containing: date.date)
        guard day >= ProTVTimeline.firstDay else { return nil }
        guard date.precision > .day, [0, 3600].contains(date.date.timeIntervalSince(day.start)) else { return date }
        return VerifiedDate(date: DateArchiveProvider.noon(of: day), precision: .day)
    }

    /// Until its author pages begin the site signed every story "Redacția Știrile ProTV": there is
    /// no byline to look for on its page.
    static let firstSignedDay = CalendarDay.literal(2020, 11, 1)

    /// A period of which no story carries a reporter's name.
    public static func isUnsigned(_ period: ArchiveDateFilter) -> Bool { period.end.map { $0 <= firstSignedDay.start } ?? false }

    static func isUnsigned(_ article: Article) -> Bool {
        article.source == .protv && article.hasVerifiedDate && article.publishedAt < firstSignedDay.start
    }

    // MARK: Addresses

    public static func authorURL(slug: String, page: Int) -> URL? {
        URL(string: "\(base)/autor/\(slug)/" + (page > 1 ? "?page=\(page)" : ""))
    }

    public static func topicURL(slug: String, page: Int) -> URL? {
        URL(string: "\(base)/stiri-despre/\(slug)/" + (page > 1 ? "?page=\(page)" : ""))
    }

    /// "Arhiva video": every clip the site ever published, 23 a page, newest first, back to 2008.
    /// Its period filter is ignored by the server and it has no search, so pages are read and their
    /// headlines matched.
    public static func videoArchiveURL(page: Int) -> URL? {
        URL(string: "\(base)/video/arhiva/" + (page > 1 ? "?page=\(page)" : ""))
    }

    /// `https://stirileprotv.ro/video/play/<slug>/`
    static func isVideoPage(_ url: URL) -> Bool {
        ProTVEcosystemRegistry.isAllowed(url) && url.path().hasPrefix("/video/play/")
    }

    /// Clip pages print "Video - " before the headline.
    static func headline(_ title: String, of url: URL) -> String {
        isVideoPage(url) && title.hasPrefix("Video - ") ? String(title.dropFirst(8)) : title
    }

    /// The cards of an "Arhiva video" page. They print no date; the picture's address holds the day
    /// it was uploaded (`/img/2018/05/28/…`), trusted to the day until the clip's page is read.
    static func videoArchiveArticles(html: String, now: Date = .now) -> [Article] {
        MarkupScan.matches(of: /<div class="video-card">(.*?)<\/h3>/.dotMatchesNewlines(), startingWith: "<div class=\"video-card\">", in: html).compactMap { card in
            let text = card.output.1
            guard let link = text.firstMatch(of: /href="(https:\/\/stirileprotv\.ro\/video\/play\/[^"]+)"/), let url = URL(string: String(link.output.1)),
                  isVideoPage(url), let heading = text.range(of: "<h3>", options: .backwards) else { return nil }
            let title = HTMLText.plainText(String(text[heading.upperBound...]))
            // "20fazebeta050908": raw footage, not a story.
            guard title.count >= 15, title.contains(" ") else { return nil }
            let picture = text.firstMatch(of: /<img\s[^>]*?src="([^"]+)"/).map { $0.output.1.replacing("&amp;", with: "&") }
            let day = picture?.firstMatch(of: /\/img\/(\d{4})\/(\d{2})\/(\d{2})\//).flatMap { part -> CalendarDay? in
                guard let year = Int(part.output.1), let month = Int(part.output.2), let day = Int(part.output.3) else { return nil }
                return CalendarDay(year: year, month: month, day: day)
            }
            var article = ArticleListingParser.article(url: url, title: title, summary: "", imageURL: picture.flatMap { URL(string: String($0)) },
                                                       published: min(day?.start.addingTimeInterval(12 * 3600) ?? now, now), author: SignOff.journalist(in: title, isClip: true),
                                                       source: .protv, precision: day == nil ? .unknown : .day)
            article.hasVideo = true
            return article
        }
    }

    /// About where a day is in the video archive, so that finding it takes a few pages, not ten: 2017 begins about page 7020, and every earlier year takes 754.
    static func videoArchivePage(of day: Date, now: Date) -> Int {
        let turn = firstSitemapMonth.start, year = 365.25 * 24 * 3600
        let measured = CalendarDay.literal(2026, 12, 24).start
        let pace = 7020 / measured.timeIntervalSince(turn)
        let recent = pace * now.timeIntervalSince(max(day, turn))
        return max(1, Int(recent + 754 * max(0, turn.timeIntervalSince(day)) / year))
    }

    /// The site's 20,000 topics.
    public static let topicListURL = URL(string: "\(base)/sitemap-tags.xml")!

    /// Topics that answer a search, best first: the site lists its topics with the most used ahead
    /// ("traian-basescu" long before "elena-basescu" or the bare "basescu"), and that order is kept.
    struct Topics: Sendable, Equatable {
        /// Topics that carry every word, whatever the order ("basescu" → `traian-basescu`).
        var whole: [String] = []
        /// How many of them, the first ones, are named after a year searched.
        var ofTheYears = 0
        /// false when the site lists no topic with every word, and `whole` is only a guess.
        var isListed = true
        /// Topics made only of some of the words ("accident brasov" → `accident`, `brasov`): their
        /// stories still have to carry all of them in the headline.
        var partial: [String] = []
    }

    /// - Parameter years: those searched, when a period is chosen: a topic named after one of them
    ///   comes first ("alegeri-2014"), one named after another year not at all.
    static func topics(in known: [String], words: [String], years: ClosedRange<Int>? = nil) -> Topics {
        guard !words.isEmpty else { return Topics() }
        let wanted = Set(words)
        var whole: [String] = [], ofTheYears: [String] = [], partial: [(slug: String, parts: Int)] = []
        for slug in known {
            let parts = slug.split(separator: "-").map(String.init)
            if words.allSatisfy({ word in parts.contains { $0 == word || (word.count >= 5 && $0.hasPrefix(word)) } }) {
                let named = parts.filter { $0.count == 4 && !wanted.contains($0) }.compactMap { Int($0) }.filter { (1990...2099).contains($0) }
                if let years, !named.isEmpty {
                    if named.contains(where: years.contains) { ofTheYears.append(slug) }
                } else {
                    whole.append(slug)
                }
            } else if parts.allSatisfy({ $0.count >= 3 && wanted.contains($0) }) {
                partial.append((slug, parts.count))
            }
        }
        ofTheYears = Array(ofTheYears.prefix(2))
        whole = ofTheYears + whole
        partial.sort { (-$0.parts, $0.slug) < (-$1.parts, $1.slug) }
        return Topics(whole: Array(whole.prefix(3)), ofTheYears: ofTheYears.count, isListed: !whole.isEmpty, partial: partial.prefix(2).map(\.slug))
    }

    /// Slugs of `/stiri-despre/<slug>/` addresses in the topic list.
    static func topicSlugs(in entries: [SitemapEntry]) -> [String] {
        entries.compactMap { entry in
            let parts = entry.url.path().split(separator: "/")
            return !isForeign(entry.url) && parts.count == 2 && parts[0] == "stiri-despre" ? String(parts[1]) : nil
        }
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
