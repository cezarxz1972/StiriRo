import Foundation
import Testing
@testable import StiriCore

@Suite("RSS parsing")
struct RSSParsingTests {
    @Test("Digi24, ProTV and Observator feed captures parse with titles, links, dates and images", arguments: [NewsSource.digi24, .protv, .observator])
    func parsesLiveCaptures(source: NewsSource) throws {
        let articles = try Fixture.articles(source)
        #expect(articles.count >= 40)
        for article in articles {
            #expect(!article.title.isEmpty)
            #expect(article.url.host() != nil)
            #expect(article.imageURL != nil, "every item in these feeds has an <enclosure>")
            #expect(article.source == source)
        }
        // Dates are parsed (not all defaulted to the capture moment).
        let distinctDates = Set(articles.map(\.publishedAt))
        #expect(distinctDates.count > articles.count / 2)
    }

    @Test("Digi24 RFC 822 dates with +0200 offset parse to the right instant")
    func parsesTimezoneOffsets() throws {
        let xml = """
        <rss><channel><item><title><![CDATA[Test]]></title><link>https://www.digi24.ro/stiri/a-1234567</link>
        <pubDate>Sat, 12 Dec 2026 22:59:22 +0200</pubDate></item></channel></rss>
        """
        let items = try RSSParser.parse(Data(xml.utf8))
        let article = try #require(FeedItemMapper.articles(from: items, source: .digi24, now: .distantFuture).first)
        #expect(article.publishedAt == (try Date("2026-12-12T20:59:22Z", strategy: .iso8601)))
    }

    @Test("HTML entities inside CDATA are decoded (Observator)")
    func decodesEntities() throws {
        let observator = try Fixture.articles(.observator)
        #expect(!observator.contains { $0.summary.contains("&acirc;") || $0.summary.contains("&icirc;") })
        #expect(observator.contains { $0.summary.contains("â") || $0.summary.contains("î") })
    }

    @Test("Enclosure URLs keep their query strings (ProTV image CDN)")
    func keepsImageQuery() throws {
        let protv = try Fixture.articles(.protv)
        let image = try #require(protv.first?.imageURL)
        #expect(image.query()?.contains("w=") == true)
        #expect(!image.absoluteString.contains("&amp;"))
    }

    @Test("Media RSS thumbnails are used when there is no enclosure")
    func mediaContentFallback() throws {
        let xml = """
        <rss xmlns:media="http://search.yahoo.com/mrss/"><channel><item><title>T</title>
        <link>https://observatornews.ro/x/abc-123456.html</link><media:content url="https://img.test/a.jpg" medium="image"/>
        </item></channel></rss>
        """
        let items = try RSSParser.parse(Data(xml.utf8))
        #expect(items.first?.imageURL == "https://img.test/a.jpg")
    }

    @Test("Malformed XML throws instead of crashing")
    func malformed() {
        #expect(throws: RSSParser.ParseError.self) {
            try RSSParser.parse(Data("<rss><channel><item><title>oops".utf8))
        }
    }

    @Test("Categories map from RSS tags and Digi24 URL paths")
    func categories() throws {
        let digi = try Fixture.articles(.digi24)
        #expect(digi.contains { $0.category == .politica })
        #expect(digi.contains { $0.category == .extern })
        let protv = try Fixture.articles(.protv)
        #expect(protv.filter { $0.rawCategory == "Știri externe" }.allSatisfy { $0.category == .extern })
        #expect(protv.filter { $0.rawCategory == "Știri Politice" }.allSatisfy { $0.category == .politica })
        #expect(protv.filter { $0.rawCategory == "iLikeIT" }.allSatisfy { $0.category == .techStiinta })
    }

    @Test("Advertorials and horoscopes are flagged as noise")
    func noise() throws {
        let protv = try Fixture.articles(.protv)
        #expect(protv.filter { $0.title.hasPrefix("(P)") }.allSatisfy { $0.isNoise })
        #expect(protv.filter { $0.title.lowercased().hasPrefix("horoscop") }.allSatisfy { $0.isNoise })
        #expect(protv.contains { !$0.isNoise })
        let url = URL(fileURLWithPath: "/")
        #expect(NoiseFilter.isNoise(title: "P: Oferta lunii", rawCategory: nil, url: url))
        #expect(!NoiseFilter.isNoise(title: "Guvernul a adoptat bugetul", rawCategory: "Politică", url: url))
    }

    @Test("Canonical URLs drop www, query, fragment and trailing slash")
    func canonicalURL() throws {
        let url = try #require(URL(string: "http://www.Digi24.ro/stiri/a-1/?utm_source=x#top"))
        #expect(URLCanonicalizer.canonical(url) == "https://digi24.ro/stiri/a-1")
    }
}
