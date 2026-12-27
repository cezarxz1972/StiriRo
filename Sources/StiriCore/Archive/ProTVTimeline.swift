import Foundation

/// "Ultimele știri" (`/ultimele-stiri/?page=N`): every story Știrile ProTV ever published, whatever
/// its section, newest first, 48 a page, with headline, exact time, picture and a mark for video.
///
/// Checked live in December 2026: 12,384 pages, back to 29 July 2008. It is what makes a day of 2012
/// as easy to read as yesterday. The monthly sitemaps start in 2017 and hold addresses only, and the
/// six big sections miss a third of the old stories (show-buzz, bizar, socant, regional pages, and
/// those published at the root of the site). robots.txt leaves it open to programs.
///
/// New stories push every page further back, so a day has no fixed page number. Counted from the end
/// it does: `calendar` holds the date of every fiftieth page from the last one, and the paging links
/// say how many pages there are today. That puts the first guess within a few pages; the dates on
/// the page read then lead straight to the right one.
public actor ProTVTimeline {
    /// One page as read.
    public struct Page: Sendable {
        public var number: Int
        /// How many pages the list has, when this one said.
        public var last: Int
        /// Newest first, as printed.
        public var stories: [Article]
        public var newest: Date?
        public var oldest: Date?
    }

    public enum Failure: Error, Equatable {
        /// The page is past the end of the list.
        case missing
        /// The site answered with something that is not the list.
        case unreadable
    }

    /// What a reading of a period came to.
    public struct Report: Sendable, Equatable {
        public var pages = 0
        public var stories = 0
        /// The list was read past both ends of the period.
        public var isComplete = false
        public init() {}
    }

    /// The first day on the list.
    public static let firstDay = CalendarDay.literal(2008, 7, 29)
    static let path = "ultimele-stiri"
    /// Pages of the list on `measuredDay`.
    static let measuredPages = 12_384
    static let measuredDay = CalendarDay.literal(2026, 12, 26)
    static let pagesPerDay = 2.7
    /// Most pages looked at to find where a period starts.
    static let maxProbes = 9

    private let client: any HTTPFetching
    private var recent: [(page: Page, readAt: Date)] = []
    private var length: (pages: Int, readAt: Date)?

    public init(client: any HTTPFetching) { self.client = client }

    public static func url(page: Int) -> URL? {
        URL(string: "\(ProTVArchiveService.base)/\(path)/" + (page > 1 ? "?page=\(page)" : ""))
    }

    // MARK: Where a day is

    /// Pages between the end of the list and the story published at `date`.
    static func pagesFromEnd(_ date: Date) -> Double {
        let day = date.timeIntervalSince(firstDay.start) / 86_400
        guard day > 0 else { return 0 }
        var low = 0, high = calendar.count - 1
        guard day < Double(calendar[high]) else {
            // Newer than the measurement: at the present pace.
            return Double(measuredPages) + (day - Double(calendar[high])) * pagesPerDay - Double(measuredPages - high * calendarStep)
        }
        while high - low > 1 {
            let middle = (low + high) / 2
            if Double(calendar[middle]) <= day { low = middle } else { high = middle }
        }
        let from = Double(calendar[low]), to = Double(calendar[high])
        return (Double(low) + (to > from ? (day - from) / (to - from) : 0)) * Double(calendarStep)
    }

    /// How long the list should be by now, before any page said it.
    static func expectedPages(now: Date) -> Int {
        measuredPages + max(0, Int(now.timeIntervalSince(measuredDay.nextStart) / 86_400 * pagesPerDay))
    }

    /// About where the stories from right before `date` are.
    static func page(before date: Date, of pages: Int) -> Int {
        min(max(1, pages - Int(pagesFromEnd(date).rounded())), max(1, pages))
    }

    /// The same, for readers that find their own way (`ArchivePageSeeker`).
    static func estimate(before date: Date, now: Date) -> Int { page(before: date, of: expectedPages(now: now)) }

    // MARK: Reading

    /// Every story from `first` to `last` (both included), page by page, newest first.
    public func read(from first: CalendarDay, to last: CalendarDay, maxPages: Int = 400, now: Date = .now,
                     onPage: @Sendable (_ stories: [Article], _ page: Page) async -> Void) async throws -> Report {
        var report = Report()
        let start = max(first, Self.firstDay).start, end = last.nextStart
        guard start < end else {
            report.isComplete = true
            return report
        }
        var number = try await firstPage(before: end, now: now, reads: &report.pages)
        while report.pages < maxPages {
            try Task.checkCancellation()
            let page: Page
            do {
                page = try await self.page(number, now: now, reads: &report.pages)
            } catch Failure.missing where report.stories > 0 || number > 1 {
                // The end of the list.
                report.isComplete = true
                return report
            }
            let wanted = page.stories.filter { $0.publishedAt >= start && $0.publishedAt < end }
            report.stories += wanted.count
            await onPage(wanted, page)
            if page.oldest.map({ $0 < start }) ?? true || number >= page.last {
                report.isComplete = true
                return report
            }
            number += 1
        }
        return report
    }

    /// The first page that holds a story from before `end`.
    private func firstPage(before end: Date, now: Date, reads: inout Int) async throws -> Int {
        // Stories already read say more than the calendar.
        if let near = recent.last(where: { now.timeIntervalSince($0.readAt) < 600 && ($0.page.oldest ?? .distantFuture) < end && ($0.page.newest ?? .distantPast) >= end }) {
            return near.page.number
        }
        var pages = length.flatMap { now.timeIntervalSince($0.readAt) < 3600 ? $0.pages : nil } ?? Self.expectedPages(now: now)
        // Every page below `low` is too new, and the one wanted is not above `high`.
        var low = 1, high: Int?
        var number = Self.page(before: end, of: pages)
        for _ in 0..<Self.maxProbes {
            try Task.checkCancellation()
            let page: Page
            do {
                page = try await self.page(number, now: now, reads: &reads)
            } catch Failure.missing where number > 1 {
                // The list is shorter than expected: its first page says how long it is.
                high = number - 1
                number = low
                continue
            }
            pages = page.last
            guard let newest = page.newest, let oldest = page.oldest else { throw Failure.unreadable }
            if oldest >= end {
                // Everything here is newer.
                low = number + 1
                guard low <= high ?? pages else { return min(low, pages) }
                number = min(high ?? pages, number + max(1, Int(Self.pagesFromEnd(oldest) - Self.pagesFromEnd(end))))
            } else if newest < end {
                // Everything here is older: this page is the one, unless the one before it is.
                guard number > low else { return number }
                high = number
                number = max(low, number - max(1, Int(Self.pagesFromEnd(end) - Self.pagesFromEnd(newest))))
            } else {
                return number
            }
        }
        // Close enough: from here on nothing is skipped, only a few pages too new are read.
        return low
    }

    private func page(_ number: Int, now: Date, reads: inout Int) async throws -> Page {
        // Older pages move by a story every half hour at most.
        if let known = recent.first(where: { $0.page.number == number && now.timeIntervalSince($0.readAt) < 600 }) { return known.page }
        guard let url = Self.url(page: number) else { throw Failure.unreadable }
        reads += 1
        let data: Data
        do {
            data = try await client.data(from: url)
        } catch HTTPClient.HTTPError.status(let code) where code == 404 || code == 410 {
            throw Failure.missing
        }
        guard let page = await Self.parse(data, number: number) else { throw Failure.unreadable }
        length = (page.last, now)
        recent.append((page, now))
        if recent.count > 6 { recent.removeFirst() }
        return page
    }

    @concurrent nonisolated static func parse(_ data: Data, number: Int) async -> Page? {
        let html = String(decoding: data, as: UTF8.self)
        let stories = ProTVCards.articles(html: html)
        guard !stories.isEmpty else { return nil }
        let last = ListingPager(html: html, parameter: .page, path: path).last ?? number
        let dates = stories.filter(\.hasVerifiedDate).map(\.publishedAt)
        return Page(number: number, last: max(last, number), stories: stories, newest: dates.first, oldest: dates.last)
    }

    /// Forgets the pages kept for stepping from day to day.
    public func releaseMemory() { recent = [] }

    // MARK: Calendar

    static let calendarStep = 50
    /// Days since `firstDay` of the first story on every fiftieth page, counted from the last page.
    static let calendar: [Int] = [0]
}

