import Foundation
import Testing
@testable import StiriCore

/// Builds articles at exact Bucharest times for the timeline, export and stats tests.
private enum Make {
    static func day(_ d: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var components = DateComponents(year: 2026, month: 12, day: d, hour: hour, minute: minute)
        components.timeZone = CalendarDay.timeZone
        return CalendarDay.calendar.date(from: components)!
    }

    static func article(_ title: String, _ source: NewsSource, at date: Date, summary: String = "", author: String? = nil,
                        category: NewsCategory = .actualitate, precision: DatePrecision? = .second, slug: String? = nil) -> Article {
        let path = slug ?? RomanianText.normalize(title).split(separator: " ").joined(separator: "-") + "-\(source.rawValue)"
        let url = URL(string: "\(source.homepageURL.absoluteString)stiri/\(path)")!
        return Article(id: URLCanonicalizer.canonical(url), source: source, title: title, summary: summary, url: url, imageURL: nil,
                       publishedAt: date, category: category, rawCategory: nil, isNoise: false, author: author, datePrecision: precision)
    }

    static func store() throws -> ArticleStore {
        try ArticleStore(fileURL: URL.temporaryDirectory.appending(path: "stiri-tes-\(UUID().uuidString)/db.sqlite"))
    }
}

@Suite("Story timeline (Cronologie)")
struct StoryTimelineTests {
    private let articles = [
        Make.article("Guvernul adoptă bugetul pe 2027", .digi24, at: Make.day(18, 9, 10)),
        Make.article("Guvernul a adoptat bugetul pe 2027", .hotnews, at: Make.day(18, 9, 40)),
        Make.article("Bugetul pe 2027 ajunge în Parlament", .protv, at: Make.day(19, 14, 5)),
        Make.article("Parlamentul votează bugetul pe 2027", .observator, at: Make.day(20, 11, 0)),
        Make.article("Parlamentul a votat bugetul pe 2027", .agerpres, at: Make.day(20, 21, 30)),
        Make.article("Bugetul pe 2027, fără dată", .kanald, at: Make.day(20, 23, 0), precision: .unknown),
    ]

    @Test("Groups by Bucharest calendar day, newest day first, clusters ordered by time")
    func groupsNewestFirst() {
        let timeline = StoryTimelineBuilder.build(articles, query: "buget 2027")
        #expect(timeline.days.map(\.day.iso) == ["2026-12-20", "2026-12-19", "2026-12-18"])
        #expect(timeline.articleCount == 5) // the undated one cannot be placed
        let first = timeline.days[2]
        #expect(first.clusters.count == 1)
        #expect(first.clusters[0].articles.map(\.source) == [.digi24, .hotnews])
        #expect(first.clusters[0].lead.source == .digi24)
        #expect(first.clusters[0].sources == [.digi24, .hotnews])
        #expect(timeline.summary == "3 zile · 5 articole")
    }

    @Test("Oldest-first toggle reverses days and in-day order without querying again")
    func oldestFirst() {
        let timeline = StoryTimelineBuilder.build(articles, query: "buget")
        let reordered = StoryTimelineBuilder.reordered(timeline, to: .oldestFirst)
        #expect(reordered.order == .oldestFirst)
        #expect(reordered.days.map(\.day.iso) == ["2026-12-18", "2026-12-19", "2026-12-20"])
        let leads = reordered.days.flatMap { $0.clusters.map(\.lead.publishedAt) }
        #expect(leads == leads.sorted())
    }

    @Test("Midnight in Bucharest, not UTC, splits days")
    func bucharestMidnight() {
        let late = Make.article("Cutremur în Vrancea", .digi24, at: Make.day(20, 23, 50))
        let early = Make.article("Replici după cutremurul din Vrancea", .protv, at: Make.day(21, 0, 20))
        let timeline = StoryTimelineBuilder.build([late, early], query: "cutremur")
        #expect(timeline.days.map(\.day.iso) == ["2026-12-21", "2026-12-20"])
    }

