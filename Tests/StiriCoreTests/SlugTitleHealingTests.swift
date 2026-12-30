import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import StiriCore

/// "Ediție pe dată" of 30 December 2016: Digi24's month file gives a picture and the exact time of every
/// story, and no headline. Its cards were found by their address alone all the same.
private enum Edition {
    static let day = CalendarDay.literal(2016, 12, 30)
    static let firea = "https://www.digi24.ro/stiri/actualitate/politica/g-firea-pe-furis-s-a-anuntat-ca-s-a-acceptat-varianta-grindeanu-640892"
    static let leu = "https://www.digi24.ro/stiri/economie/bani-afaceri/fara-guvern-nou-leul-slabeste-640686"
    static let masuri = "https://www.digi24.ro/stiri/economie/finante-economie/masuri-fiscale-care-vor-intra-in-vigoare-de-la-1-februarie-cu-ce-consecinte-641065"
    static let slugTitles = [firea: "G firea pe furis s a anuntat ca s a acceptat varianta grindeanu", leu: "Fara guvern nou leul slabeste"]
    static let headlines = [firea: "G. Firea: Pe furiş s-a anunţat că s-a acceptat varianta Grindeanu", leu: "Fără guvern nou, leul slăbește"]

    /// As in https://www.digi24.ro/sitemaps/sitemap-articles-2016-12.xml.
    static let sitemap = Data("""
    <urlset>
    <url><loc>\(firea)</loc><lastmod>2016-12-30T13:53:42+02:00</lastmod><image:image><image:loc>https://s.iw.ro/firea.jpg</image:loc></image:image></url>
    <url><loc>\(leu)</loc><lastmod>2016-12-30T08:35:42+02:00</lastmod><image:image><image:loc>https://s.iw.ro/bani.jpg</image:loc></image:image></url>
    </urlset>
    """.utf8)

    static func listed() -> [Article] { DateArchiveProvider.articles(from: SitemapParser.entries(sitemap), day: day, source: .digi24) }

    /// The head of the real pages, with Digi24's own escapes.
    static func page(_ address: String) -> Data {
        let title = headlines[address] ?? "Un titlu oarecare, cu virgulă"
        let escaped = title.unicodeScalars.map { $0.isASCII ? String($0) : "\\u" + String(format: "%04x", $0.value) }.joined()
        let stamp = address == leu ? "2016-12-30 08:35:42" : "2016-12-30 13:53:42"
        return Data("""
        <html><head><title>\(title) | Digi24</title><link rel="canonical" href="\(address)" /><meta property="og:title" content="\(title)" />
        <meta property="og:description" content="Rezumatul știrii, așa cum l-a scris redacția." />
        <script type="application/ld+json">{"@type": "NewsArticle", "headline": "\(escaped)", "datePublished": "\(stamp)"}</script></head>
        <body><article><h1> \(title) </h1></article></body></html>
        """.utf8)
    }

    static func store() throws -> ArticleStore {
        try ArticleStore(fileURL: FileManager.default.temporaryDirectory.appending(path: "slugs-\(UUID().uuidString).sqlite"))
    }

    static func article(_ title: String, _ address: String, summary: String = "", image: String? = nil, author: String? = nil) -> Article {
        let url = URL(string: address)!
        return Article(id: URLCanonicalizer.canonical(url), source: .digi24, title: title, summary: summary, url: url, imageURL: image.flatMap(URL.init(string:)),
                       publishedAt: day.start.addingTimeInterval(13 * 3600 + 53 * 60 + 42), category: .politica, rawCategory: nil, isNoise: false, author: author, datePrecision: .second)
    }
}

@Suite("Headlines that are only an address")
struct SlugTitleDetectionTests {
    @Test("Found whatever else is known of the story: picture, exact time, author, summary", arguments: [Edition.firea, Edition.leu])
    func reported(_ address: String) throws {
        let title = try #require(Edition.slugTitles[address])
        let url = try #require(URL(string: address))
        #expect(TitleQuality.looksLikeURLSlug(title: title, url: url))
        let listed = try #require(Edition.listed().first { $0.url.absoluteString == address })
        #expect(listed.title == title)
        #expect(listed.imageURL != nil && listed.datePrecision == .second)
        #expect(listed.needsTitleHydration && !listed.titleVerifiedFromHTML)
        // A row cached before the flag existed.
        let old = Edition.article(title, address, summary: "Un rezumat.", image: "https://s.iw.ro/x.jpg", author: "Ion Popescu")
        #expect(old.isSlugStub == nil && old.needsTitleHydration)
    }

