import Foundation
import Testing
@testable import StiriCore

@Suite("Date archive search")
struct DateArchiveTests {
    /// 13 Dec 2026, 11:00 Bucharest.
    static let now = Date(timeIntervalSince1970: 1_797_152_400)

    static func day(_ y: Int, _ m: Int, _ d: Int) -> CalendarDay { CalendarDay(year: y, month: m, day: d)! }

    // MARK: Detecting dates in the search field

    @Test("Romanian month names, full and short, with or without dot, any case and diacritics", arguments: [
        ("5 dec 2023", 2023, 12, 5), ("5 decembrie 2023", 2023, 12, 5), ("05 dec. 2023", 2023, 12, 5),
        ("14 mai 2024", 2024, 5, 14), ("1 ian 2025", 2025, 1, 1), ("20 sept 2022", 2022, 9, 20),
        ("3 noi 2021", 2021, 11, 3), ("3 nov 2021", 2021, 11, 3), ("5 DECEMBRIE 2023", 2023, 12, 5),
        ("1 februarie 2024", 2024, 2, 1), ("29 feb 2024", 2024, 2, 29), ("  7 Iulie 2019 ", 2019, 7, 7),
    ])
    func monthNames(text: String, year: Int, month: Int, day: Int) throws {
        let query = try #require(DateQueryParser.parse(text, now: Self.now))
        #expect(query.day == Self.day(year, month, day))
        #expect(query.keywords.isEmpty)
    }

    @Test("Numeric dates", arguments: [
        ("05.12.2023", 2023, 12, 5), ("5.12.2023", 2023, 12, 5), ("05/12/2023", 2023, 12, 5),
        ("05-12-2023", 2023, 12, 5), ("2023-12-05", 2023, 12, 5), ("1.1.2020", 2020, 1, 1),
    ])
    func numeric(text: String, year: Int, month: Int, day: Int) throws {
        let query = try #require(DateQueryParser.parse(text, now: Self.now))
        #expect(query.day == Self.day(year, month, day))
    }

    @Test("Relative shortcuts use the Bucharest calendar")
    func relative() throws {
        #expect(DateQueryParser.parse("azi", now: Self.now)?.day == Self.day(2026, 12, 13))
        #expect(DateQueryParser.parse("astăzi", now: Self.now)?.day == Self.day(2026, 12, 13))
        #expect(DateQueryParser.parse("ieri", now: Self.now)?.day == Self.day(2026, 12, 12))
        #expect(DateQueryParser.parse("Alaltăieri", now: Self.now)?.day == Self.day(2026, 12, 11))
        // 23:30 UTC on 12 Dec is already 13 Dec in Bucharest.
        let lateUTC = Date(timeIntervalSince1970: 1_797_118_200) // 2026-12-12T23:30:00Z
        #expect(DateQueryParser.parse("azi", now: lateUTC)?.day == Self.day(2026, 12, 13))
    }

    @Test("Date plus keywords keeps the keywords (with diacritics) for filtering")
    func dateWithKeywords() throws {
        let query = try #require(DateQueryParser.parse("5 dec 2023 buget", now: Self.now))
        #expect(query.day == Self.day(2023, 12, 5))
        #expect(query.keywords == "buget")
        let before = try #require(DateQueryParser.parse("Ciolacu Lockheed 05.12.2023", now: Self.now))
        #expect(before.keywords == "Ciolacu Lockheed")
        let diacritics = try #require(DateQueryParser.parse("ieri Iași", now: Self.now))
        #expect(diacritics.keywords == "Iași")
        #expect(query.text(for: query.day.adding(days: 1)) == "6 dec 2023 buget")
    }

