import Foundation
import Testing
@testable import StiriCore

@Suite("Clickbait score")
struct ClickbaitTests {
    @Test("Bait is flagged", arguments: [
        "HALUCINANT! Ce au găsit polițiștii în casa unui pensionar", "BOMBĂ în showbiz! Divorțul anului", "INCREDIBIL ce a făcut un șofer pe autostradă",
        "ȘOCANT: imagini de la nuntă", "Mesaj cutremurător al unei mame", "SENZAȚIONAL! România a uimit lumea", "Nu o să crezi cât costă o cafea la mare",
        "Un gest IREAL pe stadion", "Vezi ce a pățit o turistă în Grecia", "Află cine este bărbatul din imagine", "Ce s-a întâmplat de fapt la petrecerea vedetelor",
        "Motivul incredibil pentru care a fost dat afară", "A făcut anunțul momentului: ce urmează pentru pensionari", "Toți românii trebuie să știe asta despre facturi",
        "S-a întâmplat chiar azi!!! Nimeni nu a reacționat", "Chiar e adevărat?! Decizia luată peste noapte", "Şocant! Ce a mâncat un copil la grădiniţă", "DEVASTATOR pentru familie: vestea primită azi",
    ])
    func bait(title: String) {
        let verdict = EditorialQualityAnalyzer.clickbait(title: title)
        #expect(verdict.isLikelyClickbait, "\(verdict.score) \(verdict.reasons)")
        #expect(!verdict.reasons.isEmpty)
    }

    @Test("News is not, including genuine alerts, quotes and literal words", arguments: [
        "ALERTĂ: Cod roșu de inundații în Bacău și Neamț până la ora 18:00", "BREAKING: Guvernul a adoptat bugetul pe 2027", "EXCLUSIV Digi24: Interviu cu premierul Ilie Bolojan",
        "BOMBĂ din Al Doilea Război Mondial, găsită la Constanța", "Alertă cu bombă la Judecătoria Sectorului 1", "Un cutremur cu magnitudinea 4,2 s-a produs în Vrancea",
        "Cutremur devastator în Turcia: peste 1.000 de morți", "Trump, despre negocieri: „Este incredibil ce au făcut”", "BNR menține dobânda cheie la 6,5%", "ANAF începe controalele la firmele de construcții",
        "Ce se întâmplă cu pensiile de la 1 ianuarie", "Cum se calculează impozitul pe clădiri în 2027", "Simona Halep a câștigat turneul de la Cluj!", "Cine sunt noii miniștri ai Guvernului", "",
    ])
    func news(title: String) {
        let verdict = EditorialQualityAnalyzer.clickbait(title: title)
        #expect(!verdict.isLikelyClickbait, "\(verdict.score) \(verdict.reasons)")
    }

    @Test("Scores stay within 0–100 and add up")
    func bounds() {
        let worst = EditorialQualityAnalyzer.clickbait(title: "ȘOCANT! HALUCINANT! Nu o să crezi! Vezi ce a făcut, toți românii trebuie să știe!!!")
        #expect(worst.score == 100)
        #expect(worst.score > EditorialQualityAnalyzer.clickbait(title: "Mesaj cutremurător al unei mame").score)
        #expect(ClickbaitVerdict(score: 400, reasons: []).score == 100)
    }

    @Test("Few headlines of the captured feeds are flagged")
    func captures() throws {
        var titles: [String] = []
        for source in NewsSource.builtIn { titles += try Fixture.articles(source).map(\.title) }
        let flagged = titles.filter { EditorialQualityAnalyzer.clickbait(title: $0).isLikelyClickbait }
        print("CLICKBAIT", flagged.count, titles.count, flagged)
        #expect(titles.count > 50)
        #expect(flagged.count * 10 < titles.count)
    }

    @Test("The filter hides only bait, counts as active and is off by default")
    func filter() {
        #expect(!QuickFilters().hideClickbait)
        let filters = QuickFilters(hideClickbait: true)
        #expect(filters.isActive)
        #expect(!filters.allows(article("ȘOCANT: imagini de la nuntă"), isRead: false))
        #expect(filters.allows(article("BNR menține dobânda cheie"), isRead: false))
        #expect(QuickFilters().allows(article("ȘOCANT: imagini de la nuntă"), isRead: false))
    }
}