    @Test("Older versions cut the address elsewhere, or lost a word", arguments: [
        "Fara guvern nou leul slabeste 640686", "fara guvern nou leul slabeste", "G firea pe furis s a anuntat ca s a acceptat varianta",
    ])
    func variants(_ title: String) throws {
        let address = title.lowercased().hasPrefix("fara") ? Edition.leu : Edition.firea
        let url = try #require(URL(string: address))
        #expect(TitleQuality.looksLikeURLSlug(title: title, url: url))
    }

    @Test("The outlet's own headlines are not", arguments: [
        ("Măsuri fiscale care vor intra în vigoare de la 1 februarie. Cu ce consecințe?", Edition.masuri),
        ("G. Firea: Pe furiş s-a anunţat că s-a acceptat varianta Grindeanu", Edition.firea),
        ("Fără guvern nou, leul slăbește", Edition.leu),
        // Without diacritics, but with a mark or a name.
        ("Fara guvern nou, leul slabeste", Edition.leu),
        ("Simona Halep a castigat la Paris", "https://www.digi24.ro/stiri/sport/simona-halep-a-castigat-la-paris-640700"),
        // Bare words that are not those of the address.
        ("Leul pierde teren", Edition.leu),
        ("Fara guvern nou leul slabeste si euro creste mult", Edition.leu),
    ])
    func real(_ title: String, _ address: String) throws {
        let url = try #require(URL(string: address))
        #expect(!TitleQuality.looksLikeURLSlug(title: title, url: url))
    }

    @Test("A headline its page confirmed is never asked for again, though it reads like its address")
    func confirmed() throws {
        let address = "https://www.digi24.ro/stiri/economie/leul-creste-640701"
        let listed = Edition.article("Leul creste", address, image: "https://s.iw.ro/x.jpg")
        #expect(listed.needsTitleHydration)
        let page = "<html><head><title>Leul creste | Digi24</title></head><body><h1>Leul creste</h1></body></html>"
        let read = ArticleHydrator.result(html: page, for: listed, relevance: nil).article
        #expect(read.titleVerifiedFromHTML && !read.needsTitleHydration)
        // As SQLite keeps it.
        let kept = try JSONDecoder().decode(Article.self, from: JSONEncoder().encode(read))
        #expect(kept.titleVerifiedFromHTML)
        // One word, shorter than most headlines.
        let short = Edition.article("Rabla", "https://www.digi24.ro/stiri/economie/rabla-640702")
        #expect(ArticleHydrator.result(html: "<html><body><h1>Rabla</h1></body></html>", for: short, relevance: nil).article.titleVerifiedFromHTML)
    }

