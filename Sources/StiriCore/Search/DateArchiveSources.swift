import Foundation

/// Endpoints and parsing added after the December 2026 re-probe (live checks with three
/// historical dates: 10 days ago, 2025-05-14 and 2023-12-05):
///
/// - HotNews: `wp-json/wp/v2/posts?after=…&before=…` answers any day (5 Dec 2023: 100+ posts,
///   exact `date_gmt`, Parse.ly author such as "Viorela Marin"). The heavy `yoast_head_json`
///   field (~9 KB per post) made four pages exceed the time budget, so it is no longer requested.
///   Second tier: the per-day sitemap `sitemap.xml?yyyy=2023&mm=12&dd=05` (≈100 URLs of that
///   Bucharest day; `lastmod` is UTC and may be a later edit).
/// - Digi24: `google_news.xml` news sitemap (last ~2 days, titles + exact times) before the
///   monthly `sitemaps/sitemap-articles-YYYY-MM.xml` (2012 →, `lastmod` + image).
/// - Observator: `sitemap-news.php` (last ~36 h, titles + exact times). Older days: the 25
///   numbered `sitemap_articole_N.xml` files are ordered by article id, but `lastmod` is the
///   last edit (an article from 2010 edited in 2022 carries 2022), so a day is matched by its
///   dated entries and then completed by article-id range (`idBracket`).
/// - Kanal D: the current year is split into per-section gzip sitemaps (`sitemap_actualitate`,
///   `sitemap_social`, `sitemap_politica`, …) plus `news-rss.xml` (last ~36 h); earlier years
///   have one `sitemap_YYYY.xml.gz` each.
/// - Agerpres: no sitemap (robots.txt lists none). Weekday digest `/stirile-zilei/<n>` (≈15
///   links) plus section listings `/<section>/<page>` (15 articles per page, newest first,
///   e.g. `/politic/300` = 12 May 2026) located by interpolation search on the page number.
/// - Știrile ProTV: monthly `/sitemap/YYYY.MM.xml`, unchanged (it already worked).
extension DateArchiveProvider {
    // MARK: HotNews

    /// Lighter REST window: no Yoast block, the WordPress maximum of 100 posts per page.
    public static func hotNewsLightURL(for day: CalendarDay, page: Int, perPage: Int = 100) -> URL? {
        let after = localStamp(day.start.addingTimeInterval(-3 * 3600))
        let before = localStamp(day.nextStart.addingTimeInterval(3 * 3600))
        let fields = "id,date,date_gmt,link,title,excerpt,jetpack_featured_media_url,parsely"
        return URL(string: "https://hotnews.ro/wp-json/wp/v2/posts?after=\(after)&before=\(before)"
            + "&per_page=\(perPage)&page=\(max(1, page))&orderby=date&order=desc&_fields=\(fields)")
    }

    /// Per-day sitemap (verified for 2023-12-05: 100 URLs of that day).
    public static func hotNewsDaySitemapURL(for day: CalendarDay) -> URL? {
        URL(string: String(format: "https://hotnews.ro/sitemap.xml?yyyy=%04d&mm=%02d&dd=%02d", day.year, day.month, day.day))
    }

    // MARK: News sitemaps (last ~2 days, with titles and exact times)

    public static let digi24NewsSitemap = URL(string: "https://www.digi24.ro/rss_files/google_news.xml")!
    public static let observatorNewsSitemap = URL(string: "https://observatornews.ro/sitemap-news.php")!

    /// News sitemaps only cover roughly the last two days.
    public static func isRecent(_ day: CalendarDay, now: Date) -> Bool {
        CalendarDay(containing: now).adding(days: -2) <= day
    }

    // MARK: Kanal D

    /// Current-year section sitemaps that carry news articles (programme, promo, film and
    /// regulation pages are left out).
    public static let kanalDSections = [
        "actualitate", "stiri", "social", "politica", "economie", "international", "vremea-meteo",
        "inedit", "sanatate-frumusete", "monden", "vedete", "divertisment", "sport", "interviuri",
    ]

    // MARK: Article ids

