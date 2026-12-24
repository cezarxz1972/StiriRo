import Foundation
import Testing
@testable import StiriCore

@Suite("All-time archive search")
struct ArchiveSearchTests {
    // MARK: Endpoints

    @Test("Search addresses: paging, encoded diacritics, and nothing robots.txt closes to programs")
    func endpoints() throws {
        for source in [NewsSource.digi24, .protv, .observator, .hotnews] {
            let first = ArchiveSearchProvider.endpoints(for: source, query: "Klaus Iohannis", page: 1)
            let second = ArchiveSearchProvider.endpoints(for: source, query: "Klaus Iohannis", page: 2)
            #expect(!first.isEmpty, "\(source)")
            #expect(first.first?.url != second.first?.url, "\(source) page 2 must differ")
            #expect(first.allSatisfy { $0.url.scheme == "https" })
        }
        let digi = ArchiveSearchProvider.endpoints(for: .digi24, query: "Știri Iași", page: 3)
        #expect(digi.first?.url.absoluteString == "https://www.digi24.ro/cautare?q=%C8%98tiri%20Ia%C8%99i&p=3")
        let obs = ArchiveSearchProvider.endpoints(for: .observator, query: "Știri Iași", page: 2)
        #expect(obs.first?.url.absoluteString == "https://observatornews.ro/articole-despre/stiri+iasi/?p=2")
        let hot = try #require(ArchiveSearchProvider.endpoints(for: .hotnews, query: "buget", page: 1).first)
        #expect(hot.format == .wordpressJSON)
        #expect(hot.url.absoluteString.contains("wp-json/wp/v2/posts?search=buget&page=1"))
        // Without a period no recency filter is sent.
        for source in NewsSource.builtIn {
            for endpoint in ArchiveSearchProvider.endpoints(for: source, query: "x", page: 1) {
                let text = endpoint.url.absoluteString
                #expect(!text.contains("after=") && !text.contains("before="))
                #expect(source == .digi24 || !text.contains("/cautare"))
            }
        }
        #expect(ArchiveSearchProvider.endpoints(for: .digi24, query: "   ", page: 1).isEmpty)
    }

    // MARK: Parsing per outlet

    @Test("HotNews WordPress JSON: exact GMT date, Parse.ly author, image")
    func hotnewsJSON() throws {
        let json = """
        [{"date":"2023-05-14T13:22:31","date_gmt":"2023-05-14T10:22:31","link":"https://hotnews.ro/buget-2023-dezbatere-123456",
          "title":{"rendered":"Bugetul pe 2023 &#8211; dezbatere"},"excerpt":{"rendered":"<p>Rezumat <b>scurt</b></p>"},
          "jetpack_featured_media_url":"https://hotnews.ro/wp-content/uploads/a.jpg",
          "parsely":{"meta":{"author":[{"@type":"Person","name":"Ana Teșcan"}]}}},
         {"date":"2019-02-01T08:00:00","link":"https://hotnews.ro/arhiva-2019-654321","title":{"rendered":"Arhivă din 2019"},
          "yoast_head_json":{"author":"Redacția HotNews"}}]
        """
        let articles = ArchiveSearchProvider.parse(Data(json.utf8), format: .wordpressJSON, source: .hotnews, now: Fixture.captureDate)
        #expect(articles.count == 2)
        #expect(articles[0].title == "Bugetul pe 2023 – dezbatere")
        #expect(articles[0].author == "Ana Teșcan")
        #expect(articles[0].publishedAt == Date(timeIntervalSince1970: 1_684_059_751)) // 2023-05-14T10:22:31Z
        #expect(articles[0].imageURL?.absoluteString == "https://hotnews.ro/wp-content/uploads/a.jpg")
        #expect(articles[1].author == "Redacția HotNews")
        #expect(Calendar.current.component(.year, from: articles[1].publishedAt) == 2019)
    }

