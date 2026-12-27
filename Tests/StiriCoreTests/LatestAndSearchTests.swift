import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import StiriCore

@Suite("Force refresh and the Latest wire")
struct LatestWireTests {
    @Test("Force refresh bypasses every cache layer and ignores stored ETags")
    func forceRefreshRequest() throws {
        let url = try #require(URL(string: "https://www.digi24.ro/rss"))
        let validators = HTTPValidators(etag: "\"abc\"", lastModified: "Sat, 12 Dec 2026 22:00:00 GMT")
        let forced = HTTPClient.request(for: url, validators: validators, policy: .forceRefresh)
        #expect(forced.cachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
        #expect(forced.value(forHTTPHeaderField: "Cache-Control")?.contains("no-cache") == true)
        #expect(forced.value(forHTTPHeaderField: "Pragma") == "no-cache")
        #expect(forced.value(forHTTPHeaderField: "If-None-Match") == nil)
        #expect(forced.value(forHTTPHeaderField: "If-Modified-Since") == nil)

        let standard = HTTPClient.request(for: url, validators: validators)
        #expect(standard.value(forHTTPHeaderField: "If-None-Match") == "\"abc\"")
        #expect(standard.value(forHTTPHeaderField: "Pragma") == nil)
    }

    private func candidate(_ title: String, _ source: NewsSource, at date: Date, precision: RomanianDateParser.Precision = .second,
                           author: String? = nil, slug: String? = nil) -> WireCandidate {
        var article = Fixture.article(title, source: source, slug: slug)
        article = Article(id: article.id, source: source, title: title, summary: "", url: article.url, imageURL: nil,
                          publishedAt: date, category: .actualitate, rawCategory: nil, isNoise: false, author: author)
        return WireCandidate(article: article, precision: precision)
    }

    @Test("Strictly newest first to the second, no editorial ranking")
    func sortsToTheSecond() {
        let now = Fixture.captureDate
        let items = LatestWire.merge([
            candidate("A", .digi24, at: now.addingTimeInterval(-62)),
            candidate("B", .protv, at: now.addingTimeInterval(-61)),
            candidate("C", .hotnews, at: now.addingTimeInterval(-1)),
            candidate("D", .kanald, at: now.addingTimeInterval(-3600)),
        ], firstSeen: [:], previousIDs: [], now: now)
        #expect(items.map(\.article.title) == ["C", "B", "A", "D"])
    }

    @Test("Duplicates merge by canonical URL keeping the most precise time and filling the author")
    func dedupe() {
        let now = Fixture.captureDate
        let minute = candidate("Știre", .digi24, at: now.addingTimeInterval(-120), precision: .minute, author: "Ion Pop", slug: "stire-1")
        let second = candidate("Știre", .digi24, at: now.addingTimeInterval(-95), precision: .second, slug: "stire-1")
        let items = LatestWire.merge([minute, second], firstSeen: [:], previousIDs: [], now: now)
        #expect(items.count == 1)
        #expect(items[0].timestamp == now.addingTimeInterval(-95))
        #expect(items[0].article.author == "Ion Pop")
    }

    @Test("A listing time without seconds takes the first-seen second inside that minute")
    func firstSeen() {
        let now = Fixture.captureDate
        let minuteStart = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 60).rounded(.down) * 60 - 300)
        let item = candidate("Fără secunde", .observator, at: minuteStart, precision: .minute)
        let seen = minuteStart.addingTimeInterval(42)
        let merged = LatestWire.merge([item], firstSeen: [item.article.id: seen], previousIDs: [], now: now)
        #expect(merged.first?.timestamp == seen)
        // Outside the minute, the printed time stays.
        let late = LatestWire.merge([item], firstSeen: [item.article.id: minuteStart.addingTimeInterval(600)], previousIDs: [], now: now)
        #expect(late.first?.timestamp == minuteStart)
    }

    @Test("NOU marks only items that arrived since the previous refresh; future times are clamped")
    func newBadge() {
        let now = Fixture.captureDate
        let old = candidate("Veche", .digi24, at: now.addingTimeInterval(-600))
        let fresh = candidate("Nouă", .protv, at: now.addingTimeInterval(3600)) // timezone mistake upstream
        let first = LatestWire.merge([old], firstSeen: [:], previousIDs: [], now: now)
        #expect(first.allSatisfy { !$0.isNew })
        let second = LatestWire.merge([old, fresh], firstSeen: [:], previousIDs: Set(first.map(\.id)), now: now)
        #expect(second.map(\.article.title) == ["Nouă", "Veche"])
        #expect(second[0].isNew && !second[1].isNew)
        #expect(second[0].timestamp == now)
    }

    @Test("Each outlet has a latest listing endpoint; HotNews uses exact WordPress timestamps")
    func listingEndpoints() {
        #expect(LatestWireService.listingEndpoint(for: .protv).url.absoluteString == "https://stirileprotv.ro/ultimele-stiri/")
        #expect(LatestWireService.listingEndpoint(for: .hotnews).format == .wordpressJSON)
        #expect(RSSDateParser.hasSeconds("Sat, 12 Dec 2026 22:59:22 +0200"))
        #expect(!RSSDateParser.hasSeconds("Sat, 12 Dec 2026 22:59 +0200"))
    }
}