    @Test("Topic keywords come from the headline: names first, no filler")
    func keywords() {
        let keywords = StoryTopic.keywords(title: "VIDEO Nicușor Dan anunță reorganizarea transportului din București")
        #expect(keywords.prefix(3) == ["nicusor", "dan", "bucuresti"])
        #expect(keywords.contains("reorganizarea"))
        #expect(!keywords.contains("video"))
        #expect(keywords.count <= StoryTopic.maxKeywords)
        #expect(StoryTopic.matchExpression(["buget", "parlament"]) == "(\"buget\"* AND \"parlam\"*)")
        #expect(StoryTopic.matchExpression([]) == nil)
    }

    @Test("Bounded FTS5 query across all stored dates feeds the timeline")
    func storeTimeline() async throws {
        let store = try Make.store()
        let unrelated = Make.article("Meci de fotbal la Cluj", .digi24, at: Make.day(19, 20, 0))
        await store.indexMetadata(articles + [unrelated])
        let open = articles[3]
        let timeline = await store.timeline(for: open)
        let ids = Set(timeline.days.flatMap { $0.clusters.flatMap(\.articles) }.map(\.id))
        #expect(ids.contains(open.id))
        #expect(!ids.contains(unrelated.id))
        #expect(timeline.days.count >= 2)

        let searched = await store.timeline(search: "bugetul 2027", order: .oldestFirst)
        #expect(searched.days.first?.day.iso == "2026-12-18")
        #expect(await store.timelineArticles(text: "bugetul", limit: 2).count == 2)
    }
}

@Suite("Revista presei export")
struct PressReviewExporterTests {
    private let entries = [
        ExportEntry(article: Make.article("Șeful ANAF: „Controale la toți marii evazioniști”, spune el", .digi24, at: Make.day(21, 9, 5),
                                          summary: "Ancheta, extinsă; \"noi reguli\" din ianuarie.\nDetalii aici.", category: .economie),
                    author: "Ștefan Țăranu"),
        ExportEntry(article: Make.article("Elevii revin la școală după vacanță", .hotnews, at: Make.day(20, 18, 30), category: .educatie),
                    author: nil),
        ExportEntry(article: Make.article("=SUM(A1) încercare", .protv, at: Make.day(19, 7, 0), precision: .day), author: "Ion Pop"),
    ]

    @Test("CSV: UTF-8 BOM, header, RFC 4180 quoting, CRLF, diacritics intact, newest first")
    func csv() {
        let csv = PressReviewExporter.csv(entries)
        #expect(csv.hasPrefix("\u{FEFF}Data,Ora,Sursa,Autor,Categorie,Titlu,Rezumat,Link\r\n"))
        #expect(Array(Data(csv.utf8).prefix(3)) == [0xEF, 0xBB, 0xBF])
        let lines = csv.dropFirst().components(separatedBy: "\r\n")
        #expect(lines.count == 5) // header + 3 + trailing empty
        #expect(lines[1].hasPrefix("21.12.2026,09:05,Digi24,Ștefan Țăranu,Economie,"))
        #expect(lines[1].contains("\"Șeful ANAF: „Controale la toți marii evazioniști”, spune el\""))
        #expect(csv.contains(",\"Ancheta, extinsă; \"\"noi reguli\"\" din ianuarie. Detalii aici.\","))
        #expect(PressReviewExporter.csvField("rând 1\nrând 2") == "\"rând 1\nrând 2\"")
        #expect(lines[2].hasPrefix("20.12.2026,18:30,HotNews,,Educație,"))
        // Day-only precision leaves the time empty; a formula-like headline is neutralised.
        #expect(lines[3].hasPrefix("19.12.2026,,Știrile ProTV,Ion Pop,Actualitate,'=SUM(A1) încercare,"))
        #expect(PressReviewExporter.csvField("simplu") == "simplu")
        #expect(PressReviewExporter.csvField("a,b") == "\"a,b\"")
        #expect(PressReviewExporter.csvField("x;y", separator: ";") == "\"x;y\"")
    }