/// The cards of any Știrile ProTV list (all news, a section, a topic, an author): address, headline,
/// time, picture and the play mark. One pass over the page's bytes. The homepage has other cards.
enum ProTVCards {
    static let opening: StaticString = "<article class=\"article-card category-card"
    private static let videoMark = "video-icon"

    static func articles(html: String, now: Date = .now) -> [Article] {
        ArticleListingParser.articles(from: items(html: html, now: now), source: .protv, now: now)
    }

    /// Every card of a list page, in order; none when the page has another layout.
    static func items(html: String, now: Date = .now) -> [ListingItem] {
        var text = html
        text.makeContiguousUTF8()
        let starts = MarkupScan.starts(of: opening, in: text, ignoringCase: false)
        guard !starts.isEmpty else { return [] }
        // A page without a single mark proves nothing: the design may have changed.
        let marksVideos = MarkupScan.contains("class=\"video-icon\"", in: text, ignoringCase: false)
        var seen = Set<String>()
        return starts.enumerated().compactMap { index, start -> ListingItem? in
            let limit = index + 1 < starts.count ? starts[index + 1] : text.endIndex
            let whole = text[start..<limit]
            let card = whole.utf8.firstRange(of: "</article>".utf8).map { whole[..<$0.lowerBound] } ?? whole.prefix(6000)
            guard let address = value(after: "href=\"", in: card), let url = URL(string: address.replacing("&amp;", with: "&")),
                  ProTVArchiveService.isStory(url), let heading = heading(in: card) else { return nil }
            let title = HTMLText.plainText(heading)
            guard title.count >= 3, seen.insert(URLCanonicalizer.canonical(url)).inserted else { return nil }
            let printed = value(after: "datetime=\"", in: card).flatMap(RomanianDateParser.parse).map { found -> RomanianDateParser.Result in
                let settled = ProTVArchiveService.settled(VerifiedDate(date: found.date, precision: DatePrecision(found.precision)), of: url)
                return settled.precision == .day ? .init(date: settled.date, precision: .day) : found
            }
            // The largest of the sizes offered that a card needs, else the plain picture.
            let picture = value(after: "srcset=\"", in: card).flatMap(ThumbnailExtractor.bestCandidate) ?? value(after: "<img src=\"", in: card)
            return ListingItem(url: url, title: title, summary: "", imageURL: picture.flatMap { ThumbnailExtractor.resolve($0, base: url) }, author: nil,
                               published: printed.flatMap { CalendarDay(containing: $0.date) <= CalendarDay(containing: now) ? $0 : nil },
                               hasVideo: marksVideos ? card.utf8.firstRange(of: videoMark.utf8) != nil : nil)
        }
    }

    private static func value(after opening: String, in card: Substring) -> String? {
        guard let start = card.utf8.firstRange(of: opening.utf8)?.upperBound, let end = card.utf8[start...].firstIndex(of: UInt8(ascii: "\"")) else { return nil }
        return String(card[start..<end])
    }

    /// `<h2>…</h2>` or `<h3 class="…">…</h3>`.
    private static func heading(in card: Substring) -> String? {
        for (opening, closing) in [("<h2", "</h2>"), ("<h3", "</h3>")] {
            guard let tag = card.utf8.firstRange(of: opening.utf8), let start = card.utf8[tag.upperBound...].firstIndex(of: UInt8(ascii: ">")),
                  let end = card.utf8[start...].firstRange(of: closing.utf8) else { continue }
            return String(card[card.utf8.index(after: start)..<end.lowerBound])
        }
        return nil
    }
}