    /// The outlet's numeric article id at the end of the URL (Digi24 `-2633479`, Observator
    /// `-670311.html`, Kanal D `-20552473`, HotNews `-1537427`, Agerpres `--1621956`).
    /// Ids grow with publication time. ProTV URLs carry none.
    public static func articleID(_ url: URL) -> Int? {
        let last = url.deletingPathExtension().lastPathComponent
        guard let match = last.firstMatch(of: /-(\d{4,9})$/) else { return nil }
        return Int(match.output.1)
    }

    /// What an outlet's files say about one day.
    public struct ListedDay: Sendable {
        /// Dated by the file itself.
        public var sure: [Article] = []
        /// Maybe of the day: their own page tells (`DateArchiveService.confirm`). Until then they carry
        /// an estimated time and the precision `.day`.
        public var doubtful: [Article] = []
    }

    /// Sitemap entries of `day`.
    ///
    /// Digi24's files give the time of publication, so their dates are all there is to it. (Stories
    /// written days ahead, one in 25, carry far lower numbers than the day's; checked Dec 2026.)
    ///
    /// Observator and Kanal D give the last edit. Numbers grow with time, so the day's own (`idBand`)
    /// show which stories edited later may belong to it, and which ones dated on it are old and were
    /// only saved again. The same goes for the evening before: a story edited after higher numbers
    /// had already appeared, early in the day, may be from then.
    public static func listedDay(from entries: [SitemapEntry], day: CalendarDay, source: NewsSource) -> ListedDay {
        let dated = articles(from: entries, day: day, source: source)
        guard source != .digi24 else { return ListedDay(sure: dated) }
        let anchors = dated.compactMap { article in articleID(article.url).map { (id: $0, date: article.publishedAt) } }.sorted { $0.id < $1.id }
        guard let band = idBand(anchors.map(\.id)) else {
            // Kanal D's own dates were weighed against their neighbours already (`KanalDDates`).
            return source == .kanald ? ListedDay(sure: dated) : ListedDay(doubtful: dated.map { estimated($0, at: $0.publishedAt) })
        }
        let own = anchors.filter { band.contains($0.id) }
        let late = source == .kanald ? [] : editedLate(own, day: day)
        var result = ListedDay()
        for article in dated {
            if let id = articleID(article.url), !band.contains(id) || late.contains(id) {
                result.doubtful.append(estimated(article, at: interpolate(id: id, anchors: own, day: day)))
            } else {
                result.sure.append(article)
            }
        }
        var seen = Set(dated.map(\.id))
        for entry in entries {
            // Dated before the day: it had appeared by then.
            guard let id = articleID(entry.url), band.contains(id), entry.date.map({ $0 >= day.nextStart }) ?? true,
                  isArticle(entry.url, source: source), seen.insert(URLCanonicalizer.canonical(entry.url)).inserted else { continue }
            result.doubtful.append(ArticleListingParser.article(url: entry.url, title: entry.title,
                                                                summary: "", imageURL: entry.imageURL, published: interpolate(id: id, anchors: own, day: day),
                                                                author: nil, source: source, precision: .day))
        }
        return result
    }

    private static func estimated(_ article: Article, at date: Date) -> Article {
        var copy = article
        copy.publishedAt = date
        copy.datePrecision = .day
        return copy
    }

    /// Stories dated over an hour after a higher number, one from before nine in the morning: they
    /// were edited then, and may have appeared the evening before. So may those edited in the night
    /// (14 of 24 checked had).
    static func editedLate(_ anchors: [(id: Int, date: Date)], day: CalendarDay) -> Set<Int> {
        let night = day.start.addingTimeInterval(3 * 3600), morning = day.start.addingTimeInterval(9 * 3600)
        var late = Set<Int>(), earliest = Date.distantFuture
        for anchor in anchors.reversed() {
            if anchor.date < night || earliest < morning && anchor.date.timeIntervalSince(earliest) > 3600 { late.insert(anchor.id) }
            earliest = min(earliest, anchor.date)
        }
        return late
    }