    @Test("HTML: self-contained, escaped, print rules, grouped or chronological")
    func html() {
        let now = Make.day(21, 12)
        let html = PressReviewExporter.html(entries, now: now)
        #expect(html.hasPrefix("<!DOCTYPE html>"))
        #expect(html.contains("<meta charset=\"utf-8\">"))
        #expect(html.contains("@media print"))
        #expect(html.contains("@page"))
        #expect(html.contains("<h1>Revista presei</h1>"))
        #expect(html.contains("Luni, 21 decembrie 2026 · 3 articole"))
        #expect(html.contains("&quot;noi reguli&quot;"))
        #expect(!html.contains("<script"))
        #expect(html.components(separatedBy: "<li class=\"entry\">").count == 4)
        let digi = html.range(of: "Șeful ANAF")!.lowerBound, hot = html.range(of: "Elevii revin")!.lowerBound
        #expect(digi < hot)
        let grouped = PressReviewExporter.html(entries, layout: .bySource, now: now)
        #expect(grouped.components(separatedBy: "<section class=\"source\">").count == 4)
        #expect(PressReviewExporter.escapeHTML("<a href=\"x\">'&'</a>") == "&lt;a href=&quot;x&quot;&gt;&#39;&amp;&#39;&lt;/a&gt;")
    }

    @Test("Markdown: title, count, links, byline and summaries")
    func markdown() {
        let markdown = PressReviewExporter.markdown(entries, now: Make.day(21, 12))
        #expect(markdown.hasPrefix("# Revista presei\n\n_Luni, 21 decembrie 2026 · 3 articole · exportat din \(Brand.name)_\n"))
        #expect(markdown.contains("## [Șeful ANAF: „Controale la toți marii evazioniști”, spune el]("))
        #expect(markdown.contains("**Digi24** · Ștefan Țăranu · 21.12.2026 09:05 · Economie"))
        #expect(markdown.contains("**Știrile ProTV** · Ion Pop · 19.12.2026 · Actualitate"))
        #expect(markdown.contains("> Ancheta, extinsă;"))
        let grouped = PressReviewExporter.markdown(entries, layout: .bySource, now: Make.day(21, 12))
        #expect(grouped.contains("## Digi24 (1)"))
        #expect(grouped.contains("### [Elevii revin la școală după vacanță]("))
    }

    @Test("File names and formats")
    func fileNames() {
        #expect(PressReviewExporter.fileName(.csv, now: Make.day(21, 12)) == "\(Brand.name)-Revista-Presei-2026-12-21.csv")
        #expect(PressReviewExporter.fileName(.html, now: Make.day(21, 12)) == "\(Brand.name)-Revista-Presei-2026-12-21.html")
        #expect(PressReviewExporter.fileName(.markdown, now: Make.day(21, 12)) == "\(Brand.name)-Revista-Presei-2026-12-21.md")
        #expect(PressReviewExporter.Format.csv.label == "CSV (Excel)")
        #expect(PressReviewExporter.data(.csv, entries: entries).prefix(3) == Data([0xEF, 0xBB, 0xBF]))
    }
}

@Suite("Pressroom statistics")
struct PressroomStatsTests {
    @Test("Speed score: wins, win rate and median minutes behind the first outlet")
    func speedScore() {
        let clusters: [[Article]] = [
            // Digi24 first by 10 and 30 minutes.
            [Make.article("A1", .digi24, at: Make.day(20, 9, 0)), Make.article("A2", .protv, at: Make.day(20, 9, 10)),
             Make.article("A3", .hotnews, at: Make.day(20, 9, 30))],
            // HotNews first, Digi24 20 minutes later.
            [Make.article("B1", .hotnews, at: Make.day(20, 12, 0)), Make.article("B2", .digi24, at: Make.day(20, 12, 20))],
            // Digi24 first again; ProTV's own earlier copy counts, not its later one.
            [Make.article("C1", .digi24, at: Make.day(20, 15, 0)), Make.article("C2", .protv, at: Make.day(20, 15, 4)),
             Make.article("C3", .protv, at: Make.day(20, 18, 0))],
            // Same minute: both credited.
            [Make.article("D1", .observator, at: Make.day(20, 17, 0)), Make.article("D2", .agerpres, at: Make.day(20, 17, 0))],
            // Unverified time: excluded entirely.
            [Make.article("E1", .kanald, at: Make.day(20, 8, 0), precision: .day), Make.article("E2", .digi24, at: Make.day(20, 8, 30))],
            // Single outlet: not a race.
            [Make.article("F1", .digi24, at: Make.day(20, 19, 0))],
        ]
        let (scores, compared) = PressroomStatsCalculator.speedScores(clusters: clusters)
        #expect(compared == 4)
        #expect(scores.first?.source == .digi24)
        let digi = scores.first { $0.source == .digi24 }!
        #expect(digi.stories == 3)
        #expect(digi.firsts == 2)
        #expect(abs(digi.winRate - 2.0 / 3.0) < 0.0001)
        #expect(digi.medianMinutesBehind == 20)
        let protv = scores.first { $0.source == .protv }!
        #expect(protv.firsts == 0)
        #expect(protv.medianMinutesBehind == 7)
        #expect(protv.averageMinutesBehind == 7)
        #expect(scores.first { $0.source == .observator }?.firsts == 1)
        #expect(scores.first { $0.source == .agerpres }?.firsts == 1)
        #expect(scores.first { $0.source == .kanald } == nil)
    }