@Suite("Factual density and comparison")
struct FactualDensityTests {
    private func content(_ blocks: [ArticleBlock]) -> ExtractedArticle { ExtractedArticle(title: "T", blocks: blocks, method: .readability) }

    @Test("Short, standard and documented texts")
    func levels() {
        #expect(EditorialQualityAnalyzer.density(of: content([.paragraph("O știre foarte scurtă.")])).level == .brief)
        let filler = Array(repeating: "Oamenii au așteptat rezultatul anunțat de organizatori pentru că programul fusese schimbat.", count: 45).joined(separator: " ")
        let plain = EditorialQualityAnalyzer.density(of: content([.paragraph(filler)]))
        #expect(plain.wordCount == 540)
        #expect(plain.level == .standard)
        let documented = EditorialQualityAnalyzer.density(of: content([
            .paragraph(filler),
            .paragraph("„Vom aloca 12,5 miliarde de lei pentru spitale în acest an”, a declarat ministrul Alexandru Rogobete."),
            .paragraph("Potrivit unui comunicat al Ministerului Sănătății, 340 de paturi și 1.200 de angajați sunt vizați, adică 14% din total. Curtea de Conturi a verificat 27 de contracte."),
        ]))
        #expect(documented.level == .documented)
        #expect(documented.officialSourceCount >= 3)
        #expect(documented.level.label == "Documentat / Detaliat")
        #expect(FactualDensity.Level.brief < .documented)
    }

    @Test("Years, dates and clock times are not figures")
    func numbers() {
        func count(_ text: String) -> Int { EditorialQualityAnalyzer.density(text: text, quoteCount: 0).numberCount }
        #expect(count("Pe 12 ianuarie 2027, la ora 18:30, ședința a început.") == 0)
        #expect(count("Au fost 34 de răniți și pagube de 1.200.000 de lei, cu 12,5% mai mult.") == 3)
    }

    @Test("Order, first outlet, delays and labels")
    func comparison() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let a = article("Guvernul a adoptat bugetul", source: .digi24, date: start.addingTimeInterval(720))
        let b = article("ȘOCANT: ce ascunde bugetul", source: .protv, date: start)
        var c = article("Bugetul, explicat", source: .hotnews, date: start.addingTimeInterval(-5000))
        c.datePrecision = .day
        let dense = FactualDensity(wordCount: 420, quoteCount: 3, numberCount: 8, officialSourceCount: 2)
        let rows = StoryComparison(articles: [a, b, c, a], densities: [a.id: dense]).rows
        #expect(rows.map(\.id) == [b.id, a.id, c.id])
        #expect(rows[0].isFirst && rows[0].lagText == nil && rows[0].badge == .clickbait)
        #expect(rows[1].lagText == "+12 min")
        #expect(rows[1].wordText == "420 cuv.")
        #expect(rows[1].quoteText == "3 citate")
        #expect(rows[1].badge == .documented)
        // Only a day is known: no claim about the order.
        #expect(rows[2].lagText == nil && rows[2].density == nil && rows[2].badge == nil)
        // One known time alone proves nothing.
        #expect(StoryComparison(articles: [a, c]).rows.allSatisfy { !$0.isFirst })
        // A date read from the page wins.
        let verified = StoryComparison(articles: [a, b, c], dates: [c.id: start.addingTimeInterval(-3900)]).rows
        #expect(verified[0].id == c.id && verified[0].isFirst)
        #expect(verified[1].lagText == "+1 h 05 min")
    }
}

private func article(_ title: String, source: NewsSource = .digi24, date: Date = .now) -> Article {
    Article(id: title, source: source, title: title, summary: "", url: URL(string: "https://example.ro/a")!, imageURL: nil,
            publishedAt: date, category: .actualitate, rawCategory: nil, isNoise: false)
}
