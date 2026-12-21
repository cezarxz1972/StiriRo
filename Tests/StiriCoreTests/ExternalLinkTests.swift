import Foundation
import Testing
@testable import StiriCore

@Suite("Open any link in the Reader (⇧⌘O)")
struct ExternalLinkTests {
    private func makeStore() throws -> ArticleStore {
        try ArticleStore(fileURL: URL.temporaryDirectory.appending(path: "stiri-external-\(UUID().uuidString)/db.sqlite"))
    }

    static let page = """
    <html><head>
    <meta property="og:title" content="Europe agrees new rules for artificial intelligence">
    <meta property="og:image" content="https://cdn.example-news.com/img/ai.jpg">
    <meta property="article:published_time" content="2026-12-20T09:30:00Z">
    <meta name="author" content="Jane Smith">
    </head><body>
    <nav><a href="/">Home</a> <a href="/world">World</a></nav>
    <article>
      <h1>Europe agrees new rules for artificial intelligence</h1>
      <p>European Union negotiators reached a provisional agreement on Friday on landmark rules governing the use of artificial intelligence.</p>
      <p>The deal sets obligations for high-risk systems and bans some uses of biometric surveillance in public spaces, officials said.</p>
      <p>Companies that break the rules face fines of up to seven percent of their global turnover, according to the draft text.</p>
      <p>The agreement still needs formal approval from member states and the European Parliament before it can enter into force.</p>
    </article>
    <footer>© Example News</footer>
    </body></html>
    """

    // MARK: Normalization & validation