    /// Heads of pages of 2012–2018 as the outlets serve them (Dec 2026).
    @Test("Old pages of every outlet give their headline, whole and without the outlet's name", arguments: [
        ("https://stirileprotv.ro/stiri/social/mii-de-turisti-s-au-strans-in-brasov.html",
         "<title>Mii de turiști s-au str&acirc;ns &icirc;n Brașov. Ce urmează - Stirileprotv.ro</title>", "Mii de turiști s-au strâns în Brașov. Ce urmează"),
        ("https://observatornews.ro/eveniment/un-sobolan-sia-facut-aparitia-intro-sala-de-clasa-din-galati-341481.html",
         "<title>x</title><h1>Un &#351;obolan &#x219;i-a făcut apari&#355;ia &icirc;ntr-o sală de clasă</h1>", "Un şobolan și-a făcut apariţia într-o sală de clasă"),
        ("https://www.kanald.ro/romania-la-un-pas-de-a-intra-in-istoria-exatlon-17975982",
         #"<meta property="og:title" content="Rom&acirc;nia, la un pas de a intra &icirc;n &quot;istoria&quot; Exatlon | Kanal D">"#, "România, la un pas de a intra în \"istoria\" Exatlon"),
        ("https://agerpres.ro/social/2018/01/22/politistul-ranit-in-misiune-la-radauti--41283",
         #"<meta property="og:title" content="Poliţistul rănit în misiune la Rădăuţi, internat - AGERPRES">"#, "Poliţistul rănit în misiune la Rădăuţi, internat"),
        ("https://hotnews.ro/guvernul-a-aprobat-bugetul-26309", #"<meta property="og:title" content="Guvernul a aprobat bugetul &#8211; ce urmează - HotNews.ro">"#,
         "Guvernul a aprobat bugetul – ce urmează"),
        ("https://www.digi24.ro/stiri/economie/bani-afaceri/fara-guvern-nou-leul-slabeste-640686",
         "<title>Fără guvern nou, leul slăbește | Digi24</title>", "Fără guvern nou, leul slăbește"),
    ])
    func legacy(_ address: String, _ html: String, _ headline: String) throws {
        let read = ArticleHydrator.result(html: "<html>\(html)</html>", for: ArticleListingParser.article(
            url: try #require(URL(string: address)), title: nil, summary: "", imageURL: nil, published: Edition.day.start, author: nil, source: .digi24), relevance: nil).article
        #expect(read.title == headline)
        #expect(read.titleVerifiedFromHTML)
    }

    @Test("The section an old address now leads to is not its story")
    func section() throws {
        let story = try #require(URL(string: "https://www.digi24.ro/emisiuni/bonton/cu-respect-mircea-daneliuc-259999"))
        let page = { (canonical: String) in #"<html><head><link rel="canonical" href="\#(canonical)" /></head><body><h1>Arhivă Bonton</h1></body></html>"# }
        #expect(ArticleHydrator.isElsewhere(page("https://www.digi24.ro/emisiuni/bonton"), for: story))
        #expect(!ArticleHydrator.isElsewhere(page(story.absoluteString), for: story))
        // Another section or wording, the same story.
        #expect(!ArticleHydrator.isElsewhere(page("https://www.digi24.ro/stiri/cultura/mircea-daneliuc-259999"), for: story))
    }
}

@MainActor
@Suite("Cards of a past day get their real headline")
struct SlugTitleHealingTests {
    private final class Page {
        var stories: [RankedStory]
        var reads = 0
        init(_ articles: [Article]) { stories = articles.map(RankedStory.init(article:)) }
    }

    private func reader(_ site: RouteStub, store: ArticleStore, copies: RouteStub? = nil, page: Page) -> CardHeadlineReader {
        let hydrator = ArticleHydrator(client: site, pacer: PacedFetcher(client: site, gate: .roomy()),
                                       savedCopy: copies.map { copies in { @Sendable url in try await copies.data(from: url) } })
        let reader = CardHeadlineReader(hydrator: hydrator, store: store, queue: SearchCardHydrationQueue(spacing: 0...0))
        reader.onRead = { article, _ in
            page.reads += 1
            page.stories = page.stories.map { $0.updated(with: [article.id: article]) }
        }
        return reader
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test("In place, with picture and time kept, and in SQLite for every later visit")
    func heals() async throws {
        let store = try Edition.store(), listed = Edition.listed(), page = Page(listed)
        await store.storeDayArchive(listed)
        let site = RouteStub { (200, Edition.page($0)) }, reader = reader(site, store: store, page: page)
        for story in page.stories { #expect(reader.appeared(story.lead)) }
        await wait { page.reads == 2 }
        #expect(page.stories.map(\.id) == listed.map(\.id))
        #expect(page.stories.map(\.lead.title) == listed.map { Edition.headlines[$0.url.absoluteString] })
        for (story, before) in zip(page.stories, listed) {
            #expect(story.lead.titleVerifiedFromHTML)
            #expect(story.lead.imageURL == before.imageURL && story.lead.publishedAt == before.publishedAt)
            #expect(!story.lead.summary.isEmpty)
            // Complete now: nothing left to ask for.
            #expect(!reader.appeared(story.lead))
        }
        // The month file is read again, by every path that stores it.
        await store.storeDayArchive(listed)
        await store.storeArchive(listed)
        await store.upsert(listed)
        await store.storeHydrated(listed)
        let kept = await store.articles(on: Edition.day)
        #expect(Set(kept.map(\.title)) == Set(Edition.headlines.values))
        #expect(kept.filter(\.titleVerifiedFromHTML).count == 2)
        #expect(SearchMatcher.merge(local: kept, remote: listed).allSatisfy { !$0.needsTitleHydration })
        // Another visit, another reader: from SQLite, without a request.
        let again = Page(listed), second = self.reader(site, store: store, page: again)
        second.offer(listed)
        await wait { again.reads == 2 }
        #expect(Set(again.stories.map(\.lead.title)) == Set(Edition.headlines.values))
        #expect(site.requestCount == 2)
    }

    @Test("Rows an older version stored, with a picture and without the flag, are healed as well")
    func oldRows() async throws {
        let store = try Edition.store()
        let old = Edition.slugTitles.map { Edition.article($1, $0, image: "https://s.iw.ro/x.jpg") }
        await store.upsert(old)
        let loaded = await store.articles(on: Edition.day), page = Page(loaded)
        #expect(loaded.filter(\.needsTitleHydration).count == 2)
        let reader = reader(RouteStub { (200, Edition.page($0)) }, store: store, page: page)
        reader.offer(loaded)
        await wait { page.reads == 2 }
        #expect(await Set(store.articles(on: Edition.day).map(\.title)) == Set(Edition.headlines.values))
    }

    @Test("Gone from the site: the headline of the saved copy", arguments: [404, 410])
    func gone(_ status: Int) async throws {
        let store = try Edition.store(), listed = Edition.listed().filter { $0.url.absoluteString == Edition.leu }, page = Page(listed)
        let copies = RouteStub { _ in (200, Edition.page(Edition.leu)) }
        let reader = reader(RouteStub { _ in (status, Data()) }, store: store, copies: copies, page: page)
        reader.offer(listed)
        await wait { page.reads == 1 }
        #expect(page.stories.map(\.lead.title) == ["Fără guvern nou, leul slăbește"])
        #expect(copies.requested.first?.contains("id_/https://www.digi24.ro/") == true)
        #expect(await store.articles(on: Edition.day).map(\.title) == ["Fără guvern nou, leul slăbește"])
    }

    @Test("Paused, nothing is asked; a card that left is not read; another day drops the rest")
    func polite() async throws {
        let store = try Edition.store(), listed = Edition.listed(), page = Page(listed)
        let site = RouteStub { (200, Edition.page($0)) }, reader = reader(site, store: store, page: page)
        reader.setPaused(true)
        for card in listed { reader.appeared(card) }
        reader.disappeared(listed[0].id)
        #expect(reader.state(of: listed[0].id) == nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(site.requestCount == 0)
        reader.setPaused(false)
        await wait { page.reads == 1 }
        #expect(site.requested == [listed[1].url.absoluteString])
        reader.setPaused(true)
        reader.appeared(listed[0])
        reader.begin()
        reader.setPaused(false)
        try await Task.sleep(for: .milliseconds(50))
        #expect(site.requestCount == 1)
    }

    @Test("A page answers for every copy of its story, also as coverage of another")
    func related() throws {
        let listed = Edition.listed(), other = Edition.article("Alt titlu, de la noi", Edition.masuri)
        let story = RankedStory(lead: other, related: listed, breakdown: ScoreBreakdown(), homepageRank: 3)
        let read = ArticleHydrator.result(html: String(decoding: Edition.page(Edition.leu), as: UTF8.self), for: try #require(listed.first { $0.url.absoluteString == Edition.leu }), relevance: nil).article
        let updated = story.updated(with: [read.id: read])
        #expect(updated.id == story.id && updated.homepageRank == 3 && updated.lead == other)
        #expect(updated.related.map(\.title).contains("Fără guvern nou, leul slăbește"))
        #expect(updated.related.map(\.id) == listed.map(\.id))
    }
}