@Suite("Search matching")
struct SearchMatchingTests {
    private func article(_ title: String, _ source: NewsSource, author: String? = nil, summary: String = "", hoursAgo: Double = 1) -> Article {
        Fixture.article(title, source: source, summary: summary, hoursAgo: hoursAgo).withAuthor(author)
    }

    @Test("Diacritic- and case-insensitive over title and author")
    func diacritics() {
        let a = article("Ședință de guvern la Iași", .digi24, author: "Ana Teșcan")
        #expect(SearchMatcher.matches(a, query: SearchQuery(text: "sedinta IASI")))
        #expect(SearchMatcher.matches(a, query: SearchQuery(text: "ședință")))
        #expect(SearchMatcher.matches(a, query: SearchQuery(text: "tescan")))
        #expect(SearchMatcher.matches(a, query: SearchQuery(text: "Teşcan"))) // legacy cedilla
        #expect(SearchMatcher.matches(a, query: SearchQuery(text: "guv"))) // word prefix
        #expect(!SearchMatcher.matches(a, query: SearchQuery(text: "Cluj")))
    }

    @Test("Match modes and source filter")
    func modes() {
        let a = article("Bugetul pe 2027", .hotnews, author: "Vladimir Ionescu")
        #expect(SearchMatcher.matches(a, query: SearchQuery(text: "ionescu", mode: .author)))
        #expect(!SearchMatcher.matches(a, query: SearchQuery(text: "ionescu", mode: .title)))
        #expect(SearchMatcher.matches(a, query: SearchQuery(text: "buget", mode: .title)))
        #expect(!SearchMatcher.matches(a, query: SearchQuery(text: "buget", mode: .author)))
        #expect(!SearchMatcher.matches(a, query: SearchQuery(text: "buget", sources: [.digi24])))
        #expect(SearchMatcher.matches(a, query: SearchQuery(text: "buget", sources: [.hotnews])))
    }

    @Test("Sorting: relevance, newest, oldest — with no date cutoff")
    func sorting() {
        let old = article("Iohannis în 2016", .digi24, hoursAgo: 24 * 365 * 10)
        let titleHit = article("Iohannis la Bruxelles", .protv, hoursAgo: 5)
        let summaryHit = article("Vizită oficială", .agerpres, summary: "Președintele Iohannis", hoursAgo: 1)
        let all = [summaryHit, old, titleHit]
        #expect(SearchMatcher.sorted(all, query: SearchQuery(text: "iohannis", sort: .newest)).map(\.title)
            == ["Vizită oficială", "Iohannis la Bruxelles", "Iohannis în 2016"])
        #expect(SearchMatcher.sorted(all, query: SearchQuery(text: "iohannis", sort: .oldest)).first?.title == "Iohannis în 2016")
        #expect(SearchMatcher.sorted(all, query: SearchQuery(text: "iohannis", sort: .relevance)).last?.title == "Vizită oficială")
    }

    @Test("Local and remote results merge by URL; remote fills a missing author")
    func merge() {
        let local = article("Aceeași știre importantă", .digi24)
        let remote = local.withAuthor("Ion Pop")
        let merged = SearchMatcher.merge(local: [local], remote: [remote, article("Alta", .protv)])
        #expect(merged.count == 2)
        #expect(merged[0].author == "Ion Pop")
    }

    @Test("Local archive search has no date cutoff and sees enriched authors")
    func localStore() async throws {
        let url = TestFolder.root.appending(path: "stiri-search-\(UUID().uuidString)/db.sqlite")
        let store = try ArticleStore(fileURL: url)
        let ancient = article("Alegeri prezidențiale 2014", .agerpres, hoursAgo: 24 * 365 * 12)
        await store.storeArchive([ancient])
        await store.upsert([article("Știre de azi despre trafic", .digi24)])
        await store.storeAuthor("Maria Popescu", for: ancient.id)
        await store.prune(now: .now)

        let byTitle = await store.searchLocal(SearchQuery(text: "prezidentiale"))
        #expect(byTitle.map(\.id) == [ancient.id])
        let byAuthor = await store.searchLocal(SearchQuery(text: "popescu", mode: .author))
        #expect(byAuthor.first?.author == "Maria Popescu")
        #expect(await store.searchLocal(SearchQuery(text: "trafic")).count == 1)
    }
}

