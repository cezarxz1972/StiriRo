import Foundation
import Synchronization
import Testing
@testable import StiriCore

/// Work nobody waits for leaves room for the archive the person reads, and nothing found is lost.
@Suite("Room for the reader")
struct ReadingRoomTests {
    private static let day = CalendarDay.literal(2024, 5, 14)

    private static func article(_ address: String, title: String = "Un titlu destul de lung pentru un test", author: String? = nil,
                                source: NewsSource = .protv, at date: Date = day.start.addingTimeInterval(36_000)) -> Article {
        let url = URL(string: address)!
        return Article(id: URLCanonicalizer.canonical(url), source: source, title: title, summary: "", url: url, imageURL: nil, publishedAt: date,
                       category: .actualitate, rawCategory: nil, isNoise: false, author: author)
    }

    private static func signed() -> RouteStub { RouteStub { _ in (200, AuthorPipelineTests.page(author: "Reporter Ionescu")) } }

    // MARK: Bylines

    @Test("Bylines read ahead leave most of ProTV's pages to a search, those on screen come first; the rest waits, other sites go on")
    func bylines() async throws {
        let gate = await ArchivePaceTests.gate(), site = Self.signed()
        let service = AuthorEnrichmentService(client: site, store: nil, maxConcurrent: 1, gate: gate)
        let protv = (0..<60).map { AuthorPipelineTests.proTV($0) }
        let digi = (0..<5).map { Self.article("https://www.digi24.ro/stiri/actualitate/o-stire-destul-de-lunga-\($0)-2633\($0)", source: .digi24) }
        await service.enqueue(protv + digi, priority: .background)
        await service.drain { _ in }
        // Ten of the fifteen pages are left for a search.
        #expect(site.requests(containing: "stirileprotv.ro").count == 5)
        #expect(site.requests(containing: "digi24.ro").count == 5)
        #expect(await service.pendingIDs == protv.dropFirst(5).map(\.id))
        #expect(await gate.protv.wait(as: .search) == 0)
        // It says when to go on instead of asking again and again: once the minute is over.
        let next = try #require(await service.nextStart())
        #expect((55...62).contains(next.timeIntervalSinceNow))
        await service.drain { _ in }
        #expect(site.requestCount == 10)

        await service.enqueue(Array(protv.suffix(12)), priority: .visible)
        await service.drain { _ in }
        // What is on screen takes nearly all of those, and leaves one.
        #expect(site.requests(containing: "stirileprotv.ro").suffix(9) == protv.suffix(12).prefix(9).map(\.url.absoluteString)[...])
        #expect(site.requestCount == 19)
        #expect(await gate.protv.balance() == 1)
    }

    @Test("Stories of a site that rests stay queued, and nothing is asked for until the pause ends")
    func blocked() async throws {
        let gate = await ArchivePaceTests.gate(), site = Self.signed()
        let service = AuthorEnrichmentService(client: site, store: nil, gate: gate)
        let stories = (0..<3).map { AuthorPipelineTests.proTV($0) }
        await gate.recordRefusal(stories[0].url)
        await service.enqueue(stories, priority: .visible)
        await service.drain { _ in }
        #expect(site.requestCount == 0)
        let next = try #require(await service.nextStart())
        #expect((60...95).contains(next.timeIntervalSinceNow))
        await gate.networkChanged()
        await service.drain { _ in }
        #expect(site.requestCount == 3)
        #expect(await !service.hasPendingWork)
    }

    @Test("A site that asks for its browser check is left alone")
    func checked() async {
        let gate = SiteGate(), site = Self.signed()
        let service = AuthorEnrichmentService(client: site, store: nil, gate: gate)
        let story = Self.article("https://www.digi24.ro/stiri/actualitate/o-stire-destul-de-lunga-26331", source: .digi24)
        await gate.recordBrowserCheck(story.url)
        await service.enqueue([story], priority: .visible)
        await service.drain { _ in }
        #expect(site.requestCount == 0)
        #expect(await service.nextStart() == nil)
        await gate.recordAnswer(story.url)
        await service.drain { _ in }
        #expect(site.requestCount == 1)
    }

    // MARK: Rows and pictures

