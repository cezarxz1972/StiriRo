import Foundation

/// Where each outlet publishes "everything from one day", and how to read it.
///
/// Verified from the cloud environment in December 2026 (robots.txt → sitemaps → sample files):
/// - HotNews: WordPress REST `wp-json/wp/v2/posts?after=…&before=…` returns any historical day
///   with exact `date_gmt` timestamps, authors (Parse.ly) and images.
/// - Digi24: monthly sitemaps `/sitemaps/sitemap-articles-YYYY-MM.xml` (2012 → now), entries with
///   `lastmod` and `image:image`.
/// - Știrile ProTV: monthly sitemaps `/sitemap/YYYY.MM.xml` (2017 → now), `loc` + `lastmod` only.
/// - Observator: 25 numbered sitemaps `/o_cache/sitemap/sitemap_articole_N.xml` in ascending
///   article-id (= chronological) order, ~2 weeks each (mid-2020 → now); found by binary search.
/// - Agerpres: no sitemap, but a weekday digest `/stirile-zilei/<n>` ("Ştirile zilei - 5 decembrie
///   2023", n sequential: 2274 = 11 Dec 2026, 2000 = 5 Nov 2025) whose links carry `/YYYY/MM/DD/`.
/// - Kanal D: yearly gzip sitemaps on `cdn.knd.ro` (2017 → last year) and a news sitemap
///   (`news-rss.xml`, `news:publication_date`) for the last days.
///
/// Sitemaps carry `lastmod`, which equals publication time for most articles; an article edited
/// on a later day is dated by that edit and filtered out (strict day matching wins).
public enum DateArchiveProvider {
    // MARK: HotNews

    /// Padded by 3 hours on both sides so WordPress's site-timezone interpretation of the bounds
    /// never cuts the day short; results are then filtered to the exact Bucharest day.
    public static func hotNewsURL(for day: CalendarDay, page: Int, perPage: Int = 50) -> URL? {
        let after = localStamp(day.start.addingTimeInterval(-3 * 3600))
        let before = localStamp(day.nextStart.addingTimeInterval(3 * 3600))
        let fields = "date,date_gmt,link,title,excerpt,jetpack_featured_media_url,parsely,yoast_head_json"
        return URL(string: "https://hotnews.ro/wp-json/wp/v2/posts?after=\(after)&before=\(before)"
            + "&per_page=\(perPage)&page=\(max(1, page))&orderby=date&order=desc&_fields=\(fields)")
    }

    // MARK: Monthly sitemaps

    public static func digi24SitemapURL(for day: CalendarDay) -> URL? {
        URL(string: String(format: "https://www.digi24.ro/sitemaps/sitemap-articles-%04d-%02d.xml", day.year, day.month))
    }

    public static func proTVSitemapURL(for day: CalendarDay) -> URL? {
        URL(string: String(format: "https://stirileprotv.ro/sitemap/%04d.%02d.xml", day.year, day.month))
    }

    // MARK: Kanal D

    public static let kanalDNewsSitemap = URL(string: "https://www.kanald.ro/news-rss.xml")!

    /// Yearly archive for past years; the current year has only the recent news sitemap plus the
    /// "știri"/"actualitate" section sitemaps (best effort).
    public static func kanalDSitemapURLs(for day: CalendarDay, now: Date = .now) -> [URL] {
        let today = CalendarDay(containing: now)
        let base = "https://cdn.knd.ro/media/sitemaps/kanald.ro/"
        if day.year < today.year {
            return [URL(string: base + "sitemap_\(day.year).xml.gz")].compactMap { $0 }
        }
        var urls: [URL] = []
        if today.adding(days: -3) <= day { urls.append(kanalDNewsSitemap) }
        urls += kanalDSections.compactMap { URL(string: base + "sitemap_\($0).xml.gz") }
        return urls
    }

    /// Its first files (June to November 2012) name programmes, and a story a week.
    public static let digi24FirstDay = CalendarDay.literal(2012, 9, 16)

    // MARK: Observator

    public static let observatorIndex = URL(string: "https://observatornews.ro/o_cache/sitemap/sitemap.xml")!
    public static let observatorFirstArchiveDay = CalendarDay(year: 2020, month: 1, day: 1)!