    @Test("Ordinary searches are never exact-day queries", arguments: [
        "buget 2027", "2027", "Iohannis", "5 2023", "dec 2023", "5 dec", "mai 2024 alegeri", "1989 revolutie",
        "31.02.2023", "32 dec 2023", "5 decor 2023", "2023-13-01", "12345", "azimut", "ierarhie", "pensii 2026 calcul",
        "05.12.23", "Legea 5/2023",
    ])
    func notDates(text: String) {
        #expect(DateQueryParser.parse(text, now: Self.now) == nil, "\(text)")
    }

    // MARK: Calendar days

    @Test("Day window is 00:00:00–23:59:59 Europe/Bucharest, DST-aware")
    func dayWindow() {
        let winter = Self.day(2023, 12, 5)
        #expect(winter.start == Date(timeIntervalSince1970: 1_701_727_200)) // 2023-12-04T22:00:00Z
        #expect(winter.end == Date(timeIntervalSince1970: 1_701_813_599))   // 2023-12-05T21:59:59Z
        let summer = Self.day(2024, 5, 14)
        #expect(summer.start == Date(timeIntervalSince1970: 1_715_634_000)) // 2024-05-13T21:00:00Z
        // 25 Oct 2026: clocks go back, the day has 25 hours.
        let dst = Self.day(2026, 10, 25)
        #expect(dst.nextStart.timeIntervalSince(dst.start) == 25 * 3600)
        #expect(winter.contains(winter.start))
        #expect(winter.contains(winter.end))
        #expect(!winter.contains(winter.nextStart))
        #expect(!winter.contains(winter.start.addingTimeInterval(-1)))
        #expect(winter.title == "5 Decembrie 2023")
        #expect(winter.queryText == "5 dec 2023")
        #expect(winter.adding(days: -5) == Self.day(2023, 11, 30))
        #expect(Self.day(2024, 2, 28).adding(days: 1) == Self.day(2024, 2, 29))
        #expect(CalendarDay(year: 2023, month: 2, day: 29) == nil)
        #expect(Self.day(2023, 12, 9).isWeekend && !Self.day(2023, 12, 5).isWeekend)
    }

    // MARK: Endpoints

    @Test("HotNews WordPress window brackets the Bucharest day, paged")
    func hotNewsURL() throws {
        let url = try #require(DateArchiveProvider.hotNewsURL(for: Self.day(2023, 12, 5), page: 2))
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let value = { (name: String) in items.first { $0.name == name }?.value }
        #expect(url.host() == "hotnews.ro" && url.path() == "/wp-json/wp/v2/posts")
        #expect(value("after") == "2023-12-04T21:00:00")
        #expect(value("before") == "2023-12-06T03:00:00")
        #expect(value("per_page") == "50" && value("page") == "2" && value("orderby") == "date")
        #expect(value("_fields")?.contains("date_gmt") == true)
    }

