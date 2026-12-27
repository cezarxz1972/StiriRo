import Foundation
import Testing
@testable import StiriCore

@Suite("Audit fixes: dates, Latest dedupe, memory cache ledger")
struct AuditFixesTests {
    // MARK: Romanian dates

    @Test("Impossible calendar days are rejected instead of rolling into the next month", arguments: [
        "31.02.2023", "30 februarie 2024", "31 aprilie 2025", "29.02.2023", "31/11/2024", "2023-02-30T10:00:00+02:00",
    ])
    func impossibleDays(text: String) {
        #expect(RomanianDateParser.parse(text) == nil, "\(text)")
    }

    @Test("Real edge days still parse", arguments: [
        ("29.02.2024 10:22", 2024, 2, 29), ("31 decembrie 2025, 23:59", 2025, 12, 31), ("1 ian 2026", 2026, 1, 1),
    ])
    func edgeDays(text: String, year: Int, month: Int, day: Int) throws {
        let date = try #require(RomanianDateParser.date(from: text))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = RomanianDateParser.timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        #expect(parts.year == year && parts.month == month && parts.day == day)
    }

    @Test("Out-of-range seconds are rejected")
    func badSeconds() {
        #expect(RomanianDateParser.parse("14.05.2023 10:22:75") == nil)
        #expect(RomanianDateParser.parse("14.05.2023 10:22:59")?.precision == .second)
    }

    @Test("Source-code calendar literals never trap")
    func calendarLiteral() {
        #expect(CalendarDay.literal(2026, 12, 11) == CalendarDay(year: 2026, month: 12, day: 11))
        #expect(CalendarDay.literal(2023, 2, 31) == CalendarDay(year: 2023, month: 2, day: 1))
        #expect(DateArchiveProvider.agerpresAnchors.last?.day.iso == "2026-12-11")
    }

    @Test("Date queries: blank, partial and impossible input is not a day", arguments: [
        "", "   ", "\n", "5 dec", "dec 2023", "31 februarie 2023", "0 dec 2023", "5 dec 23",
    ])
    func dateQueryEdges(text: String) {
        #expect(DateQueryParser.parse(text) == nil, "\(text)")
    }

    // MARK: Latest wire

    private func wire(_ title: String, _ source: NewsSource, url: String, at date: Date,
                      precision: RomanianDateParser.Precision = .second, author: String? = nil) throws -> WireCandidate {
        let link = try #require(URL(string: url))
        let article = Article(id: URLCanonicalizer.canonical(link), source: source, title: title, summary: "", url: link,
                              imageURL: nil, publishedAt: date, category: .actualitate, rawCategory: nil, isNoise: false, author: author)
        return WireCandidate(article: article, precision: precision)
    }

    @Test("ProTV: the same story under two section paths is one Latest row")
    func protvSectionPaths() throws {
        let now = Fixture.captureDate
        let rss = try wire("Cod galben", .protv,
                           url: "https://stirileprotv.ro/stiri/actualitate/cod-galben-de-viscol-in-mai-multe-judete.html",
                           at: now.addingTimeInterval(-300), precision: .second)
        let listing = try wire("Cod galben", .protv,
                               url: "https://stirileprotv.ro/stiri/social/cod-galben-de-viscol-in-mai-multe-judete.html?utm_source=x",
                               at: now.addingTimeInterval(-300), precision: .minute, author: "Ana Pop")
        let items = LatestWire.merge([rss, listing], firstSeen: [:], previousIDs: [], now: now)
        #expect(items.count == 1)
        #expect(items.first?.precision == .second)
        #expect(items.first?.article.author == "Ana Pop")
    }

    @Test("Short, generic slugs are not merged across different articles")
    func shortSlugsStaySeparate() throws {
        let now = Fixture.captureDate
        let a = try wire("Live", .digi24, url: "https://www.digi24.ro/stiri/externe/live", at: now)
        let b = try wire("Live", .digi24, url: "https://www.digi24.ro/stiri/sport/live", at: now)
        let c = try wire("X", .hotnews, url: "https://hotnews.ro/cod-galben-de-viscol-in-mai-multe-judete", at: now)
        let d = try wire("X", .protv, url: "https://stirileprotv.ro/stiri/cod-galben-de-viscol-in-mai-multe-judete.html", at: now)
        #expect(LatestWire.merge([a, b, c, d], firstSeen: [:], previousIDs: [], now: now).count == 4,
                "same slug on different outlets or short slugs stay separate")
    }

    @Test("Tracking parameters, fragments, www and trailing slashes never duplicate a row; future times clamp to now")
    func canonicalDedupe() throws {
        let now = Fixture.captureDate
        let items = LatestWire.merge([
            try wire("A", .hotnews, url: "https://hotnews.ro/a-2430487", at: now.addingTimeInterval(-60)),
            try wire("A", .hotnews, url: "https://www.hotnews.ro/a-2430487/?utm_campaign=x#comments", at: now.addingTimeInterval(3600)),
        ], firstSeen: [:], previousIDs: [], now: now)
        #expect(items.count == 1)
        #expect(items.allSatisfy { $0.timestamp <= now })
    }

    // MARK: Memory cache ledger

    @Test("LRU ledger evicts oldest by count and by bytes, and touch keeps an image alive")
    func costLRU() {
        var lru = CostLRU(totalCostLimit: 100, countLimit: 3)
        #expect(lru.insert("a", cost: 10).isEmpty)
        #expect(lru.insert("b", cost: 10).isEmpty)
        #expect(lru.insert("c", cost: 10).isEmpty)
        lru.touch("a")
        #expect(lru.insert("d", cost: 10) == ["b"], "count limit evicts the least recently used")
        #expect(lru.insert("e", cost: 80) == ["c"], "byte limit evicts the oldest until it fits")
        #expect(lru.totalCost == 100)
        #expect(lru.order == ["a", "d", "e"])
        #expect(lru.insert("f", cost: 15) == ["a", "d"], "over 100 bytes: two oldest go")
        #expect(lru.totalCost == 95)
        // Replacing a key updates its cost instead of double counting.
        #expect(lru.insert("f", cost: 5).isEmpty)
        #expect(lru.totalCost == 85)
        // A single entry larger than the budget is kept alone (no thrash, no empty cache).
        #expect(lru.insert("huge", cost: 500) == ["e", "f"])
        #expect(lru.count == 1 && lru.contains("huge"))
        lru.removeAll()
        #expect(lru.count == 0 && lru.totalCost == 0)
    }
}