    @Test("Normalizes typed and pasted links")
    func normalize() {
        #expect(ExternalURL.normalize("  https://www.Example-News.com/world/ai-rules?utm_source=x&id=42#comments ")?.absoluteString
                == "https://www.example-news.com/world/ai-rules?id=42")
        #expect(ExternalURL.normalize("example-news.com/world/ai")?.absoluteString == "https://example-news.com/world/ai")
        #expect(ExternalURL.normalize("www.bbc.co.uk")?.absoluteString == "https://www.bbc.co.uk/")
        #expect(ExternalURL.normalize("<https://site.ro/a?fbclid=abc>")?.absoluteString == "https://site.ro/a")
        #expect(ExternalURL.normalize("http://site.ro:8080/a")?.absoluteString == "http://site.ro:8080/a")
        #expect(ExternalURL.normalize("site.ro:8080/a")?.absoluteString == "https://site.ro:8080/a")
        #expect(ExternalURL.normalize("//cdn.site.ro/a")?.absoluteString == "https://cdn.site.ro/a")
        #expect(ExternalURL.normalize("HTTPS://SITE.RO/Path")?.absoluteString == "https://site.ro/Path")
    }

    @Test("Refuses anything that is not a web link")
    func refuse() {
        for input in ["", "   ", "javascript:alert(1)", "file:///etc/passwd", "mailto:ana@site.ro", "ftp://site.ro/a",
                      "localhost", "http://localhost:3000", "știri de azi", "https://user:pass@site.ro/a", "https://site .ro/a",
                      "https://", "https://.ro", "data:text/html,hi"] {
            #expect(ExternalURL.normalize(input) == nil, "\(input) should be refused")
        }
    }

    @Test("The clipboard pre-fills only an explicit http(s) link")
    func pasteboard() {
        #expect(ExternalURL.pasteboardLink("https://site.ro/a\n")?.absoluteString == "https://site.ro/a")
        #expect(ExternalURL.pasteboardLink("site.ro/a") == nil)
        #expect(ExternalURL.pasteboardLink("Citește https://site.ro/a") == nil)
        #expect(ExternalURL.pasteboardLink(nil) == nil)
    }

    @Test("Identity: tracking-free URL without www; aggregated outlets keep their canonical id")
    func identity() throws {
        let external = try #require(ExternalURL.normalize("https://www.example-news.com/world/ai-rules/?id=42"))
        #expect(ExternalURL.articleID(for: external) == "https://example-news.com/world/ai-rules?id=42")
        #expect(ExternalURL.domain(of: external) == "example-news.com")
        let outlet = try #require(URL(string: "https://www.digi24.ro/stiri/actualitate/ceva-3000000?utm_source=x"))
        #expect(ExternalURL.articleID(for: outlet) == URLCanonicalizer.canonical(outlet))
    }

    @Test("External source: `web:<domain>`, round-trips, never aggregated")
    func externalSource() throws {
        let source = NewsSource.external(domain: "WWW.Example-News.com")
        #expect(source.rawValue == "web:example-news.com")
        #expect(source.isExternal && !source.isCustom && !source.isBuiltIn)
        #expect(source.displayName == "example-news.com")
        #expect(source.homepageURL.absoluteString == "https://example-news.com")
        #expect(NewsSource(rawValue: "web:example-news.com") == source)
        #expect(NewsSource(rawValue: "web:") == nil)
        #expect(NewsSource(rawValue: "web:no-dot") == nil)
        #expect(NewsSource(rawValue: "web:Bad Host.com") == nil)
        #expect(!NewsSource.allCases.contains(source))
        let decoded = try JSONDecoder().decode(NewsSource.self, from: JSONEncoder().encode(source))
        #expect(decoded == source)
        #expect(NewsSource.digi24.isBuiltIn && !NewsSource.digi24.isExternal)
    }

    // MARK: Extraction

    @Test("Any page becomes a Reader article: title, byline, exact date, image, lead")
    func makeArticle() throws {
        let url = try #require(ExternalURL.normalize("https://www.example-news.com/world/ai-rules"))
        let extracted = ArticleExtractor.extract(html: Self.page, url: url)
        #expect(ExternalArticle.isReadable(extracted))
        let article = ExternalArticle.make(url: url, extracted: extracted)
        #expect(article.source == .external(domain: "example-news.com"))
        #expect(article.title == "Europe agrees new rules for artificial intelligence")
        #expect(article.author == "Jane Smith")
        #expect(article.hasVerifiedDate)
        #expect(article.publishedAt == ISO8601DateFormatter().date(from: "2026-12-20T09:30:00Z"))
        #expect(article.imageURL?.absoluteString == "https://cdn.example-news.com/img/ai.jpg")
        #expect(article.summary.hasPrefix("European Union negotiators"))
        #expect(article.id == "https://example-news.com/world/ai-rules")
    }

    @Test("A page without a date is never shown as just published")
    func undated() throws {
        let url = try #require(URL(string: "https://example-news.com/a"))
        let extracted = ExtractedArticle(title: "T", blocks: [.paragraph(String(repeating: "Text lung al articolului. ", count: 20))], method: .readability)
        let article = ExternalArticle.make(url: url, extracted: extracted, now: Date(timeIntervalSince1970: 1_000))
        #expect(!article.hasVerifiedDate)
        #expect(ExternalArticle.summary(String(repeating: "cuvânt ", count: 100)).count <= 301)
    }

    @Test("openExternal fetches, extracts and caches; offline it serves the cached copy")
    func openExternal() async throws {
        let store = try makeStore()
        let url = try #require(URL(string: "https://example-news.com/world/ai-rules"))
        let online = ArticleContentService(externalClient: StubClient([(url.absoluteString, 200, Self.page)]), store: store)
        let page = try await online.openExternal(url)
        #expect(page.article.title == "Europe agrees new rules for artificial intelligence")
        #expect(await store.extracted(id: page.article.id) != nil)

        let offline = ArticleContentService(externalClient: StubClient([]), store: store)
        let cached = try await offline.openExternal(url)
        #expect(cached.content.blocks == page.content.blocks)

        let other = try #require(URL(string: "https://example-news.com/missing"))
        await #expect(throws: ExternalPage.Failure.self) { try await offline.openExternal(other) }
    }

    @Test("A page with no readable article is refused")
    func notReadable() async throws {
        let url = try #require(URL(string: "https://example-news.com/login"))
        let service = ArticleContentService(externalClient: StubClient([(url.absoluteString, 200, "<html><body><form><input></form></body></html>")]), store: nil)
        await #expect(throws: ExternalPage.Failure.notReadable) { try await service.openExternal(url) }
    }

    @Test("A site slower than the limit times out")
    func timeout() async {
        await #expect(throws: ExternalPage.Failure.timedOut) {
            try await ArticleContentService.withTimeout(0.05) {
                try await Task.sleep(for: .seconds(5))
                return 1
            }
        }
        let value = try? await ArticleContentService.withTimeout(5) { 7 }
        #expect(value == 7)
    }

    // MARK: Offline save

    @Test("„Salvează offline” keeps the page in Salvate and in the full-text index, under its domain")
    func saveOffline() async throws {
        let url = URL.temporaryDirectory.appending(path: "stiri-external-\(UUID().uuidString)/db.sqlite")
        let page = try #require(URL(string: "https://example-news.com/world/ai-rules"))
        let extracted = ArticleExtractor.extract(html: Self.page, url: page)
        let article = ExternalArticle.make(url: page, extracted: extracted)
        do {
            let store = try ArticleStore(fileURL: url)
            await store.saveExternal(article, content: extracted)
        }
        // Reopened from disk: decodes with its `Extern / Web` source.
        let store = try ArticleStore(fileURL: url)
        let saved = await store.savedEntries()
        #expect(saved.map(\.id) == [article.id])
        #expect(saved.first?.article.source.externalDomain == "example-news.com")
        #expect(await store.savedExternalEntries().count == 1)
        #expect(await store.extracted(id: article.id)?.blocks == extracted.blocks)
        #expect(await store.hasIndexedBody(id: article.id))
        // Headline, byline and body text are all searchable offline.
        #expect(await store.searchLocal(SearchQuery(text: "artificial intelligence")).map(\.id) == [article.id])
        #expect(await store.searchLocal(SearchQuery(text: "biometric")).map(\.id) == [article.id])
        // Pruning keeps saved pages.
        await store.prune(now: .now.addingTimeInterval(400 * 86400))
        #expect(await store.savedEntries().map(\.id) == [article.id])
        #expect(await store.extracted(id: article.id) != nil)
    }
}