    /// Numbered article sitemaps from the index, ascending (= chronological).
    public static func observatorArticleSitemaps(fromIndex data: Data) -> [(number: Int, url: URL)] {
        SitemapParser.entries(data).compactMap { entry -> (Int, URL)? in
            let name = entry.url.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("sitemap_articole_"), let number = Int(name.dropFirst("sitemap_articole_".count)) else { return nil }
            return (number, entry.url)
        }
        .sorted { $0.0 < $1.0 }
    }

    /// Representative start date of a sitemap from its first entries (median, so a few edited
    /// articles with later `lastmod` values do not skew the binary search).
    public static func representativeStart(of entries: [SitemapEntry]) -> Date? {
        let dates = entries.prefix(15).compactMap(\.date).sorted()
        guard !dates.isEmpty else { return nil }
        return dates[dates.count / 2]
    }

    /// Index (into `starts`) of the sitemap whose range contains `day`: the last one starting
    /// before the day ends. `starts` must be ascending by sitemap number.
    public static func sitemapIndex(for day: CalendarDay, starts: [Date]) -> Int? {
        guard !starts.isEmpty else { return nil }
        var low = 0, high = starts.count - 1, answer: Int?
        while low <= high {
            let mid = (low + high) / 2
            if starts[mid] < day.nextStart {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer ?? 0
    }

    // MARK: Agerpres

    /// Known digests: number 2274 is "Ştirile zilei - 11 decembrie 2026". Weekdays without one add
    /// up to more than a hundred over the years, so there is an anchor every few months.
    static let agerpresAnchors: [(number: Int, day: CalendarDay)] = [
        (20, .literal(2017, 11, 14)), (200, .literal(2018, 8, 20)), (300, .literal(2019, 1, 16)), (400, .literal(2019, 6, 12)),
        (500, .literal(2019, 11, 4)), (600, .literal(2020, 4, 2)), (700, .literal(2020, 8, 26)), (800, .literal(2021, 1, 18)),
        (900, .literal(2021, 6, 9)), (1000, .literal(2021, 10, 28)), (1100, .literal(2022, 3, 23)), (1200, .literal(2022, 8, 17)),
        (1400, .literal(2023, 6, 9)), (1600, .literal(2024, 3, 28)), (1800, .literal(2025, 1, 20)), (2000, .literal(2025, 11, 5)),
        (2100, .literal(2026, 4, 3)), (2200, .literal(2026, 8, 27)), (2274, .literal(2026, 12, 11)),
    ]

    /// The oldest day of the section lists (page 4959 of "politic"): under it they hold stand-in
    /// dates of 2001, and the digests of that autumn are plain text, with no links.
    static let agerpresFirstDay = CalendarDay.literal(2017, 12, 12)

    public static func agerpresDigestURL(number: Int) -> URL? {
        URL(string: "https://agerpres.ro/stirile-zilei/\(number)")
    }

    /// Weekdays strictly after `from` up to and including `to` (negative when `to` is earlier).
    public static func weekdaysBetween(_ from: CalendarDay, _ to: CalendarDay) -> Int {
        guard from != to else { return 0 }
        let forward = from < to
        var day = from, count = 0, steps = 0
        while day != to && steps < 20_000 {
            day = day.adding(days: forward ? 1 : -1)
            steps += 1
            if forward ? !day.isWeekend : !day.adding(days: 1).isWeekend { count += 1 }
        }
        return forward ? count : -count
    }

    /// Estimated digest number for a weekday (one digest per weekday; holidays make it drift a
    /// little, which the service corrects from the digest's own title).
    public static func agerpresEstimate(for day: CalendarDay) -> Int {
        guard let known = agerpresAnchors.min(by: { abs(daysBetween($0.day, day)) < abs(daysBetween($1.day, day)) }) else { return 1 }
        return max(1, known.number + weekdaysBetween(known.day, day))
    }

    /// The day a digest covers, from its title "Ştirile zilei - 5 decembrie 2023".
    public static func agerpresDigestDay(html: String) -> CalendarDay? {
        let folded = String(html.prefix(400_000)).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        guard let match = folded.firstMatch(of: /stirile zilei\s*[-–—:]\s*(\d{1,2})\s+([a-z]+)\s+(\d{4})/),
              let month = RomanianDateParser.months[String(match.output.2)] else { return nil }
        return CalendarDay(year: Int(match.output.3) ?? 0, month: month, day: Int(match.output.1) ?? 0)
    }

    /// Article links of `day` in an Agerpres page (`/<section>/YYYY/MM/DD/<slug>--<id>`).
    public static func agerpresArticles(html: String, day: CalendarDay) -> [Article] {
        let datePath = String(format: "/%04d/%02d/%02d/", day.year, day.month, day.day)
        var seen = Set<String>()
        var articles: [Article] = []
        for match in html.matches(of: /<a\b[^>]*?href="([^"]+)"[^>]*>(.*?)<\/a>/.dotMatchesNewlines()) {
            var href = String(match.output.1)
            guard href.contains(datePath) else { continue }
            if href.hasPrefix("/") { href = "https://agerpres.ro" + href }
            guard let url = URL(string: href), url.host()?.hasSuffix("agerpres.ro") == true,
                  seen.insert(URLCanonicalizer.canonical(url)).inserted else { continue }
            let anchor = HTMLText.plainText(String(match.output.2))
            let folded = RomanianText.normalize(anchor)
            let title = anchor.count >= 15 && !folded.hasPrefix("citeste") ? anchor : SitemapParser.title(fromSlug: url)
            articles.append(ArticleListingParser.article(url: url, title: title, summary: "", imageURL: nil,
                                                         published: noon(of: day), author: nil, source: .agerpres, precision: .day))
        }
        return articles
    }

