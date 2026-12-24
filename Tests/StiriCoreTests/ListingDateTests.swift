import Foundation
@testable import StiriCore
import Testing

@Suite("Listing dates and texts")
struct ListingDateTests {
    private let now = RomanianDateParser.date(from: "2026-12-20T17:36:39+02:00")!

    @Test("A date named in a headline or teaser is not the publication date")
    func topicalDates() {
        let headline = "Cu cât cresc pensiile de la 1 ianuarie 2027. Ministrul Muncii: „Nu vor exista întârzieri”"
        #expect(ArticleListingParser.date(in: "<a href=\"x\">\(headline)</a>", title: headline, now: now) == nil)
        #expect(ArticleListingParser.date(in: "<h3>Curs BNR, 14 decembrie 2026</h3>", now: now) == nil)
        #expect(ArticleListingParser.date(in: "<p>Ministrul Muncii a anunțat că pensiile vor crește din nou de la 1 decembrie 2026, fără întârzieri</p>", now: now) == nil)
        #expect(ArticleListingParser.date(in: "<span>1 ianuarie 2027</span>", now: now) == nil, "a day still to come")
    }

    @Test("A printed date label still counts, also split over two tags")
    func labels() {
        let label = ArticleListingParser.date(in: "<h2>Titlu</h2><span>20 decembrie 2026</span> <span>18:05</span>", now: now)
        #expect(label?.precision == .minute)
        #expect(ArticleListingParser.date(in: "<div>Publicat: 14.12.2026 18:59</div>", now: now)?.precision == .minute)
    }

    @Test("Teasers encoded twice are decoded; a plain ampersand stays")
    func entities() {
        #expect(HTMLText.plainText("c&amp;acirc;t și &amp;icirc;n") == "cât și în")
        #expect(HTMLText.plainText("c&acirc;t") == "cât")
        #expect(HTMLText.plainText("Tech &amp; Știință") == "Tech & Știință")
    }

    @Test("An item with only a day never shows an hour: its discovery only places it until the page is read")
    func dayOnlyWire() throws {
        let url = try #require(URL(string: "https://agerpres.ro/magyar/2026/12/20/un-titlu-destul-de-lung--1624241"))
        let article = ArticleListingParser.article(url: url, title: "Un titlu destul de lung", summary: "", imageURL: nil,
                                                   published: now.addingTimeInterval(-5 * 3600), author: nil, source: .agerpres, precision: .day)
        let candidate = WireCandidate(article: article, precision: .day)
        let first = try #require(LatestWire.merge([candidate], firstSeen: [article.id: now], previousIDs: [], now: now).first)
        #expect(!first.hasTime && first.timestamp == article.publishedAt)
        let later = try #require(LatestWire.merge([candidate], firstSeen: [article.id: now], discovered: [article.id], previousIDs: ["x"], now: now).first)
        #expect(!later.hasTime && later.timestamp == now)
        #expect(!later.article.hasVerifiedDate, "its page is read for the hour")
    }

    @Test("Schema v8 re-reads guessed days and decodes stored teasers")
    func migration() async throws {
        let file = TestFolder.root.appending(path: "v8-\(UUID().uuidString).sqlite")
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path() + suffix) } }
        let guessed = ArticleListingParser.article(url: URL(string: "https://www.kanald.ro/cu-cat-cresc-pensiile-20552537")!, title: "Cu cât cresc pensiile",
                                                   summary: "c&acirc;t cresc", imageURL: nil, published: now, author: nil, source: .kanald, precision: .day)
        let dated = ArticleListingParser.article(url: URL(string: "https://agerpres.ro/magyar/2026/12/20/un-titlu--1624241")!, title: "Un titlu cu zi în adresă",
                                                 summary: "", imageURL: nil, published: now, author: nil, source: .agerpres, precision: .day)
        do {
            let store = try ArticleStore(fileURL: file)
            await store.indexMetadata([guessed, dated])
        }
        let raw = try SQLiteDatabase(path: file.path(percentEncoded: false))
        try raw.execute("PRAGMA user_version = 7")
        let reopened = try ArticleStore(fileURL: file)
        #expect(await reopened.storedDate(id: guessed.id)?.precision == .unknown)
        #expect(await reopened.storedDate(id: dated.id)?.precision == .day)
        let texts = try raw.query("SELECT summary_norm FROM catalog WHERE id = ?", [.text(guessed.id)]) { $0.text(0) }
        #expect(texts == ["cat cresc"])
    }

    @Test("A card wrapped in one link gives its heading, not the photo credit and date around it")
    func cardHeading() throws {
        let link = "https://stirileprotv.ro/stiri/actualitate/bucurestiul-ar-putea-introduce-noi-restrictii-de-circulatie.html"
        let html = """
            <article><a href="\(link)"><div class="article-source">Shutterstock</div>
            <h2>Bucureștiul ar putea introduce noi restricții de circulație</h2>
            <time datetime="2026-12-20T17:46:46+02:00">20-12-2026 | 17:46</time></a></article>
            """
        let item = try #require(ArticleListingParser.items(html: html, source: .protv).first)
        #expect(item.title == "Bucureștiul ar putea introduce noi restricții de circulație")
        #expect(item.published?.precision == .second)
    }
}
