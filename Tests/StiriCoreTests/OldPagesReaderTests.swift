import Foundation
import Testing
@testable import StiriCore

/// What real pages of 2009–2026 showed the Reader getting wrong (some 550 read in Dec 2026).
@Suite("Reader: old pages")
struct OldPagesReaderTests {
    static let sentence = "Echipa din Oradea s-a impus pe terenul adversarilor prin golurile marcate în prima repriză și în prelungiri, din penalti."

    static func digi24(_ body: String, meta: String = "") -> ExtractedArticle {
        ArticleExtractor.extract(html: """
            <html><head><meta property="og:title" content="Victorie în deplasare pentru FC Bihor">\(meta)</head><body>
            <div class="entry data-app-meta-article"><p>\(sentence)</p><p>În urma victoriei, echipa a urcat pe locul zece în clasament, la egalitate de puncte cu formația din Cluj, și se pregătește acum să primească vizita celor de la Mediaș.</p>\(body)</div></body></html>
            """, url: URL(string: "https://www.digi24.ro/regional/digi24-oradea/fotbal-victorie-in-deplasare-453226")!)
    }

    static func paragraphs(_ article: ExtractedArticle) -> [String] {
        article.blocks.compactMap { if case .paragraph(let text) = $0 { text } else { nil } }
    }

    @Test("Digi24's local desks sign in the last line: the reporter becomes the byline and the line leaves the text", arguments: [
        ("<p>Redactor: Nicolae Mihalcea<br>Editor web: Adrian Laboș</p>", "Nicolae Mihalcea"),
        ("<p>Reporter: Anca Deac<br>Operator: Constantin Gheorghiţă<br>Editor web: Adrian Laboş</p>", "Anca Deac"),
        ("<p><em>Reporter: Claudiu Loghin / Operator: Mihai Stan</em></p>", "Claudiu Loghin"),
        ("<p>Reporter: Marius Ţuca</p><p>Operator: Liviu Hagiu</p><p>Editor web: Dana Costache</p>", "Marius Ţuca"),
        ("<p>Reporteri: Ana-Maria Pop, Ion Ene</p>", "Ana-Maria Pop, Ion Ene"),
        ("<p>Editor web: Dana Costache</p>", "Dana Costache"),
        ("<p>Reporter: Ionuţ Suciu<br>Car Digi Sport Oradea<br>Editor web: Călin Țenche</p>", "Ionuţ Suciu"),
    ])
    func staffLine(line: String, author: String) {
        let article = Self.digi24(line)
        #expect(article.author == author)
        #expect(Self.paragraphs(article).count == 2)
        #expect(!Self.paragraphs(article).joined().contains(author))
    }

    @Test("An interview's questions name nobody and stay", arguments: [
        "Reporter: Unde ai lucrat?", "Reporter: Praf, căldură, salopetă, bocanci. Nu e greu?", "Reporter: A fost o coproducție?",
        "Reporter: Da.", "Reprezentant firmă: Nu pot să vă spun.", "Autor: angie (Angela Burza)", "Video: Balada pescarului",
    ])
    func interview(line: String) {
        #expect(StaffLine.staff(line) == nil)
        #expect(StaffLine.byline(html: "<p>\(line)</p>") == nil)
    }

    @Test("An account's name is written as a person's, a site's stays")
    func accountName() {
        #expect(AuthorNormalizer.normalize("adelin.dumitru") == "Adelin Dumitru")
        #expect(AuthorNormalizer.normalize("hotnews.ro") == "hotnews.ro")
        #expect(AuthorNormalizer.normalize("R.V.") == "R.V.")
    }

    @Test("The editor's initials under a signed story do not replace its reporter")
    func editorInitials() {
        let article = Self.digi24("<div class=\"author-meta\"><a href=\"/autor/toma-petcu\">Toma Petcu</a></div><p>Editor : <a href=\"/autor/georgiana-marina\">G.M.</a></p>",
                                  meta: "<script type=\"application/ld+json\">{\"@type\":\"NewsArticle\",\"author\":{\"@type\":\"Person\",\"name\":\"Toma Petcu\"}}</script>")
        #expect(article.author == "Toma Petcu")
    }

    @Test("Headlines of other stories, as linked subheadings or under „Citește și:”, are not the story's text")
    func otherStories() {
        let link = "<a href=\"/stiri/actualitate/o-alta-stire-453100\">Declarația martorului care a anunțat primul Departamentul de Urgență</a>"
        let article = Self.digi24("<h3>\(link)</h3><h2>Ce urmează pentru echipă</h2><p>Următorul meci se joacă peste o săptămână.</p><p><strong>Citeşte şi:</strong></p><p><strong>\(link)</strong></p><p>Biletele se pun în vânzare luni.</p>")
        #expect(article.blocks.compactMap { if case .heading(let text) = $0 { text } else { nil } } == ["Ce urmează pentru echipă"])
        #expect(Self.paragraphs(article).suffix(2) == ["Următorul meci se joacă peste o săptămână.", "Biletele se pun în vânzare luni."])
        // Without that line, a paragraph that is only a link is a sentence of the story.
        #expect(Self.paragraphs(Self.digi24("<p>\(link)</p>")).last == "Declarația martorului care a anunțat primul Departamentul de Urgență")
    }

    @Test("An outlet's own card is not the story's picture")
    func cards() {
        let gateway = "https://s.iw.ro/gateway/g/ZmlsZVNvdXJjZT1odHRwcyUzQSUyRiUy/Rnd3dy5kaWdpMjQucm8lMkZzdGF0aWMl/MkZ0aGVtZS1yZXBvJTJGYmluJTJGaW1h/Z2VzJTJGZGlnaTI0LXJvLnBuZyZ3PTEy/MDAmaD02MzAmemM9MSZoYXNoPTMyOTg3/N2FkNmU5OGJkNmM2YzhhMWUyMzlmOWNkMDYw.thumb.jpg"
        for card in [gateway, "https://hotnews.ro/wp-content/uploads/2024/04/hotnews.jpg"] {
            #expect(PromoImageFilter.isPromo(URL(string: card)!))
            #expect(Self.digi24("", meta: "<meta property=\"og:image\" content=\"\(card)\">").leadImageURL == nil)
        }
        #expect(!PromoImageFilter.isPromo(URL(string: "https://hotnews.ro/wp-content/uploads/2024/04/protest-hotnews.jpg")!))
    }

    @Test("A story of one sentence is shown whole, not cut like its summary")
    func oneSentence() {
        let text = "Iata dovada ca nu numai carutele cu prosti se pot rasturna. Mii de multumiri domnului primar, firmelor de cablu, dar mai ales divinitatii pentru cablurile puternice, rezistente, capabile sa sustina stalpii societatii."
        let article = ArticleExtractor.extract(html: "<html><head><meta property=\"og:title\" content=\"Cablurile suspendate ale Semiramidei\"></head><body><div class=\"article-single-content\"><p id=\"1\"><strong>\(text)</strong></p></div></body></html>",
                                               url: URL(string: "https://hotnews.ro/cablurile-suspendate-ale-semiramidei-1642007")!, fallbackSummary: "Iata dovada ca nu numai carutele cu prosti se pot rasturna. Mii de multumiri…")
        #expect(Self.paragraphs(article) == [text])
    }
}
