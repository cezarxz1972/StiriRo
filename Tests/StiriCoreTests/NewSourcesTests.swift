import Foundation
import Testing
@testable import StiriCore

@Suite("Agerpres, Kanal D and HotNews")
struct NewSourcesTests {
    @Test("Kanal D and HotNews RSS captures parse")
    func rssFeeds() throws {
        for source in [NewsSource.kanald, .hotnews] {
            let articles = try Fixture.articles(source)
            #expect(articles.count >= 18, "\(source)")
            #expect(articles.allSatisfy { !$0.title.isEmpty && $0.source == source })
            #expect(Set(articles.map(\.publishedAt)).count > articles.count / 2)
        }
        // Kanal D ships <enclosure> images; HotNews RSS has none (filled from the homepage).
        #expect(try Fixture.articles(.kanald).allSatisfy { $0.imageURL != nil })
        #expect(try Fixture.articles(.hotnews).allSatisfy { $0.imageURL == nil })
    }

    @Test("Agerpres articles are built from its homepage with titles, images, dates and summaries")
    func agerpresHomepageFeed() throws {
        let articles = try Fixture.articles(.agerpres)
        #expect(articles.count >= 25)
        #expect(articles.allSatisfy { $0.title.count >= 15 && $0.url.host()?.hasSuffix("agerpres.ro") == true })
        #expect(articles.count { $0.imageURL != nil } >= articles.count * 3 / 4)
        #expect(articles.count { !$0.summary.isEmpty } >= articles.count / 3)
        // "12-12-2026 23:08" stamps are read as Romania local time (UTC+2).
        let volei = try #require(articles.first { $0.slug.contains("volei-feminin-cs-dinamo") })
        #expect(volei.publishedAt == (try Date("2026-12-12T21:08:00Z", strategy: .iso8601)))
        #expect(volei.title.hasPrefix("Volei feminin: CS Dinamo București"))
        #expect(volei.imageURL?.absoluteString == "https://agerpres.ro/data/202612/20261212231538_864032.jpg")
        #expect(volei.category == .sport)
    }

    @Test("HotNews thumbnails come from its homepage for feed items")
    func hotnewsHomepageImages() throws {
        let images = HomepageImageParser.images(html: try Fixture.string("home_hotnews.html"), source: .hotnews)
        let articles = try Fixture.articles(.hotnews)
        let covered = articles.count { images[$0.slug] != nil }
        #expect(covered >= 12, "\(covered) of \(articles.count) feed items have a homepage image (the rest use og:image)")
        let consilier = try #require(articles.first { $0.slug.hasPrefix("consilier-al-departamentului") })
        #expect(images[consilier.slug]?.host() == "hotnews.ro")
        #expect(images.values.allSatisfy { !$0.absoluteString.contains("logo") })
        // Tiny WordPress renditions are upgraded for card-sized display.
        #expect(images.values.allSatisfy { $0.query()?.contains("w=96") != true })
    }

    @Test("Homepage leads are found for the new outlets", arguments: [NewsSource.agerpres, .kanald, .hotnews])
    func prominence(source: NewsSource) throws {
        let slugs = try #require(Fixture.homepageSlugs()[source])
        #expect(slugs.count >= 15)
        let feedSlugs = Set(try Fixture.articles(source).map(\.slug))
        #expect(slugs.prefix(20).count { feedSlugs.contains($0) } >= 6)
    }

    @Test("Article URLs map back to their outlet")
    func sourceFromURL() throws {
        let cases: [(String, NewsSource)] = [
            ("https://agerpres.ro/sport/2026/12/12/x--1621850", .agerpres),
            ("https://www.agerpres.ro/politica/2026/12/12/x--1", .agerpres),
            ("https://www.kanald.ro/anca-aparitie-20552452", .kanald),
            ("https://hotnews.ro/consilier-2430487", .hotnews),
            ("https://www.digi24.ro/stiri/a-1", .digi24),
            ("https://stirileprotv.ro/divers/a.html", .protv),
            ("https://observatornews.ro/extern/a-1.html", .observator),
        ]
        for (string, expected) in cases {
            #expect(NewsSource(articleURL: try #require(URL(string: string))) == expected, "\(string)")
        }
        #expect(NewsSource(articleURL: try #require(URL(string: "https://nothotnews.ro.example.com/a"))) == nil)
    }

    @Test("New outlets join cross-source clustering")
    func clusteringAcrossSixSources() throws {
        let articles = try NewsSource.allCases.flatMap(Fixture.articles)
        let ranked = RankingEngine().rank(articles: articles, homepageSlugs: try Fixture.homepageSlugs(), now: Fixture.phase2CaptureDate)
        let newSources: Set<NewsSource> = [.agerpres, .kanald, .hotnews]
        #expect(ranked.prefix(10).count { story in story.sourceCount >= 2 && !newSources.isDisjoint(with: story.sources) } >= 3)
        // The Serbia explosion is reported by all six outlets and leads the ranking.
        let lead = try #require(ranked.first)
        #expect(RomanianText.normalize(lead.lead.title).contains("serbia"))
        #expect(lead.sourceCount == 6)
    }

    @Test("Clean article text is extracted for the new outlets", arguments: [
        ("article_agerpres.html", "https://agerpres.ro/sport-extern/2026/12/12/video-handbal-feminin-norvegia-a-invins-clar-danemarca-la-euro-2026--1621851", "Henny Reistad"),
        ("article_kanald.html", "https://www.kanald.ro/anca-aparitie-de-senzatie-in-rochie-de-mireasa-chiar-in-fata-lui-valentin-daniela-in-lacrimi-doare-in-momentul-acesta-20552452", "Casa Iubirii"),
        ("article_hotnews.html", "https://hotnews.ro/consilier-al-departamentului-de-stat-al-sua-arestat-pentru-furt-de-informatii-guvernamentale-pe-care-le-a-introdus-inclusiv-in-grok-chatbotul-lui-elon-musk-2430487", "Rittenhouse"),
    ])
    func extraction(file: String, url: String, phrase: String) throws {
        let article = ArticleExtractor.extract(html: try Fixture.string(file), url: try #require(URL(string: url)))
        #expect(article.method == .sourceRules)
        #expect(article.wordCount >= 80)
        let text = article.blocks.compactMap { block -> String? in
            if case .paragraph(let value) = block { value } else { nil }
        }.joined(separator: " ")
        #expect(text.contains(phrase))
        #expect(!text.contains("Foto: (c)"))
        #expect(!text.localizedCaseInsensitiveContains("cookie"))
    }
}
