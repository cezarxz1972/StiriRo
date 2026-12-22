import Foundation
import Testing
@testable import StiriCore

@Suite("Article extraction")
struct ArticleExtractionTests {
    struct Case: Sendable, CustomStringConvertible {
        let file: String
        let url: String
        let expectedPhrase: String
        var description: String { file }
    }

    static let cases: [Case] = [
        Case(
            file: "article_digi.html",
            url: "https://www.digi24.ro/stiri/actualitate/politica/ministra-mediului-nicusor-dan-a-sunat-o-pe-giorgia-meloni-azi-noapte-l-am-vazut-ca-omul-de-stat-care-se-lupta-pentru-romani-4077061",
            expectedPhrase: "Intotero"
        ),
        Case(
            file: "article_protv.html",
            url: "https://stirileprotv.ro/stiri/vremea/un-nou-episod-de-iarna-grea-in-romania-cod-galben-de-viscol-si-temperaturi-de-pana-la-13-grade.html",
            expectedPhrase: "cod galben"
        ),
        Case(
            file: "article_obs.html",
            url: "https://observatornews.ro/extern/momentul-exploziilor-devastatoare-din-serbia-marturii-din-infern-nea-aruncat-ca-pe-niste-papusi-de-carpa-675385.html",
            expectedPhrase: "explozii"
        ),
    ]

    @Test("Extracts title, lead image and a clean multi-paragraph body", arguments: cases)
    func extracts(testCase: Case) throws {
        let html = try Fixture.string(testCase.file)
        let url = try #require(URL(string: testCase.url))
        let article = ArticleExtractor.extract(html: html, url: url)

        #expect(article.method != .feedSummary)
        #expect(!article.title.isEmpty)
        #expect(article.leadImageURL != nil)
        #expect(article.wordCount >= 80)
        #expect(article.readingMinutes >= 1)

        let text = article.blocks.compactMap { block -> String? in
            if case .paragraph(let value) = block { value } else { nil }
        }.joined(separator: "\n")
        #expect(text.localizedStandardContains(testCase.expectedPhrase))

        // No ads, scripts or cookie text leaked into the body.
        for junk in ["googletag", "cX.callQueue", "AdSense", "document.createElement", "cookie", "{\""] {
            #expect(!text.contains(junk), "body contains \(junk)")
        }
    }

    @Test("Publish date and author are found where the page exposes them")
    func metadata() throws {
        let html = try Fixture.string("article_protv.html")
        let url = try #require(URL(string: Self.cases[1].url))
        let article = ArticleExtractor.extract(html: html, url: url)
        #expect(article.publishedAt != nil)
        #expect(article.author?.isEmpty == false)
        #expect(!article.title.hasSuffix("Știrile ProTV"))

        let obs = ArticleExtractor.extract(html: try Fixture.string("article_obs.html"), url: try #require(URL(string: Self.cases[2].url)))
        #expect(obs.author == "Iulia Pop")
        // Observator's lead paragraph lives outside the body container.
        #expect(obs.blocks.first == .paragraph(obs.blocks.first.flatMap { if case .paragraph(let t) = $0, t.hasPrefix("Catastrofă") { t } else { nil } } ?? "missing lead"))
        #expect(obs.publishedAt != nil)
    }

    @Test("Unknown site falls back to Readability-style extraction")
    func genericFallback() throws {
        let paragraph = "Acesta este un paragraf lung de test care descrie un eveniment important petrecut astăzi în oraș, cu multe detalii utile pentru cititor."
        let html = """
        <html><head><title>T</title><meta property="og:title" content="Titlu generic"></head><body>
        <div class="menu"><p>Acasă</p></div>
        <div class="banner-top"><p>Reclamă mare aici</p></div>
        <div class="story"><p>\(paragraph)</p><p>Al doilea paragraf aduce alte informații despre urmările întâmplării, cu declarații ale martorilor și cifre de la pompieri.</p><p>La final, autoritățile au promis un raport complet până luni dimineață, după ce vor fi verificate cu atenție toate imaginile primite de la locuitorii zonei.</p></div>
        <script>var ad = 1;</script></body></html>
        """
        let article = ArticleExtractor.extract(html: html, url: try #require(URL(string: "https://example.ro/a")))
        #expect(article.title == "Titlu generic")
        #expect(article.blocks.count == 3)
        #expect(article.method == .readability || article.method == .sourceRules)
    }

    @Test("Garbage HTML falls back to the RSS summary without crashing")
    func garbage() throws {
        let article = ArticleExtractor.extract(
            html: "<<<>>>", url: try #require(URL(string: "https://example.ro/a")),
            fallbackTitle: "Titlu", fallbackSummary: "Rezumat din RSS"
        )
        #expect(article.method == .feedSummary)
        #expect(article.blocks == [.paragraph("Rezumat din RSS")])
    }
}