    @Test("Monthly, yearly and digest archive URLs for the other outlets")
    func archiveURLs() {
        let day = Self.day(2023, 12, 5)
        #expect(DateArchiveProvider.digi24SitemapURL(for: day)?.absoluteString == "https://www.digi24.ro/sitemaps/sitemap-articles-2023-12.xml")
        #expect(DateArchiveProvider.proTVSitemapURL(for: day)?.absoluteString == "https://stirileprotv.ro/sitemap/2023.12.xml")
        #expect(DateArchiveProvider.kanalDSitemapURLs(for: day, now: Self.now).map(\.absoluteString)
            == ["https://cdn.knd.ro/media/sitemaps/kanald.ro/sitemap_2023.xml.gz"])
        let recent = DateArchiveProvider.kanalDSitemapURLs(for: Self.day(2026, 12, 12), now: Self.now)
        #expect(recent.first == DateArchiveProvider.kanalDNewsSitemap)
        let earlierThisYear = DateArchiveProvider.kanalDSitemapURLs(for: Self.day(2026, 3, 2), now: Self.now)
        #expect(!earlierThisYear.contains(DateArchiveProvider.kanalDNewsSitemap))
        #expect(DateArchiveProvider.agerpresDigestURL(number: 2274)?.absoluteString == "https://agerpres.ro/stirile-zilei/2274")
    }

    @Test("Agerpres digest numbers follow weekdays from the verified anchors")
    func agerpresEstimate() {
        // Verified live: 2274 = Thu 11 Dec 2026, 2273 = 10 Dec, 2269 = Fri 4 Dec, 2000 = 5 Nov 2025.
        #expect(DateArchiveProvider.agerpresEstimate(for: Self.day(2026, 12, 10)) == 2273)
        #expect(DateArchiveProvider.agerpresEstimate(for: Self.day(2026, 12, 7)) == 2270)
        #expect(DateArchiveProvider.agerpresEstimate(for: Self.day(2026, 12, 4)) == 2269)
        // Holidays make the estimate drift a few numbers; the service corrects from the title.
        let estimate = DateArchiveProvider.agerpresEstimate(for: Self.day(2025, 11, 5))
        #expect(abs(estimate - 2000) <= 15)
        // Read live: 669 = 14 Jul 2020, 599 = 1 Apr 2020. Counted from 2026 alone the first came out as 601.
        #expect(abs(DateArchiveProvider.agerpresEstimate(for: Self.day(2020, 7, 14)) - 669) <= 3)
        #expect(DateArchiveProvider.agerpresEstimate(for: Self.day(2020, 4, 1)) == 599)
        #expect(DateArchiveProvider.weekdaysBetween(Self.day(2026, 12, 4), Self.day(2026, 12, 7)) == 1)
        #expect(DateArchiveProvider.weekdaysBetween(Self.day(2026, 12, 7), Self.day(2026, 12, 4)) == -1)
    }

    @Test("Agerpres digest: day from the title, only that day's links")
    func agerpresDigest() throws {
        let html = """
        <html><head><title>Ştirile zilei - 5 decembrie 2023 | AGERPRES</title></head><body>
        <h1>Ştirile zilei - 5 decembrie 2023</h1>
        <h3>Ciolacu în SUA: joint-venture pentru mentenanța avioanelor F-16</h3>
        <a href="https://agerpres.ro/politic/2023/12/05/ciolacu-in-sua-joint-venture-pentru-mentenanta-f-16--1211001">Citeşte ştirea</a>
        <a href="/2023/12/05/ministerul-sanatatii-declara-epidemie-de-rujeola--1211002">Ministerul Sănătății declară epidemie de rujeolă</a>
        <a href="https://agerpres.ro/sport/2023/12/06/fotbal-meci-de-miercuri--1211100">Fotbal: meci de miercuri seara</a>
        <a href="https://agerpres.ro/politic/2023/12/05/ciolacu-in-sua-joint-venture-pentru-mentenanta-f-16--1211001">duplicate</a>
        </body></html>
        """
        let day = Self.day(2023, 12, 5)
        #expect(DateArchiveProvider.agerpresDigestDay(html: html) == day)
        let articles = DateArchiveProvider.agerpresArticles(html: html, day: day)
        #expect(articles.count == 2)
        #expect(articles[0].title == "Ciolacu in sua joint venture pentru mentenanta f 16")
        #expect(articles[1].title == "Ministerul Sănătății declară epidemie de rujeolă")
        #expect(articles[1].url.absoluteString.hasPrefix("https://agerpres.ro/2023/12/05/"))
        #expect(articles.allSatisfy { day.contains($0.publishedAt) && $0.source == .agerpres })
    }

    // MARK: Sitemaps

    static let digiSitemap = """
    <?xml version="1.0" encoding="UTF-8"?>
    <urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:image="http://www.google.com/schemas/sitemap-image/1.1">
    <url><loc>https://www.digi24.ro/stiri/actualitate/ciolacu-lockheed-martin-f16-2633479</loc>
      <xhtml:link rel="alternate" media="only screen and (max-width: 640px)" href="https://m.digi24.ro/x"/>
      <lastmod>2023-12-05T23:52:00+02:00</lastmod><changefreq>daily</changefreq>
      <image:image><image:loc>https://s.iw.ro/f16.jpg</image:loc><image:title><![CDATA[Ciolacu, în SUA: discuții cu Lockheed Martin despre F-16]]></image:title></image:image>
    </url>
    <url><loc>https://www.digi24.ro/stiri/externe/stire-de-pe-6-decembrie-2633600</loc><lastmod>2023-12-06T00:10:00+02:00</lastmod></url>
    <url><loc>https://www.digi24.ro/stiri/economie/rujeola-epidemie-nationala-2633400</loc><lastmod>2023-12-05T00:00:00+02:00</lastmod>
      <image:image><image:loc>https://s.iw.ro/r.jpg</image:loc><image:caption>Ministerul S&#259;n&#259;t&#259;&#539;ii &amp; epidemia</image:caption></image:image></url>
    <url><loc>https://www.digi24.ro/stiri/economie/stire-de-pe-4-decembrie-2633300</loc><lastmod>2023-12-04T23:59:59+02:00</lastmod></url>
    <url><loc>https://www.digi24.ro/stiri/actualitate</loc><lastmod>2023-12-05T12:00:00+02:00</lastmod></url>
    <url><loc>https://www.digi24.ro/stiri/actualitate/stire-in-utc-2633500</loc><lastmod>2023-12-05T21:30:00Z</lastmod></url>
    </urlset>
    """

    @Test("Sitemap scanner reads loc, lastmod, image title/caption and filters the exact Bucharest day")
    func sitemapDayFilter() throws {
        let entries = SitemapParser.entries(Data(Self.digiSitemap.utf8))
        #expect(entries.count == 6)
        #expect(entries[0].title == "Ciolacu, în SUA: discuții cu Lockheed Martin despre F-16")
        #expect(entries[0].imageURL?.absoluteString == "https://s.iw.ro/f16.jpg")
        #expect(entries[2].title == "Ministerul Sănătății & epidemia")
        let day = Self.day(2023, 12, 5)
        let articles = DateArchiveProvider.articles(from: entries, day: day, source: .digi24)
        // 23:52 and 00:00 local are in; 00:10 next day, 23:59:59 the day before and the section page are out;
        // 21:30Z = 23:30 Bucharest is in.
        #expect(Set(articles.map(\.url.lastPathComponent))
            == ["ciolacu-lockheed-martin-f16-2633479", "rujeola-epidemie-nationala-2633400", "stire-in-utc-2633500"])
        let utc = try #require(articles.first { $0.url.lastPathComponent == "stire-in-utc-2633500" })
        #expect(utc.title == "Stire in utc")
    }

    @Test("ProTV sitemap without titles gets readable slug headlines")
    func slugTitles() throws {
        #expect(SitemapParser.title(fromSlug: URL(string: "https://stirileprotv.ro/stiri/actualitate/tragedie-la-iasi-vatman.html")!)
            == "Tragedie la iasi vatman")
        #expect(SitemapParser.title(fromSlug: URL(string: "https://observatornews.ro/extern/roman-mort-madrid-369795.html")!)
            == "Roman mort madrid")
        #expect(SitemapParser.title(fromSlug: URL(string: "https://agerpres.ro/2026/12/11/busoi---noul-ministru--1621439")!)
            == "Busoi noul ministru")
    }

    @Test("Truncated sitemap (HTTP Range probe) still yields complete entries")
    func truncatedSitemap() {
        let data = Data(Self.digiSitemap.utf8)
        let cut = data.prefix(700)
        let entries = SitemapParser.entries(cut)
        #expect(!entries.isEmpty)
        #expect(entries.allSatisfy { $0.url.absoluteString.hasPrefix("https://www.digi24.ro/") })
    }

    @Test("Observator: numbered sitemaps sorted, binary search picks the file covering the day")
    func observatorSearch() throws {
        let index = """
        <sitemapindex><sitemap><loc>https://observatornews.ro/o_cache/sitemap/sitemap_articole_25.xml</loc><lastmod>2026-12-13T10:00:00+02:00</lastmod></sitemap>
        <sitemap><loc>https://observatornews.ro/o_cache/sitemap/sitemap_categories.xml</loc></sitemap>
        <sitemap><loc>https://observatornews.ro/o_cache/sitemap/sitemap_articole_1.xml</loc></sitemap>
        <sitemap><loc>https://observatornews.ro/o_cache/sitemap/sitemap_articole_3.xml</loc></sitemap>
        <sitemap><loc>https://observatornews.ro/o_cache/sitemap/sitemap_articole_2.xml</loc></sitemap></sitemapindex>
        """
        let files = DateArchiveProvider.observatorArticleSitemaps(fromIndex: Data(index.utf8))
        #expect(files.map(\.number) == [1, 2, 3, 25])

        func date(_ s: String) -> Date { RomanianDateParser.date(from: s)! }
        let starts = [date("2020-01-01T00:00:00+02:00"), date("2020-06-11T13:00:00+03:00"),
                      date("2023-11-28T08:00:00+02:00"), date("2023-12-12T09:00:00+02:00")]
        #expect(DateArchiveProvider.sitemapIndex(for: Self.day(2023, 12, 5), starts: starts) == 2)
        #expect(DateArchiveProvider.sitemapIndex(for: Self.day(2026, 12, 12), starts: starts) == 3)
        #expect(DateArchiveProvider.sitemapIndex(for: Self.day(2020, 3, 1), starts: starts) == 0)

        // A few edited articles with later lastmod values do not move the representative start.
        let probe = """
        <url><loc>https://observatornews.ro/social/a-368771.html</loc><lastmod>2020-06-11T14:43:50+03:00</lastmod></url>
        <url><loc>https://observatornews.ro/social/b-368772.html</loc><lastmod>2021-08-04T10:00:00+03:00</lastmod></url>
        <url><loc>https://observatornews.ro/social/c-368773.html</loc><lastmod>2020-06-11T14:46:38+03:00</lastmod></url>
        """
        let start = try #require(DateArchiveProvider.representativeStart(of: SitemapParser.entries(Data(probe.utf8))))
        #expect(CalendarDay(containing: start) == Self.day(2020, 6, 11))
    }

    @Test("Kanal D gzip sitemap: inflated in pure Swift, strict day boundaries")
    func kanalDGzip() throws {
        let gz = try Fixture.data("sitemap_kanald_2023.xml.gz")
        #expect(Gzip.isGzip(gz))
        let xml = try #require(Gzip.decompress(gz))
        let entries = SitemapParser.entries(xml)
        #expect(entries.count == 45)
        let articles = DateArchiveProvider.articles(from: entries, day: Self.day(2023, 12, 5), source: .kanald)
        #expect(articles.map(\.title) == ["Stire dupa miezul noptii", "Bugetul pe 2024 adoptat de guvern", "Ultima stire a zilei"])
    }

    @Test("Gzip: stored blocks, fixed Huffman, header flags and corrupt input")
    func gzipVariants() throws {
        let stored = try #require(Gzip.decompress(try Fixture.data("gzip_stored.gz")))
        #expect(String(decoding: stored, as: UTF8.self) == "<urlset>stored block</urlset>")
        let fixed = try #require(Data(base64Encoded: "H4sIAAAAAAAC/wsuySzKVAgoyg8J01FwyUzPNDLRUfBPKk4tKkssyS9S0FUoBqtAIgHGXhFzMwAAAA=="))
        #expect(String(decoding: try #require(Gzip.decompress(fixed)), as: UTF8.self)
            == "Stiri ProTV, Digi24, Observator - stiri stiri stiri")
        #expect(Gzip.decompress(Data("not gzip at all, plain xml".utf8)) == nil)
        var corrupt = try Fixture.data("sitemap_kanald_2023.xml.gz")
        corrupt.removeLast(corrupt.count / 2)
        #expect(Gzip.decompress(corrupt) == nil)
        #expect(Gzip.decompress(try Fixture.data("sitemap_kanald_2023.xml.gz"), limit: 1000) == nil)
    }

    // MARK: Strict filtering

    @Test("Strict day filter: API timestamps and URL date segments, Bucharest time")
    func strictFilter() {
        let day = Self.day(2023, 12, 5)
        func article(_ url: String, _ date: Date) -> Article {
            ArticleListingParser.article(url: URL(string: url)!, title: "Titlu suficient de lung", summary: "", imageURL: nil,
                                         published: date, author: nil, source: .hotnews)
        }
        let inside = article("https://hotnews.ro/a-1", day.start.addingTimeInterval(60))
        let lateUTC = article("https://hotnews.ro/b-2", Date(timeIntervalSince1970: 1_701_813_000)) // 21:50Z = 23:50 local
        let nextDay = article("https://hotnews.ro/c-3", day.nextStart)
        let urlSaysOtherDay = article("https://agerpres.ro/x/2023/12/06/stire--1", day.start.addingTimeInterval(3600))
        let urlSaysThisDay = article("https://agerpres.ro/x/2023/12/05/stire--2", day.start.addingTimeInterval(-3600))
        let kept = DateArchiveProvider.filter([inside, lateUTC, nextDay, urlSaysOtherDay, urlSaysThisDay], to: day)
        #expect(kept.map(\.id) == [inside.id, lateUTC.id, urlSaysThisDay.id])
        #expect(DateArchiveProvider.urlDay(URL(string: "https://agerpres.ro/politic/2023/12/05/x--1")!) == day)
        #expect(DateArchiveProvider.urlDay(URL(string: "https://hotnews.ro/buget-2023-12345")!) == nil)
    }

    @Test("HotNews date-window JSON is parsed and filtered to the day")
    func hotNewsDayJSON() {
        let json = """
        [{"date":"2023-12-05T23:54:00","date_gmt":"2023-12-05T21:54:00","link":"https://hotnews.ro/oms-taxe-alcool-29528",
          "title":{"rendered":"OMS recomandă creșterea taxelor pe alcool"},"excerpt":{"rendered":"<p>Rezumat</p>"},
          "parsely":{"meta":{"author":[{"name":"Ionuț Baiaș"}]}}},
         {"date":"2023-12-06T00:30:00","date_gmt":"2023-12-05T22:30:00","link":"https://hotnews.ro/stire-de-miercuri-29600",
          "title":{"rendered":"Știre publicată miercuri după miezul nopții"}},
         {"date":"2023-12-04T23:30:00","date_gmt":"2023-12-04T21:30:00","link":"https://hotnews.ro/stire-de-luni-29400",
          "title":{"rendered":"Știre publicată luni seara târziu în noapte"}}]
        """
        let parsed = WordPressPostsParser.articles(from: Data(json.utf8), source: .hotnews, now: Self.now)
        let kept = DateArchiveProvider.filter(parsed, to: Self.day(2023, 12, 5))
        #expect(kept.count == 1)
        #expect(kept.first?.author == "Ionuț Baiaș")
    }

    @Test("Future days are refused without any network request")
    func futureDay() async {
        let service = DateArchiveService(perSourceTimeout: .milliseconds(10))
        let result = await service.articles(on: Self.day(2030, 1, 1), now: Self.now)
        #expect(result.articles.isEmpty)
        #expect(result.statuses.count == NewsSource.builtIn.count)
        #expect(result.statuses.values.allSatisfy { if case .unavailable = $0 { true } else { false } })
    }
}