    // MARK: Turning entries into articles

    /// Sitemap entries dated within `day` (Bucharest), as articles.
    public static func articles(from entries: [SitemapEntry], day: CalendarDay, source: NewsSource) -> [Article] {
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard let date = entry.date, day.contains(date), isArticle(entry.url, source: source),
                  seen.insert(URLCanonicalizer.canonical(entry.url)).inserted else { return nil }
            return ArticleListingParser.article(url: entry.url, title: entry.title ?? SitemapParser.title(fromSlug: entry.url),
                                                summary: "", imageURL: entry.imageURL, published: date, author: nil, source: source)
        }
    }

    /// Strict Bucharest-day filter for any article list (API timestamps, URL dates).
    public static func filter(_ articles: [Article], to day: CalendarDay) -> [Article] {
        articles.filter { article in
            guard !isDigi24Show(article.url) else { return false }
            if let urlDay = urlDay(article.url) { return urlDay == day }
            // An unknown date is only when the item was found, not when it was published.
            return article.hasVerifiedDate && day.contains(article.publishedAt)
        }
    }

    /// A `/YYYY/MM/DD/` segment in the URL (Agerpres and many WordPress sites), if any.
    public static func urlDay(_ url: URL) -> CalendarDay? {
        guard let match = url.path().firstMatch(of: /\/((?:19|20)\d{2})\/(\d{2})\/(\d{2})\//) else { return nil }
        return CalendarDay(year: Int(match.output.1) ?? 0, month: Int(match.output.2) ?? 0, day: Int(match.output.3) ?? 0)
    }

    /// Sitemaps also list section, tag and static pages; keep article-looking URLs only.
    static func isArticle(_ url: URL, source: NewsSource) -> Bool {
        let path = url.path()
        if source == .protv { return ProTVArchiveService.isStory(url) }
        guard path.count > 12 else { return false }
        switch source {
        case .observator: return path.hasSuffix(".html")
        case .digi24: return !isDigi24Show(url) && path.range(of: #"-\d{4,}/?$"#, options: .regularExpression) != nil
        case .kanald: return path.range(of: #"-\d{4,}/?$"#, options: .regularExpression) != nil
        case .hotnews: return !path.hasPrefix("/category/") && !path.hasPrefix("/tag/") && !path.hasPrefix("/author/")
        case .agerpres: return true
        default: return !path.hasPrefix("/category/") && !path.hasPrefix("/tag/") && !path.hasPrefix("/author/") && path.count > 1
        }
    }

    /// Digi24's month files of 2012–2018 also name every part of its programmes, national and regional: a quarter of
    /// the addresses, nearly all of them until September 2012. They now lead to the programme's own page, which has
    /// neither the part nor its date (Dec 2026).
    static func isDigi24Show(_ url: URL) -> Bool {
        let path = url.path()
        return (path.hasPrefix("/emisiuni/") || path.hasPrefix("/emisiuni-regionale/")) && SiteGate.site(of: url) == "digi24.ro"
    }

    static func noon(of day: CalendarDay) -> Date { day.start.addingTimeInterval(12 * 3600) }

    /// "2023-12-04T21:00:00" in Bucharest local time (WordPress site time).
    static func localStamp(_ date: Date) -> String {
        let c = CalendarDay.calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }
}