    @Test("Rows a site has no room for are postponed, not given up")
    func postponed() async {
        let gate = await ArchivePaceTests.gate(), site = Self.signed()
        for _ in 0..<14 { await gate.protv.pay() }
        let hydrator = ArticleHydrator(client: site, pacer: PacedFetcher(client: site, gate: gate))
        let protv = Self.article("https://stirileprotv.ro/stiri/actualitate/o-stire-destul-de-lunga-pentru-test.html")
        let digi = Self.article("https://www.digi24.ro/stiri/actualitate/o-stire-destul-de-lunga-26334", source: .digi24)
        let unread = await hydrator.hydrate([protv, digi], relevance: nil) { _ in }
        #expect(unread == { var pages = UnreadPages(); pages.postponed = [protv.id]; return pages }())
        #expect(site.requestCount == 1)
        // Asked again later, it is read (a page that failed is not).
        await gate.networkChanged()
        #expect(await hydrator.hydrate([protv], relevance: nil) { _ in }.all.isEmpty)
    }

    @MainActor @Test("Postponed rows are read one by one, in order, and a pause keeps the one being read")
    func later() async {
        let rows = (0..<4).map { AuthorPipelineTests.proTV($0) }
        let pages = PostponedPages(), read = Mutex<[String]>([]), isSlow = Mutex(true)
        pages.add(rows)
        pages.add([rows[1]])
        #expect(pages.count == 4)
        func eventually(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
            return condition()
        }
        let page: @MainActor (Article) async -> Void = { article in
            read.withLock { $0.append(article.id) }
            if article.id == rows[1].id, isSlow.withLock({ $0 }) { try? await Task.sleep(for: .seconds(20)) }
        }
        pages.start(read: page)
        #expect(await eventually { read.withLock { $0.count } == 2 })
        pages.pause()
        #expect(pages.count == 3)
        isSlow.withLock { $0 = false }
        pages.start(read: page)
        #expect(await eventually { pages.count == 0 })
        #expect(read.withLock { $0 } == [0, 1, 1, 2, 3].map { rows[$0].id })
    }