@Suite("Author extraction")
struct AuthorTests {
    @Test("Bylines are normalized", arguments: [
        ("De Ion Popescu", "Ion Popescu"), ("Autor: Ana Ionescu", "Ana Ionescu"), ("  Redactor:   Maria  Pop ", "Maria Pop"),
        ("de către Vlad Ene", "Vlad Ene"), ("Scris de Dan Tudor | 12.12.2026", "Dan Tudor"), ("Decebal Marin", "Decebal Marin"),
        ("Ion Pop Data actualizării: 27.05.2019 20:25", "Ion Pop"),
    ])
    func normalize(_ raw: String, _ expected: String) {
        #expect(AuthorNormalizer.normalize(raw) == expected)
    }

    @Test("Non-names are rejected", arguments: ["", "https://digi24.ro/autor/x", "redactie@digi24.ro", "12.12.2026", "De",
                                                       "Data publicării: 26.05.2014 23:48", "Data actualizării: 27.05.2019 20:25", "Data actualizarii",
                                                       "Publicat: 12.12.2026 10:00", "Ultima actualizare 5 mai 2014"])
    func rejects(_ raw: String) {
        #expect(AuthorNormalizer.normalize(raw) == nil)
    }

    @Test("Layer order: JSON-LD, then meta, then HTML byline; a journalist beats a desk byline")
    func layers() throws {
        let url = try #require(URL(string: "https://www.digi24.ro/stiri/actualitate/x-4000000"))
        let jsonLD = """
        <html><head><script type="application/ld+json">{"@type":"NewsArticle","author":{"@type":"Person","name":"Ana Teșcan"}}</script>
        <meta name="author" content="Redacția Digi24"></head><body><span class="author">De Ion Pop</span></body></html>
        """
        #expect(AuthorExtractor.author(html: jsonLD, url: url) == "Ana Teșcan")

        let metaOnly = #"<html><head><meta property="article:author" content="Vlad Ene"></head><body></body></html>"#
        #expect(AuthorExtractor.author(html: metaOnly, url: url) == "Vlad Ene")

        let deskThenHTML = """
        <html><head><script type="application/ld+json">{"@type":"NewsArticle","author":{"@type":"Organization","name":"Redacția Digi24"}}</script>
        </head><body><div class="author-meta"><a href="/autor/ion">De Ion Pop</a></div></body></html>
        """
        #expect(AuthorExtractor.author(html: deskThenHTML, url: url) == "Ion Pop")

        let deskOnly = #"<html><head><meta name="author" content="Redacția Digi24"></head><body></body></html>"#
        #expect(AuthorExtractor.author(html: deskOnly, url: url) == "Redacția Digi24")

        let profileURL = #"<html><head><meta property="article:author" content="https://facebook.com/x"></head></html>"#
        #expect(AuthorExtractor.author(html: profileURL, url: url) == nil)
    }

    @Test("RSS dc:creator becomes the article author (HotNews feed)")
    func rssCreator() throws {
        let articles = try Fixture.articles(.hotnews)
        #expect(articles.contains { $0.author == "Ana Teșcan" })
        #expect(articles.allSatisfy { $0.author.map { !$0.isEmpty } ?? true })
        #expect(RSSParser.authorName(fromRSSAuthor: "redactie@x.ro (Ion Pop)") == "Ion Pop")
        #expect(RSSParser.authorName(fromRSSAuthor: "redactie@x.ro") == "")
    }

    @Test("Articles cached before author support still decode")
    func legacyDecode() throws {
        let json = """
        {"id":"https://digi24.ro/x","source":"digi24","title":"T","summary":"","url":"https://digi24.ro/x",
         "publishedAt":0,"category":"actualitate","isNoise":false}
        """
        let article = try JSONDecoder().decode(Article.self, from: Data(json.utf8))
        #expect(article.author == nil)
    }

    @Test("Enriched bylines persist and are applied to cached articles")
    func persistence() async throws {
        let url = TestFolder.root.appending(path: "stiri-authors-\(UUID().uuidString)/db.sqlite")
        let store = try ArticleStore(fileURL: url)
        let a = Fixture.article("Știre cu autor", source: .observator, hoursAgo: 1)
        let b = Fixture.article("Știre fără autor", source: .kanald, hoursAgo: 1)
        await store.upsert([a, b])
        await store.storeAuthor("Iulia Pop", for: a.id)
        await store.storeAuthor(nil, for: b.id) // looked, none found
        let lookup = await store.authorLookup(ids: [a.id, b.id, "missing"])
        #expect(lookup[a.id] == .some("Iulia Pop"))
        #expect(lookup[b.id] == .some(nil))
        #expect(lookup["missing"] == nil)
        let cached = await store.cachedArticles(now: Fixture.captureDate)
        #expect(cached.first { $0.id == a.id }?.author == "Iulia Pop")
    }
}
