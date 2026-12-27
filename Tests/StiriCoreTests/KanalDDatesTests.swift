import Foundation
@testable import StiriCore
import Testing

/// Addresses and times from Kanal D's own files of 2019, 2021 and 2022, checked against the pages.
@Suite("Kanal D: the day of an edit is not the day of a story")
struct KanalDDatesTests {
    private static let file = URL(string: "https://cdn.knd.ro/media/sitemaps/kanald.ro/sitemap_2022.xml.gz")!

    private static func xml(_ rows: [(id: Int, edited: String)]) -> Data {
        Data(ArchiveFixtures.urlset(rows.map { ("https://www.kanald.ro/o-stire-cu-un-titlu-potrivit-\($0.id)", $0.edited) }).utf8)
    }

    private static func dates(_ entries: [SitemapEntry]) -> [Int: Date] {
        Dictionary(uniqueKeysWithValues: entries.compactMap { entry in entry.date.flatMap { date in DateArchiveProvider.articleID(entry.url).map { ($0, date) } } })
    }

    @Test("Stories numbered before older ones lose the date, the others keep theirs")
    func settled() throws {
        let rows = [
            // 1 January: five of the day, and one of 2014 that was edited then.
            (20_192_020, "2022-01-01T08:10+02:00"), (20_192_024, "2022-01-01T10:00+02:00"), (20_192_031, "2022-01-01T12:30+02:00"),
            (20_192_035, "2022-01-01T15:00+02:00"), (20_192_040, "2022-01-01T21:15+02:00"), (17_004_511, "2022-01-01T11:00+02:00"),
            // 24 February: two of the day, one edited in the evening, one edited in November.
            (20_201_100, "2022-02-24T09:00+02:00"), (20_201_104, "2022-02-24T19:40+02:00"), (20_201_108, "2022-11-24T01:20+02:00"),
            (20_201_110, "2022-02-24T11:00+02:00"),
            // Written on 6 May, published on 1 June.
            (20_215_000, "2022-06-01T11:20+03:00"), (20_215_004, "2022-05-06T13:50+03:00"),
            // A story of 2018 edited in August.
            (18_500_000, "2022-08-29T02:30+03:00"),
        ]
        let entries = SitemapParser.entries(Self.xml(rows), of: Self.file)
        #expect(entries.count == rows.count)
        let dates = Self.dates(entries)
        #expect(Set(dates.keys) == [20_192_020, 20_192_024, 20_192_031, 20_192_035, 20_192_040, 20_201_100, 20_201_104, 20_201_110, 20_215_004])
        #expect(dates[20_201_110] == RomanianDateParser.date(from: "2022-02-24T11:00+02:00"))
        // Another outlet's file is read as it is.
        #expect(Self.dates(SitemapParser.entries(Self.xml(rows), of: URL(string: "https://www.digi24.ro/sitemaps/sitemap-articles-2022-02.xml")!)).count == rows.count)
        // Search asks such a story's page before it says a year; Ediție shows it on the day its number belongs to, without a time.
        let volume = SitemapVolume(urls: [Self.file], first: .literal(2022, 1, 1), last: .literal(2022, 12, 31))
        let found = SitemapMatcher.articles(from: entries, volume: volume, source: .kanald)
        #expect(found.filter { !$0.hasVerifiedDate }.count == 4)
    }

    @Test("Ediție: a story edited later stays on its day, and the edit day does not get it")
    func edition() throws {
        let february = (0..<8).map { (20_201_100 + $0 * 3, String(format: "2022-02-24T%02d:00+02:00", 9 + $0)) }
        let november = (0..<8).map { (20_290_000 + $0 * 3, String(format: "2022-11-24T%02d:00+02:00", 9 + $0)) }
        let entries = SitemapParser.entries(Self.xml(february + november + [(20_201_107, "2022-11-24T01:20+02:00")]), of: Self.file)
        let day = DateArchiveProvider.listedDay(from: entries, day: .literal(2022, 2, 24), source: .kanald)
        #expect(day.sure.count == 8)
        // Its own page says whether it is of that day.
        #expect(day.doubtful.map { $0.id.hasSuffix("20201107") } == [true])
        #expect(day.doubtful.first?.effectiveDatePrecision == .day)
        let edited = DateArchiveProvider.listedDay(from: entries, day: .literal(2022, 11, 24), source: .kanald)
        #expect(edited.sure.count == 8 && edited.doubtful.isEmpty)
    }

    @Test("What was stored before is not believed any more, and is read again once")
    func stored() async throws {
        let folder = TestFolder.root.appending(path: "kanald-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "stiri.sqlite")
        let day = CalendarDay.literal(2022, 8, 29).start.addingTimeInterval(9000)
        func story(_ id: Int, _ precision: DatePrecision, _ source: NewsSource = .kanald) -> Article {
            let url = URL(string: source == .kanald ? "https://www.kanald.ro/o-reteta-veche-de-prajitura-\(id)" : "https://www.digi24.ro/stiri/o-reteta-veche-de-prajitura-\(id)")!
            return ArticleListingParser.article(url: url, title: "O rețetă veche de prăjitură", summary: "", imageURL: nil, published: day, author: nil, source: source, precision: precision)
        }
        let stories = [story(18_500_000, .day), story(20_250_000, .second), story(2_063_479, .day, .digi24)]
        do { await (try ArticleStore(fileURL: file)).indexMetadata(stories) }
        do { try SQLiteDatabase(path: file.path(percentEncoded: false)).execute("PRAGMA user_version = 12") }
        let store = try ArticleStore(fileURL: file)
        var precisions: [DatePrecision?] = []
        for story in stories { precisions.append(await store.storedDate(id: story.id)?.precision) }
        #expect(precisions == [.unknown, .second, .day])
        #expect(await store.searchIndex(SearchQuery(text: "prajitura"), limit: 10).count == 3)
    }
}
