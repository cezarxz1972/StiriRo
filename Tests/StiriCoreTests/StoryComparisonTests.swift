import Foundation
import Testing
@testable import StiriCore

@Suite("Story comparison")
struct StoryComparisonTests {
    static func at(_ stamp: String) -> Date { RomanianDateParser.date(from: stamp + "+02:00") ?? .distantPast }

    static func article(_ source: NewsSource, _ stamp: String, precision: DatePrecision = .second, title: String = "Guvernul a aprobat bugetul",
                        author: String? = nil, summary: String = "Rezumat.", slug: String = "stire") -> Article {
        let url = URL(string: "https://\(source.rawValue.replacing(":", with: "-")).ro/\(slug)") ?? URL(fileURLWithPath: "/")
        return Article(id: url.absoluteString, source: source, title: title, summary: summary, url: url, imageURL: nil,
                       publishedAt: at(stamp), category: .actualitate, rawCategory: nil, isNoise: false, author: author, datePrecision: precision)
    }

    @Test("Sorted from the earliest verified hour; unverified and day-only dates come last and never win")
    func order() {
        let comparison = StoryComparison(articles: [
            Self.article(.hotnews, "2026-12-20T14:39:50"),
            Self.article(.agerpres, "2026-12-20T12:00:00", precision: .day),
            Self.article(.kanald, "2026-12-20T09:00:00", precision: .unknown),
            Self.article(.digi24, "2026-12-20T14:12:50"),
            Self.article(.protv, "2026-12-20T14:16:10", precision: .minute),
        ])
        #expect(comparison.rows.map(\.article.source) == [.digi24, .protv, .hotnews, .agerpres, .kanald])
        #expect(comparison.rows.map(\.lagText) == [nil, "+3 min", "+27 min", nil, nil])
        #expect(comparison.rows.map(\.timeText) == ["14:12", "14:16", "14:39", "Oră neverificată", "Oră neverificată"])
        #expect(comparison.rows.map(\.isFirst) == [true, false, false, false, false])
        #expect(comparison.summary == "Acoperit de 5 surse · Primul: Digi24 la 14:12")
    }

    @Test("Outlets within one minute tie; 61 seconds is second place")
    func ties() {
        let tied = StoryComparison(articles: [
            Self.article(.digi24, "2026-12-20T14:12:00"), Self.article(.protv, "2026-12-20T14:13:00"), Self.article(.hotnews, "2026-12-20T14:13:01"),
        ])
        #expect(tied.rows.map(\.isFirst) == [true, true, false])
        #expect(tied.rows.map(\.lagText) == [nil, nil, "+1 min"])
        #expect(tied.summary == "Acoperit de 3 surse · Primii: Digi24 și Știrile ProTV la 14:12")
    }

    @Test("Nobody is first when no hour is verified")
    func allUnverified() {
        let comparison = StoryComparison(articles: [
            Self.article(.digi24, "2026-12-20T14:12:00", precision: .unknown), Self.article(.agerpres, "2026-12-20T12:00:00", precision: .day),
        ])
        #expect(comparison.rows.allSatisfy { !$0.isFirst })
        #expect(comparison.summary == "Acoperit de 2 surse")
    }

    @Test("A story that crosses midnight prints the day")
    func midnight() {
        let comparison = StoryComparison(articles: [
            Self.article(.digi24, "2026-12-19T23:58:00"), Self.article(.protv, "2026-12-20T00:03:00"), Self.article(.hotnews, "2026-12-20T01:03:00"),
        ])
        #expect(comparison.rows.map(\.timeText) == ["19 dec · 23:58", "20 dec · 00:03", "20 dec · 01:03"])
        #expect(comparison.rows.map(\.lagText) == [nil, "+5 min", "+1 h 05 min"])
    }

    @Test("Markdown is chronological, escaped, uses learned bylines and is the same on every run")
    func markdown() {
        let protv = Self.article(.protv, "2026-12-20T14:16:00", title: "Buget | vot [live]", summary: "Al doilea lead.")
        let articles = [protv, Self.article(.digi24, "2026-12-20T14:12:00", author: "de Ana Pop", summary: "Primul lead."),
                        Self.article(.kanald, "2026-12-20T14:00:00", precision: .unknown, summary: "")]
        let markdown = StoryComparison(articles: articles, authors: [protv.id: "Mariana Nica"]).toMarkdown()
        #expect(markdown == """
        ## Cine a dat primul

        Acoperit de 3 surse · Primul: Digi24 la 14:12

        | Nr. | Redacție | Ora | Diferență | Jurnalist | Titlu |
        | ---: | --- | --- | --- | --- | --- |
        | 1 | Digi24 | 14:12 | Primul | Ana Pop | [Guvernul a aprobat bugetul](https://digi24.ro/stire) |
        | 2 | Știrile ProTV | 14:16 | +4 min | Mariana Nica | [Buget \\| vot \\[live\\]](https://protv.ro/stire) |
        | 3 | Kanal D | Oră neverificată | — | — | [Guvernul a aprobat bugetul](https://kanald.ro/stire) |

        **Digi24** (14:12)

        > Primul lead.

        <https://digi24.ro/stire>

        **Știrile ProTV** (14:16)

        > Al doilea lead.

        <https://protv.ro/stire>

        **Kanal D** (Oră neverificată)

        <https://kanald.ro/stire>

        """)
        #expect(StoryComparison(articles: articles.reversed(), authors: [protv.id: "Mariana Nica"]).toMarkdown() == markdown)
    }
}