    /// The id range of one day's articles: the largest run of dated ids without a big jump
    /// (a gap over 20× the median gap splits runs), or nil with too few dated ids. An old article
    /// re-saved that day sits far away from the run and is left out.
    static func idBand(_ ids: [Int]) -> ClosedRange<Int>? {
        guard ids.count >= 5 else { return nil }
        let sorted = Array(Set(ids)).sorted()
        guard sorted.count >= 5 else { return nil }
        let gaps = zip(sorted.dropFirst(), sorted).map { $0 - $1 }
        let medianGap = max(1, gaps.sorted()[gaps.count / 2])
        let limit = max(50, medianGap * 20)
        var best = sorted[0]...sorted[0], runStart = sorted[0], bestCount = 1, count = 1
        for (index, gap) in gaps.enumerated() {
            if gap > limit {
                runStart = sorted[index + 1]
                count = 1
            } else {
                count += 1
            }
            if count > bestCount {
                bestCount = count
                best = runStart...sorted[index + 1]
            }
        }
        return best
    }

    /// Publication time of an article edited later, from the ids around it.
    static func interpolate(id: Int, anchors: [(id: Int, date: Date)], day: CalendarDay) -> Date {
        let fallback = noon(of: day)
        guard let after = anchors.firstIndex(where: { $0.id >= id }) else { return anchors.last?.date ?? fallback }
        guard after > 0 else { return anchors[after].date }
        let a = anchors[after - 1], b = anchors[after]
        guard b.id > a.id else { return a.date }
        let fraction = Double(id - a.id) / Double(b.id - a.id)
        let time = a.date.timeIntervalSince1970 + fraction * (b.date.timeIntervalSince1970 - a.date.timeIntervalSince1970)
        let date = Date(timeIntervalSince1970: time)
        return day.contains(date) ? date : fallback
    }

