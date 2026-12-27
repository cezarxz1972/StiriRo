import Foundation
import Testing
@testable import StiriCore

/// Stories an outlet's files leave in doubt are dated by their own page (`DateArchiveService.confirm`).
@Suite("Days: stories dated by their own page")
struct DayDatesTests {
    static let day = CalendarDay.literal(2023, 12, 5)

    static func address(_ id: Int) -> String { "https://observatornews.ro/social/o-stire-din-arhiva-\(id).html" }

    /// Eight stories of the day, two hours apart, and the given others.
    static func file(_ others: [(Int, String)]) -> String {
        let own = (0..<8).map { (542_000 + $0 * 10, String(format: "2023-12-05T%02d:00:00+02:00", 8 + $0 * 2)) }
        return ArchiveFixtures.urlset((own + others).map { (address($0.0), $0.1) })
    }

    /// Observator with one file; `pages` maps a story's number to its page (nil = "404", "" = busy).
    static func site(_ file: String, pages: [Int: String] = [:]) -> RouteStub {
        RouteStub { url in
            if url == DateArchiveProvider.observatorIndex.absoluteString {
                return (200, Data("<sitemapindex><sitemap><loc>https://observatornews.ro/o_cache/sitemap/sitemap_articole_1.xml</loc></sitemap></sitemapindex>".utf8))
            }
            if url.hasSuffix("sitemap_articole_1.xml") { return (200, Data(file.utf8)) }
            guard let id = URL(string: url).flatMap(DateArchiveProvider.articleID), let published = pages[id] else { return nil }
            return published.isEmpty ? (500, Data()) : (200, Data(ArchiveFixtures.page(published).utf8))
        }
    }

    static func numbers(_ articles: [Article]) -> Set<Int> { Set(articles.compactMap { DateArchiveProvider.articleID($0.url) }) }
    static let own = Set((0..<8).map { 542_000 + $0 * 10 })

    @Test("A number among the day's is not a date: only the stories whose page says so belong to it")
    func pagesDecide() async throws {
        let stub = Self.site(Self.file([(542_015, "2023-12-08T10:00:00+02:00"), (542_025, "2023-12-07T12:00:00+02:00"), (542_035, "2024-01-01T12:00:00+02:00"),
                                        (530_000, "2023-12-05T11:00:00+02:00"), (529_000, "2023-12-05T12:00:00+02:00")]),
                             pages: [542_015: "2023-12-05T10:30:00+02:00", 542_025: "2023-12-07T11:59:00+02:00",
                                     530_000: "2023-12-02T09:00:00+02:00", 529_000: "2023-12-05T12:00:00+02:00"])
        let store = try ArticleStore(fileURL: TestFolder.root.appending(path: "zile-\(UUID().uuidString).sqlite"))
        // An earlier version had put two of them, and one the file no longer names, under this day.
        let estimated = [542_025, 542_035, 542_045].map { id in
            ArticleListingParser.article(url: URL(string: Self.address(id))!, title: "O știre din arhivă", summary: "", imageURL: nil,
                                         published: Self.day.start.addingTimeInterval(40_000), author: nil, source: .observator, precision: .day)
        }
        await store.indexMetadata(estimated)
        let log = UpdateLog()
        let service = DateArchiveService(client: stub, perSourceTimeout: .seconds(60), store: store)
        let result = await service.articles(on: Self.day, sources: [.observator], now: ArchiveFixtures.now) { await log.add($0) }
        // Written ahead (529000) and edited later (542015): both appeared that day.
        #expect(Self.numbers(result.articles) == Self.own.union([542_015, 529_000]))
        #expect(result.statuses[.observator] == .found(10))
        #expect(result.dropped == Set([542_025, 542_035, 542_045, 530_000].map { ArticleListingParser.article(url: URL(string: Self.address($0))!, title: "", summary: "", imageURL: nil, published: .now, author: nil, source: .observator).id }))
        // The certain ones do not wait for the pages.
        #expect(await log.updates.first.map { Self.numbers($0.articles) } == Self.own)
        #expect(await log.updates.contains { $0.note == "data exactă a 6 știri" })
        // What a page said is kept: the others are filed under their own day, or under none.
        #expect(Self.numbers(await store.articles(on: Self.day, source: .observator)) == Self.own.union([542_015, 529_000]))
        #expect(Self.numbers(await store.articles(on: .literal(2023, 12, 7), source: .observator)) == [542_025])
        // The whole day comes from the index now, and "Reîncearcă" opens only what had no page.
        let before = stub.requestCount
        #expect(await service.articles(on: Self.day, sources: [.observator], now: ArchiveFixtures.now).articles.count == 10)
        #expect(stub.requestCount == before)
        #expect(await service.articles(on: Self.day, sources: [.observator], isFresh: true, now: ArchiveFixtures.now).articles.count == 10)
        #expect(stub.requestCount == before + 1)
    }

