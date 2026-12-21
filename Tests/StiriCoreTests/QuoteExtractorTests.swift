import Foundation
import Testing
@testable import StiriCore

@Suite("Quote extractor (Citate)")
struct QuoteExtractorTests {
    @Test("Romanian „…” quotes with a speaker after the quote")
    func speakerAfter() {
        let quotes = QuoteExtractor.extract(fromText:
            "„Nu vom crește TVA-ul anul viitor, oricât de grea ar fi situația”, a declarat ministrul Finanțelor, Alexandru Nazare.")
        #expect(quotes.count == 1)
        #expect(quotes.first?.text == "Nu vom crește TVA-ul anul viitor, oricât de grea ar fi situația")
        #expect(quotes.first?.speaker == "Alexandru Nazare")
    }

    @Test("Speaker before the quote: verb, colon and „potrivit lui”")
    func speakerBefore() {
        #expect(QuoteExtractor.extract(fromText: "Ilie Bolojan a declarat: „Guvernul își asumă răspunderea pe pachetul fiscal.”")
            .first?.speaker == "Ilie Bolojan")
        #expect(QuoteExtractor.extract(fromText: "Nicușor Dan: „Bucureștiul are nevoie de o reformă reală a transportului.”")
            .first?.speaker == "Nicușor Dan")
        #expect(QuoteExtractor.extract(fromText: "Potrivit lui Radu Burnete, „economia intră într-o perioadă dificilă de ajustare”.")
            .first?.speaker == "Radu Burnete")
        #expect(QuoteExtractor.extract(fromText: "„Vom avea rezultate până la sfârșitul lunii martie”, a precizat premierul Ilie Bolojan.")
            .first?.speaker == "Ilie Bolojan")
        #expect(QuoteExtractor.extract(fromText: "Premierul Ilie Bolojan a spus: „Nu există alternativă la reducerea deficitului.”")
            .first?.speaker == "Ilie Bolojan")
    }

    @Test("No speaker when the sentence names none")
    func noSpeaker() {
        let quote = QuoteExtractor.extract(fromText: "Documentul precizează că „măsurile se aplică de la 1 ianuarie pentru toate firmele”.").first
        #expect(quote != nil)
        #expect(quote?.speaker == nil)
    }

    @Test("Every mark style: “…”, \"…\", «…» and „…“")
    func markStyles() {
        let text = """
        El a spus “aceasta este o decizie istorică pentru țară” ieri. Apoi "nu renunțăm niciodată la acest proiect" \
        și «vom continua negocierile la Bruxelles». Ea: „rezultatul ne bucură pe toți foarte mult“.
        """
        let quotes = QuoteExtractor.extract(fromText: text).map(\.text)
        #expect(quotes == [
            "aceasta este o decizie istorică pentru țară",
            "nu renunțăm niciodată la acest proiect",
            "vom continua negocierile la Bruxelles",
            "rezultatul ne bucură pe toți foarte mult",
        ])
    }

    @Test("Short air quotes are dropped; duplicates across blocks are merged")
    func filtersAndDeduplicates() {
        let blocks: [ArticleBlock] = [
            .heading("„Titlu” scurt"),
            .paragraph("Așa-numitul „pachet fiscal” a fost votat. „Aceasta este o zi foarte importantă pentru noi”, a spus Ion Popescu."),
            .paragraph("Repetăm: „Aceasta este o zi foarte importantă pentru noi.”"),
            .quote("Nu am cerut niciodată funcții, am cerut doar respect pentru oamenii din teritoriu."),
            .image(URL(string: "https://example.com/a.jpg")!, caption: "„Foto” de arhivă"),
        ]
        let quotes = QuoteExtractor.extract(from: blocks)
        #expect(quotes.map(\.text) == [
            "Aceasta este o zi foarte importantă pentru noi",
            "Nu am cerut niciodată funcții, am cerut doar respect pentru oamenii din teritoriu.",
        ])
        #expect(quotes.first?.speaker == "Ion Popescu")
        #expect(quotes.first?.blockIndex == 1)
        #expect(quotes.last?.blockIndex == 3)
    }

    @Test("Nested «…» inside „…” stays one quote")
    func nested() {
        let quotes = QuoteExtractor.extract(fromText: "„Am citit articolul «Criza din energie» și sunt de acord cu el”, a adăugat Maria Ionescu.")
        #expect(quotes.count == 1)
        #expect(quotes.first?.text == "Am citit articolul «Criza din energie» și sunt de acord cu el")
        #expect(quotes.first?.speaker == "Maria Ionescu")
    }

    @Test("Copy formats: single citation and Markdown of all quotes")
    func copyFormats() {
        let url = URL(string: "https://www.hotnews.ro/stiri-politic-123")!
        let article = Article(id: url.absoluteString, source: .hotnews, title: "Bolojan: pachetul fiscal intră în vigoare",
                              summary: "", url: url, imageURL: nil, publishedAt: Date(timeIntervalSince1970: 1_797_000_000),
                              category: .politica, rawCategory: nil, isNoise: false)
        let quote = ExtractedQuote(text: "Nu există alternativă la reducerea deficitului", speaker: "Ilie Bolojan", blockIndex: 0)
        let citation = QuoteExtractor.citation(quote, article: article, author: "Andreea Pavel")
        #expect(citation == "„Nu există alternativă la reducerea deficitului” — HotNews, Andreea Pavel (\(EditorialDate.numeric(article.publishedAt))) | \(url.absoluteString)")
        #expect(QuoteExtractor.citation(quote, article: article, author: nil).contains("— HotNews ("))
        let markdown = QuoteExtractor.markdown([quote], article: article, author: "Andreea Pavel")
        #expect(markdown.hasPrefix("## Citate — Bolojan: pachetul fiscal intră în vigoare\n"))
        #expect(markdown.contains("> „Nu există alternativă la reducerea deficitului”"))
        #expect(markdown.contains("> — Ilie Bolojan"))
        #expect(markdown.contains("<\(url.absoluteString)>"))
    }
}