    /// A per-day sitemap (HotNews): every entry belongs to the day; a `lastmod` outside it is a
    /// later edit (or a UTC stamp near midnight) and gets an interpolated time.
    public static func daySitemapArticles(from entries: [SitemapEntry], day: CalendarDay, source: NewsSource) -> [Article] {
        let anchors = entries.compactMap { entry -> (Int, Date)? in
            guard let date = entry.date, day.contains(date), let id = articleID(entry.url) else { return nil }
            return (id, date)
        }.sorted { $0.0 < $1.0 }
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard seen.insert(URLCanonicalizer.canonical(entry.url)).inserted else { return nil }
            let published: Date
            var precision = DatePrecision.second
            if let date = entry.date, day.contains(date) {
                published = date
            } else if let id = articleID(entry.url) {
                published = interpolate(id: id, anchors: anchors, day: day)
                precision = .day
            } else {
                published = noon(of: day)
                precision = .day
            }
            return ArticleListingParser.article(url: entry.url, title: entry.title,
                                                summary: "", imageURL: entry.imageURL, published: published, author: nil, source: source,
                                                precision: precision)
        }
    }

    // MARK: Agerpres section listings

    /// Sections paged as `/<section>/<page>` (verified: `/politic/300`, 15 articles per page).
    public static let agerpresSections = ["politic", "social", "economic"]

    /// Pages per day, measured December 2026 (politic: 300 pages ≈ 215 days).
    static func agerpresPagesPerDay(_ section: String) -> Double {
        switch section {
        case "politic": 1.4
        case "economic": 1.6
        case "politic-extern": 2.2
        case "sanatate", "justitie", "documentare": 0.5
        default: 2.0
        }
    }

    public static func agerpresSectionURL(_ section: String, page: Int) -> URL? {
        URL(string: "https://agerpres.ro/\(section)/\(max(1, page))")
    }

    /// The listing's own articles (links under `/<section>/YYYY/MM/DD/`), with their day.
    /// - Parameter isWhole: also the stories the section shows from others ("social" lists those of
    ///   "administratie" as well); only where the page says which part is its own.
    public static func agerpresListing(html page: String, section: String, isWhole: Bool = false) -> [(day: CalendarDay, article: Article)] {
        // Today's stories stand above and beside every page, also past the last one.
        var html = page[...]
        var isAnySection = false
        if let main = page.range(of: "zone-category_left_top") {
            isAnySection = isWhole
            html = page[main.upperBound..<(page.range(of: "zone-category_right_top", range: main.upperBound..<page.endIndex)?.lowerBound ?? page.endIndex)]
        }
        var seen = Set<String>()
        var items: [(CalendarDay, Article)] = []
        for match in html.matches(of: /<a\b[^>]*?href="([^"]+)"[^>]*>(.*?)<\/a>/.dotMatchesNewlines()) {
            var href = String(match.output.1)
            if href.hasPrefix("/") { href = "https://agerpres.ro" + href }
            guard let url = URL(string: href), url.host()?.hasSuffix("agerpres.ro") == true,
                  isAnySection || url.path().hasPrefix("/\(section)/"), let day = urlDay(url),
                  seen.insert(URLCanonicalizer.canonical(url)).inserted else { continue }
            let anchor = HTMLText.plainText(String(match.output.2))
            let title = anchor.count >= 15 && !RomanianText.normalize(anchor).hasPrefix("citeste") ? anchor : nil
            items.append((day, ArticleListingParser.article(url: url, title: title, summary: "", imageURL: nil,
                                                            published: noon(of: day), author: nil, source: .agerpres, precision: .day)))
        }
        return items
    }

    /// The day a listing page stands for: the median of its own links (sidebar "latest news"
    /// links are a minority and cannot move it).
    public static func medianDay(_ days: [CalendarDay]) -> CalendarDay? {
        guard !days.isEmpty else { return nil }
        return days.sorted()[days.count / 2]
    }

    /// Next page to probe in an interpolation search for `target` on a newest-first listing.
    /// `observed` = (page, its median day) so far; `bounds` keeps the search inside pages known
    /// to be too new (below) and too old (above).
    public static func nextListingPage(target: CalendarDay, today: CalendarDay, observed: [(page: Int, day: CalendarDay)],
                                       pagesPerDay: Double, bounds: ClosedRange<Int>) -> Int {
        let seen = observed.filter { $0.day != target }.sorted { $0.page < $1.page }
        let newer = seen.filter { $0.day > target }, older = seen.filter { $0.day < target }
        func within(_ estimate: Double) -> Int { min(max(Int(estimate.rounded()), bounds.lowerBound), bounds.upperBound) }
        // Between the closest page on each side: in proportion.
        if let before = newer.last, let after = older.first, before.page < after.page {
            return within(Double(before.page) + Double((after.page - before.page) * daysBetween(target, before.day)) / Double(daysBetween(after.day, before.day)))
        }
        // On one side only: on from the closest page at the pace measured last (a section can be
        // three times as full one year as another), a little further than that, to have both sides.
        func rate(_ a: (page: Int, day: CalendarDay), _ b: (page: Int, day: CalendarDay)) -> Double? {
            let days = daysBetween(b.day, a.day)
            return days > 0 && b.page > a.page ? max(0.05, Double(b.page - a.page) / Double(days)) : nil
        }
        if let closest = newer.last {
            let previous = newer.dropLast().last ?? (page: 1, day: today)
            return within(Double(closest.page) + Double(daysBetween(target, closest.day)) * (rate(previous, closest) ?? pagesPerDay) * 1.5)
        }
        if let closest = older.first {
            let next = older.dropFirst().first
            let pace = next.flatMap { rate(closest, $0) } ?? rate((page: 1, day: today), closest) ?? pagesPerDay
            return within(Double(closest.page) - Double(daysBetween(closest.day, target)) * pace * 1.5)
        }
        return within(1 + Double(daysBetween(target, today)) * pagesPerDay)
    }

    /// Whole days from `a` to `b` (negative when `b` is earlier).
    static func daysBetween(_ a: CalendarDay, _ b: CalendarDay) -> Int {
        Int(((b.start.timeIntervalSince1970 - a.start.timeIntervalSince1970) / 86_400).rounded())
    }
}