    @Test("A page that does not answer leaves its story out and the day unfinished")
    func unanswered() async throws {
        let stub = Self.site(Self.file([(542_015, "2023-12-08T10:00:00+02:00")]), pages: [542_015: ""])
        let store = try ArticleStore(fileURL: TestFolder.root.appending(path: "zile-\(UUID().uuidString).sqlite"))
        let service = DateArchiveService(client: stub, perSourceTimeout: .seconds(60), store: store)
        let result = await service.articles(on: Self.day, sources: [.observator], now: ArchiveFixtures.now)
        #expect(Self.numbers(result.articles) == Self.own)
        #expect(result.statuses[.observator] == .partial(8))
        #expect(await store.archivedDay(Self.day, source: .observator) == nil)
    }

    @Test("Edited in the morning, after higher numbers had appeared: maybe from the evening before")
    func eveningBefore() async throws {
        let entries = SitemapParser.entries(Data(Self.file([(541_990, "2023-12-05T10:46:00+02:00"), (541_995, "2023-12-05T15:50:00+02:00")]).utf8))
        let listed = DateArchiveProvider.listedDay(from: entries, day: Self.day, source: .observator)
        #expect(Self.numbers(listed.sure) == Self.own)
        #expect(Self.numbers(listed.doubtful) == [541_990, 541_995])
        // An edit in the afternoon of a story numbered among the afternoon's says nothing of the kind.
        let later = SitemapParser.entries(Data(Self.file([(542_045, "2023-12-05T21:50:00+02:00")]).utf8))
        #expect(DateArchiveProvider.listedDay(from: later, day: Self.day, source: .observator).doubtful.isEmpty)
        let night = SitemapParser.entries(Data(Self.file([(541_990, "2023-12-05T00:28:00+02:00")]).utf8))
        #expect(Self.numbers(DateArchiveProvider.listedDay(from: night, day: Self.day, source: .observator).doubtful) == [541_990])
    }

    @Test("Digi24: parts of programmes lead nowhere, and never stand in a day or among old headlines")
    func digi24Shows() async throws {
        let show = URL(string: "https://www.digi24.ro/emisiuni/pasaport-diplomatic/pasaport-diplomatic-cu-invitati-122960")!
        let story = URL(string: "https://www.digi24.ro/stiri/actualitate/un-pasaport-diplomatic-pierdut-122970")!
        let articles = [show, story].map {
            ArticleListingParser.article(url: $0, title: "Pașaport diplomatic", summary: "", imageURL: nil, published: Self.day.start.addingTimeInterval(3600), author: nil, source: .digi24)
        }
        #expect(DateArchiveProvider.filter(articles, to: Self.day).map(\.url) == [story])
        #expect(!TitleArchive.isStory(show, source: .digi24) && TitleArchive.isStory(story, source: .digi24))
        let archive = try TitleArchive(fileURL: TestFolder.root.appending(path: "titluri-\(UUID().uuidString).sqlite"), client: RouteStub { _ in nil })
        await archive.add([show, story].map { .init(url: $0, title: "Pașaport diplomatic", published: Self.day.start, precision: .day) }, source: .digi24)
        #expect(await archive.search(SearchQuery(text: "pasaport diplomatic")).map(\.url) == [story])
        // Another outlet's section of that name is its own matter.
        #expect(!DateArchiveProvider.isDigi24Show(URL(string: "https://stirileprotv.ro/emisiuni/romania-te-iubesc/x.html")!))
    }
}