    @Test("A missing picture is not worth the last pages of the stories on screen")
    func pictures() async {
        let site = RouteStub { _ in (200, Data(#"<html><head><meta property="og:image" content="https://img.stirileprotv.ro/foto.jpg"></head></html>"#.utf8)) }
        let page = AuthorPipelineTests.proTV(1).url
        let gate = await ArchivePaceTests.gate()
        for _ in 0..<14 { await gate.protv.pay() }
        let full = ArticleImageResolver(client: site, gate: gate)
        #expect(await full.imageURL(forArticle: page) == nil)
        #expect(site.requestCount == 0)
        #expect(await ArticleImageResolver(client: site, gate: SiteGate()).imageURL(forArticle: page)?.lastPathComponent == "foto.jpg")
    }

    // MARK: What is known stays known

    @Test("A bare listing copy never replaces the headline, summary, picture and video already read")
    func barerCopy() async throws {
        let store = try ArticleStore(fileURL: TestFolder.root.appending(path: "bare-\(UUID().uuidString).sqlite"))
        let address = "https://stirileprotv.ro/stiri/actualitate/presedintele-a-semnat-decretul-privind-bugetul.html"
        var whole = Self.article(address, title: "Președintele a semnat decretul privind bugetul", author: "Paula Herlo", at: .now.addingTimeInterval(-7200))
        whole = Article(id: whole.id, source: .protv, title: whole.title, summary: "Decretul a fost publicat.", url: whole.url,
                        imageURL: URL(string: "https://img.stirileprotv.ro/decret.jpg"), publishedAt: whole.publishedAt, category: .politica,
                        rawCategory: "Politică", isNoise: false, author: whole.author, hasVideo: true, videoDuration: 95)
        await store.upsert([whole])
        let bare = ArticleListingParser.article(url: whole.url, title: SitemapParser.title(fromSlug: whole.url), summary: "", imageURL: nil, published: whole.publishedAt,
                                                author: nil, source: .protv, precision: .day)
        let settled = try #require(await store.settlingDates([bare]).first)
        #expect(settled.title == whole.title && settled.summary == whole.summary && settled.imageURL == whole.imageURL)
        #expect(settled.hasVideo == true && settled.videoDuration == 95 && settled.publishedAt == whole.publishedAt)
        // A real new headline is news, and a card that says "no video" is believed.
        var renamed = Self.article(address, title: "Președintele a retrimis bugetul în Parlament", at: whole.publishedAt)
        renamed.hasVideo = false
        let updated = try #require(await store.settlingDates([renamed]).first)
        #expect(updated.title == renamed.title && updated.imageURL == whole.imageURL && updated.hasVideo == false)
    }

    // MARK: Dates of the first year

    @Test("In 2008 the site printed one o'clock for a day, and 1 January 2000 for no date", arguments: [
        ("2008-09-02T01:00:00+03:00", CalendarDay.literal(2008, 9, 2), DatePrecision.day), ("2008-11-20T00:00:00+02:00", .literal(2008, 11, 20), .day),
        ("2008-07-28T01:00:00+03:00", .literal(2008, 7, 28), .day), ("2011-03-04T01:00:00+02:00", .literal(2011, 3, 4), .second),
        ("2000-01-01T00:00:00+02:00", nil, .unknown), ("2007-01-01T01:00:00+02:00", nil, .unknown),
    ] as [(String, CalendarDay?, DatePrecision)])
    func firstYear(_ stamp: String, _ day: CalendarDay?, _ precision: DatePrecision) throws {
        let card = """
        <article class="article-card category-card "><a href="https://stirileprotv.ro/stiri/actualitate/o-stire-veche-din-vara-aceea.html">\
        <div class="text-wrapper"><h2>O știre veche din vara aceea</h2><time datetime="\(stamp)" class="article-date">x</time></div></a></article>
        """
        let story = try #require(ProTVCards.articles(html: card).first)
        #expect(story.hasVerifiedDate == (day != nil))
        #expect(story.effectiveDatePrecision == precision)
        if let day { #expect(CalendarDay(containing: story.publishedAt) == day) }
        let page = "<html><head><meta property=\"article:published_time\" content=\"\(stamp)\"></head><body><p>Text.</p></body></html>"
        let read = ArticleHydrator.apply(PageMetadataParser.parse(html: page, url: story.url), to: story.withVerifiedDate(.now, precision: .unknown))
        #expect(read.hasVerifiedDate == (day != nil))
    }

    // MARK: Days

    @Test("A day with one of its files missing is not taken for whole")
    func missingFile() async throws {
        let now = CalendarDay.literal(2026, 12, 27).start.addingTimeInterval(36_000), day = CalendarDay.literal(2026, 12, 1)
        let map = Data(ArchiveFixtures.urlset([("https://www.kanald.ro/o-stire-destul-de-lunga-20552473", "2026-12-01T10:00:00+02:00")]).utf8)
        let isDown = Mutex(true)
        let site = RouteStub { $0.contains("kanald.ro") && !($0.contains("sitemap_sport") && isDown.withLock { $0 }) ? (200, map) : nil }
        let store = try ArticleStore(fileURL: TestFolder.root.appending(path: "days-\(UUID().uuidString).sqlite"))
        let result = await DateArchiveService(client: site, store: store).articles(on: day, sources: [.kanald], now: now)
        #expect(result.statuses[.kanald] == .partial(1))
        #expect(await store.archivedDay(day, source: .kanald, now: now) == nil)
        isDown.withLock { $0 = false }
        #expect(await DateArchiveService(client: site, store: store).articles(on: day, sources: [.kanald], now: now).statuses[.kanald] == .found(1))
        #expect(await store.archivedDay(day, source: .kanald, now: now)?.count == 1)
    }

    @Test("Two copies of the app: the second waits for the database instead of going without")
    func busyDatabase() throws {
        let file = TestFolder.root.appending(path: "busy-\(UUID().uuidString).sqlite").path(percentEncoded: false)
        let isHeld = DispatchSemaphore(value: 0)
        // A thread of its own: on a busy test machine a task may wait longer for its turn than the database waits.
        Thread.detachNewThread {
            let first = try? SQLiteDatabase(path: file)
            try? first?.execute("CREATE TABLE t (x INTEGER)")
            try? first?.execute("BEGIN EXCLUSIVE")
            isHeld.signal()
            Thread.sleep(forTimeInterval: 0.3)
            try? first?.execute("COMMIT")
        }
        isHeld.wait()
        let second = try SQLiteDatabase(path: file)
        try second.execute("INSERT INTO t VALUES (1)")
        #expect(try second.query("SELECT count(*) FROM t") { $0.double(0) } == [1])
    }
}

/// Old days read like today's: nothing is dropped, renamed or dated wrong because it is old.
@Suite("Old days in the newsroom tools")
struct OldDaysInToolsTests {
    private static let day = CalendarDay.literal(2010, 5, 14)

    private static func article(_ number: Int, on day: CalendarDay, hour: Double = 12, precision: DatePrecision = .second,
                                title: String? = nil) -> Article {
        let url = URL(string: "https://stirileprotv.ro/stiri/actualitate/scrisoarea-de-la-minister-\(number).html")!
        return Article(id: URLCanonicalizer.canonical(url), source: .protv, title: title ?? "Scrisoarea trimisă de minister, episodul \(number)",
                       summary: "", url: url, imageURL: nil, publishedAt: day.start.addingTimeInterval(hour * 3600),
                       category: .actualitate, rawCategory: nil, isNoise: false, datePrecision: precision)
    }

    @Test("A story that has only its day is in both halves of a briefing, one with an hour in its own")
    func halves() {
        let dayOnly = Self.article(1, on: Self.day, precision: .day, title: "Ploi abundente în Moldova și în Bucovina")
        let late = Self.article(2, on: Self.day, hour: 19.5, title: "Guvernul taie salariile bugetarilor cu un sfert")
        for (period, ids) in [(BriefingPeriod.morning, [dayOnly.id]), (.evening, [dayOnly.id, late.id]), (.allDay, [dayOnly.id, late.id])] {
            #expect([dayOnly, late].filter { period.covers($0, on: Self.day) }.map(\.id) == ids)
            let briefing = DailyBriefingBuilder().build(stories: [dayOnly, late].map(RankedStory.init(article:)), targetDate: Self.day.start,
                                                        period: period, now: CalendarDay.literal(2026, 12, 27).start)
            #expect(briefing.storyCount == ids.count)
        }
        #expect(!BriefingPeriod.allDay.covers(dayOnly, on: Self.day.adding(days: 1)))
    }

    @Test("The timeline of a story from 2010 is about 2010, and the oldest first really are the oldest")
    func timeline() async throws {
        let store = try ArticleStore(fileURL: TestFolder.root.appending(path: "timeline-\(UUID().uuidString).sqlite"))
        let old = (0..<6).map { Self.article($0, on: Self.day.adding(days: $0)) }
        let recent = (0..<40).map { Self.article(100 + $0, on: CalendarDay.literal(2026, 11, 1).adding(days: $0 % 28)) }
        await store.indexMetadata(old + recent)

        let around = await store.timeline(for: old[2], order: .oldestFirst, limit: 6)
        #expect(Set(around.days.flatMap(\.clusters).flatMap(\.articles).map(\.id)) == Set(old.map(\.id)))
        #expect(around.isTruncated)
        #expect(StoryTimelineBuilder.reordered(around, to: .newestFirst).isTruncated)

        let oldest = await store.timeline(search: "scrisoarea minister", order: .oldestFirst, limit: 6)
        #expect(oldest.days.first?.day == Self.day)
        #expect(oldest.days.count == 6)
        let newest = await store.timeline(search: "scrisoarea minister", order: .newestFirst, limit: 6)
        #expect(newest.days.allSatisfy { $0.day >= CalendarDay.literal(2026, 11, 1) })
        #expect(await !store.timeline(search: "scrisoarea minister").isTruncated)
    }

    @Test("A press review of an old day carries that day, one of today's news carries today")
    func pressReview() {
        let now = CalendarDay.literal(2026, 12, 27).start.addingTimeInterval(36_000)
        let old = [ExportEntry(article: Self.article(1, on: Self.day), author: nil), ExportEntry(article: Self.article(2, on: Self.day), author: nil)]
        #expect(PressReviewExporter.fileName(.csv, entries: old, now: now) == "NewsRO-Revista-Presei-2010-05-14.csv")
        #expect(PressReviewExporter.markdown(old, now: now).contains("Vineri, 14 mai 2010"))
        #expect(PressReviewExporter.html(old, now: now).contains("14 mai 2010"))
        let days = old + [ExportEntry(article: Self.article(3, on: Self.day.adding(days: 3)), author: nil)]
        #expect(PressReviewExporter.fileName(.html, entries: days, now: now) == "NewsRO-Revista-Presei-2010-05-14-2010-05-17.html")
        let fresh = old + [ExportEntry(article: Self.article(4, on: CalendarDay(containing: now)), author: nil)]
        #expect(PressReviewExporter.fileName(.csv, entries: fresh, now: now) == "NewsRO-Revista-Presei-2026-12-27.csv")
        #expect(PressReviewExporter.fileName(.csv, now: now) == "NewsRO-Revista-Presei-2026-12-27.csv")
    }

    @Test("Long rewritten paragraphs: every word is accounted for, and a wholly new text ends as replaced")
    func longDiff() {
        let words = (0..<1500).map { "cuvânt\($0)" }
        let edited = words.enumerated().map { $0.offset.isMultiple(of: 7) ? "nou\($0.offset)" : $0.element }
        let old = words.joined(separator: " "), new = edited.joined(separator: " ")
        let segments = TextDiffEngine.wordDiff(old: old, new: new)
        #expect(segments.filter { $0.operation != .added }.map(\.text).joined() == old)
        #expect(segments.filter { $0.operation != .removed }.map(\.text).joined() == new)
        #expect(segments.contains { $0.operation == .unchanged })
        let other = (0..<4000).map { "altul\($0)" }.joined(separator: " ")
        #expect(TextDiffEngine.wordDiff(old: old, new: other).allSatisfy { $0.operation != .unchanged || $0.text.allSatisfy(\.isWhitespace) })
    }
}
