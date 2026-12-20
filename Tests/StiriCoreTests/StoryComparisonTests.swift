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
    func order() throws {
        let comparison = try #require(StoryComparisonBuilder.build([
            Self.article(.hotnews, "2026-12-20T14:39:30"),
            Self.article(.agerpres, "2026-12-20T12:00:00", precision: .day),
            Self.article(.kanald, "2026-12-20T09:00:00", precision: .unknown),
            Self.article(.digi24, "2026-12-20T14:12:50"),
            Self.article(.protv, "2026-12-20T14:16:10", precision: .minute),
        ]))
        #expect(comparison.entries.map(\.source) == [.digi24, .protv, .hotnews, .agerpres, .kanald])
        #expect(comparison.entries.map(\.deltaText) == ["Primul", "+4 min", "+27 min", nil, nil])
        #expect(comparison.entries.map(\.timeText) == ["14:12", "14:16", "14:39", "Oră neverificată", "Oră neverificată"])
        #expect(comparison.entries.map(\.isFirstToPublish) == [true, false, false, false, false])
        #expect(comparison.summary == "Acoperit de 5 surse · Primul: Digi24 la 14:12")
    }

    @Test("Outlets within one minute tie; 61 seconds is second place")
    func ties() throws {
        let tied = try #require(StoryComparisonBuilder.build([
            Self.article(.digi24, "2026-12-20T14:12:00"), Self.article(.protv, "2026-12-20T14:13:00"), Self.article(.hotnews, "2026-12-20T14:13:01"),
        ]))
        #expect(tied.entries.map(\.deltaText) == ["Primul", "Primul", "+1 min"])
        #expect(tied.summary == "Acoperit de 3 surse · Primii: Digi24 și Știrile ProTV la 14:12")
    }

    @Test("Nobody is first when no hour is verified")
    func allUnverified() throws {
        let comparison = try #require(StoryComparisonBuilder.build([
            Self.article(.digi24, "2026-12-20T14:12:00", precision: .unknown), Self.article(.agerpres, "2026-12-20T12:00:00", precision: .day),
        ]))
        #expect(comparison.first.isEmpty)
        #expect(comparison.summary == "Acoperit de 2 surse")
    }

    @Test("A story that crosses midnight prints the day; long delays read as hours and days")
    func midnight() throws {
        let comparison = try #require(StoryComparisonBuilder.build([
            Self.article(.digi24, "2026-12-19T23:58:00"), Self.article(.protv, "2026-12-20T00:03:00"),
            Self.article(.hotnews, "2026-12-20T01:03:00"), Self.article(.observator, "2026-12-21T02:58:00"),
        ]))
        #expect(comparison.entries.map(\.timeText) == ["19 dec · 23:58", "20 dec · 00:03", "20 dec · 01:03", "21 dec · 02:58"])
        #expect(comparison.entries.map(\.deltaText) == ["Primul", "+5 min", "+1 h 05 min", "+1 zi 3 h"])
    }

    @Test("One row per outlet, its earliest; one outlet alone is no comparison")
    func perOutlet() throws {
        let early = Self.article(.digi24, "2026-12-20T10:00:00", slug: "a"), late = Self.article(.digi24, "2026-12-20T12:00:00", slug: "b")
        #expect(StoryComparisonBuilder.build([early, late]) == nil)
        let comparison = try #require(StoryComparisonBuilder.build([late, Self.article(.protv, "2026-12-20T11:00:00"), early]))
        #expect(comparison.entries.map(\.id) == [early.id, "https://protv.ro/stire"])
    }

    @Test("Facts learned later (page hour, byline, first paragraph) are used")
    func learned() throws {
        let agerpres = Self.article(.agerpres, "2026-12-20T12:00:00", precision: .day, summary: "")
        let comparison = try #require(StoryComparisonBuilder.build(
            [agerpres, Self.article(.digi24, "2026-12-20T10:00:00", author: "de Ana Pop")],
            author: { $0.source == .agerpres ? "Mariana Nica" : $0.author },
            date: { $0.source == .agerpres ? VerifiedDate(date: Self.at("2026-12-20T09:45:00"), precision: .minute)
                : VerifiedDate(date: $0.publishedAt, precision: .second) },
            lead: { _ in "Primul paragraf." }))
        #expect(comparison.entries.map(\.author) == ["Mariana Nica", "Ana Pop"])
        #expect(comparison.entries.map(\.lead) == ["Primul paragraf.", "Rezumat."])
        #expect(comparison.first.map(\.source) == [.agerpres])
    }

    @Test("Markdown is chronological, escaped and the same on every run")
    func markdown() throws {
        let articles = [Self.article(.protv, "2026-12-20T14:16:00", title: "Buget | vot [live]", summary: "Al doilea lead."),
                        Self.article(.digi24, "2026-12-20T14:12:00", author: "Ana Pop", summary: "Primul lead."),
                        Self.article(.kanald, "2026-12-20T14:00:00", precision: .unknown, summary: "")]
        let markdown = try #require(StoryComparisonBuilder.build(articles)).toMarkdown()
        #expect(markdown == """
        ## Comparație între redacții — Cine a dat primul

        Acoperit de 3 surse · Primul: Digi24 la 14:12

        | Nr. | Redacție | Ora | Diferență | Jurnalist | Titlu |
        | ---: | --- | --- | --- | --- | --- |
        | 1 | Digi24 | 14:12 | Primul | Ana Pop | [Guvernul a aprobat bugetul](https://digi24.ro/stire) |
        | 2 | Știrile ProTV | 14:16 | +4 min | — | [Buget \\| vot \\[live\\]](https://protv.ro/stire) |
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
        #expect(StoryComparisonBuilder.build(articles.reversed())?.toMarkdown() == markdown)
    }

    @Test("The lead snippet is cut at a word")
    func snippet() {
        let long = Array(repeating: "cuvânt", count: 80).joined(separator: " ")
        let cut = StoryComparisonBuilder.snippet(long)
        #expect(cut.count <= 241 && cut.hasSuffix("cuvânt…"))
        #expect(StoryComparisonBuilder.snippet("Scurt.") == "Scurt.")
    }
}