    @Test("Categories list all 8 sidebar categories including Sănătate and Educație")
    func categories() {
        let rows = PressroomStatsCalculator.categories([.sanatate: 4, .educatie: 2, .politica: 9])
        #expect(rows.count == 8)
        #expect(rows.map(\.category).contains(.sanatate))
        #expect(rows.first { $0.category == .educatie }?.count == 2)
        #expect(rows.first { $0.category == .sport }?.count == 0)
        #expect(PressroomStatsCalculator.categories([.divers: 3]).last?.category == .divers)
    }

    @Test("Reporter leaderboard skips desks and initials, merges spelling variants")
    func reporters() {
        let rows: [(name: String, source: NewsSource?, count: Int)] = [
            ("Andreea Stefan", .digi24, 3), ("Andreea Ștefan", .digi24, 4), ("Redacția Digi24", .digi24, 50),
            ("M.I.", .digi24, 9), ("Agerpres", .agerpres, 40), ("Ion Pop și Ana Ene", .hotnews, 2), ("Ion Pop", .protv, 5),
        ]
        let top = PressroomStatsCalculator.reporters(rows)
        #expect(top.map(\.name) == ["Andreea Ștefan", "Ion Pop", "Ana Ene"])
        #expect(top[0].count == 7)
        #expect(top[1].count == 7)
        #expect(top[1].source == .protv)
        #expect(PressroomStatsCalculator.reporters(rows, limit: 1).count == 1)
    }

    @Test("Service: on-demand SQLite aggregates for a period")
    func service() async throws {
        let store = try Make.store()
        let now = Make.day(21, 12)
        let recent = [
            Make.article("Spitalele primesc fonduri pentru urgențe", .digi24, at: Make.day(20, 9, 0), author: "Andreea Ștefan", category: .sanatate),
            Make.article("Spitalele primesc fonduri noi pentru urgențe", .protv, at: Make.day(20, 9, 25), author: "Ion Pop", category: .sanatate),
            Make.article("Bacalaureatul se schimbă din 2027", .hotnews, at: Make.day(19, 10, 0), author: "Redacția HotNews", category: .educatie),
        ]
        let old = Make.article("Arhivă veche despre spitale", .digi24, at: Make.day(1, 9, 0), author: "Andreea Ștefan", category: .sanatate)
        await store.indexMetadata(recent + [old])
        let service = PressroomStatsService(store: store)

        let week = await service.compute(period: .last7Days, now: now)
        #expect(week.articleCount == 3)
        #expect(week.categories.first { $0.category == .sanatate }?.count == 2)
        #expect(week.categories.first { $0.category == .educatie }?.count == 1)
        #expect(week.reporters.map(\.name).contains("Andreea Ștefan"))
        #expect(!week.reporters.map(\.name).contains { $0.contains("Redacția") })
        #expect(week.storiesCompared == 1)
        #expect(week.speed.first?.source == .digi24)
        #expect(week.speed.first { $0.source == .protv }?.medianMinutesBehind == 25)

        let all = await service.compute(period: .allTime, now: now)
        #expect(all.articleCount == 4)
        #expect(all.reporters.first { $0.name == "Andreea Ștefan" }?.count == 2)
        #expect(PressroomStats.Period.last30Days.label == "Ultimele 30 de zile")
    }
}