    @Test("Digi24 search page: dd.MM.yyyy HH:mm dates and bylines")
    func digiHTML() {
        let html = """
        <div class="article"><a href="/stiri/actualitate/politica/fuziune-forta-dreptei-pnl-orban-4069359">
        <img src="https://s.digi24.ro/a.jpg"></a><h2><a href="/stiri/actualitate/politica/fuziune-forta-dreptei-pnl-orban-4069359">Forța Dreptei a aprobat fuziunea cu PNL</a></h2>
        <span class="article-author">De Ion Popescu</span><time>07.12.2021 14:05</time></div>
        <div class="article"><h2><a href="/stiri/externe/ambasadorul-romaniei-in-sua-demisie-4068097">Ambasadorul României în SUA și-a dat demisia</a></h2>
        <time datetime="2016-03-02T09:15:42+02:00">2 martie 2016</time></div>
        """
        let articles = ArchiveSearchProvider.parse(Data(html.utf8), format: .html, source: .digi24, now: Fixture.captureDate)
        #expect(articles.count == 2)
        #expect(articles[0].author == "Ion Popescu")
        #expect(RomanianDateParser.parse("07.12.2021 14:05")?.date == articles[0].publishedAt)
        #expect(articles[1].publishedAt == Date(timeIntervalSince1970: 1_456_902_942)) // 2016-03-02T07:15:42Z
    }

    @Test("Observator topic archive: \"pe 23.06.2020 la 23:15\"")
    func observatorHTML() throws {
        let html = """
        <li><a href="https://observatornews.ro/social/restaurante-inchise-coronavirus-371949.html">Restaurantele ar putea rămâne închise din cauza infectărilor</a>
        <span class="date">pe 23.06.2020 la 23:15</span></li>
        """
        let article = try #require(ArchiveSearchProvider.parse(Data(html.utf8), format: .html, source: .observator, now: Fixture.captureDate).first)
        let expected = try #require(RomanianDateParser.parse("23.06.2020 23:15"))
        #expect(article.publishedAt == expected.date)
        #expect(expected.precision == .minute)
    }

    @Test("ProTV, Agerpres and Kanal D listings parse with long-form, URL and ISO dates")
    func otherOutlets() throws {
        let protv = """
        <article><a href="https://stirileprotv.ro/stiri/actualitate/guvernul-a-adoptat-bugetul-pe-anul-viitor.html">Guvernul a adoptat bugetul pe anul viitor</a>
        <div class="article-date">2 Noiembrie 2024, 18:05</div><span class="author">Autor: Maria Pop</span></article>
        """
        let p = try #require(ArchiveSearchProvider.parse(Data(protv.utf8), format: .html, source: .protv, now: Fixture.captureDate).first)
        #expect(p.author == "Maria Pop")
        #expect(RomanianDate_iso(p.publishedAt) == "2024-11-02 18:05")

        let agerpres = """
        <a href="https://agerpres.ro/politica/2018/05/14/presedintele-a-promulgat-legea-bugetului--1234567">Președintele a promulgat legea bugetului de stat</a>
        """
        let a = try #require(ArchiveSearchProvider.parse(Data(agerpres.utf8), format: .html, source: .agerpres, now: Fixture.captureDate).first)
        #expect(RomanianDate_iso(a.publishedAt).hasPrefix("2018-05-14"))

        let kanald = """
        <div class="item"><a href="https://www.kanald.ro/accident-grav-pe-autostrada-soarelui-1234567">Accident grav pe Autostrada Soarelui în weekend</a>
        <span>14 mai 2023</span></div>
        """
        let k = try #require(ArchiveSearchProvider.parse(Data(kanald.utf8), format: .html, source: .kanald, now: Fixture.captureDate).first)
        #expect(RomanianDate_iso(k.publishedAt).hasPrefix("2023-05-14"))
    }

    @Test("Romanian date formats", arguments: [
        ("14 Mai 2023", "2023-05-14 12:00", RomanianDateParser.Precision.day),
        ("2 noiembrie 2024, 18:05", "2024-11-02 18:05", .minute),
        ("Duminică, 14 mai 2023 ora 10:22", "2023-05-14 10:22", .minute),
        ("pe 23.06.2020 la 23:15", "2020-06-23 23:15", .minute),
        ("12-12-2026 23:08:41", "2026-12-12 23:08", .second),
        ("2023-05-14T10:22:31+03:00", "2023-05-14 10:22", .second),
    ])
    func dates(_ input: String, _ expected: String, _ precision: RomanianDateParser.Precision) throws {
        let result = try #require(RomanianDateParser.parse(input))
        #expect(RomanianDate_iso(result.date) == expected)
        #expect(result.precision == precision)
    }

    @Test("Garbage never parses as a date", arguments: ["", "azi", "99.99.2020", "31 florar 2020", "1 mai 1850"])
    func badDates(_ input: String) {
        #expect(RomanianDateParser.parse(input) == nil)
    }
}

/// "yyyy-MM-dd HH:mm" in Bucharest time.
func RomanianDate_iso(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = RomanianDateParser.timeZone
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter.string(from: date)
}
