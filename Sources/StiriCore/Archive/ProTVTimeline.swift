import Foundation

/// "Ultimele știri" (`/ultimele-stiri/?page=N`): every story Știrile ProTV ever published, whatever
/// its section, newest first, 48 a page, with headline, exact time, picture and a mark for video.
///
/// Checked live in December 2026: 12,384 pages, back to 28 July 2008. It is what makes a day of 2012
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
    public static let firstDay = CalendarDay.literal(2008, 7, 28)
    /// The middle of the list's last page: where `calendar` starts counting.
    static let calendarStart = CalendarDay.literal(2008, 7, 29)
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
        // The first one too says its number: the address without one belongs to the news (`ProTVEndpointClass`).
        URL(string: "\(ProTVArchiveService.base)/\(path)/?page=\(max(1, page))")
    }

    // MARK: Where a day is

    /// Pages between the end of the list and the story published at `date`.
    static func pagesFromEnd(_ date: Date) -> Double {
        let day = date.timeIntervalSince(calendarStart.start) / 86_400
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
    /// Days from `calendarStart` to the middle story of every fiftieth page, counted from the last page.
    static let calendar: [Int] = [
        0, 39, 61, 80, 100, 121, 149, 180, 206, 233, 263, 296, 324, 354, 387, 420, 451, 482, 519, 553,
        583, 616, 648, 680, 712, 744, 775, 801, 828, 855, 884, 912, 941, 972, 1005, 1038, 1071, 1107, 1144, 1183,
        1218, 1256, 1290, 1319, 1349, 1376, 1401, 1426, 1451, 1479, 1505, 1532, 1558, 1587, 1616, 1643, 1668, 1694, 1718, 1745,
        1771, 1796, 1821, 1847, 1872, 1897, 1920, 1946, 1972, 2001, 2030, 2061, 2091, 2121, 2153, 2188, 2228, 2263, 2297, 2330,
        2365, 2394, 2424, 2453, 2486, 2518, 2551, 2585, 2618, 2649, 2688, 2723, 2755, 2788, 2819, 2849, 2880, 2913, 2947, 2980,
        3012, 3046, 3082, 3116, 3148, 3181, 3216, 3250, 3284, 3321, 3357, 3385, 3411, 3439, 3465, 3490, 3514, 3538, 3563, 3588,
        3612, 3635, 3660, 3686, 3711, 3735, 3759, 3783, 3809, 3833, 3857, 3880, 3904, 3930, 3954, 3979, 4004, 4030, 4054, 4077,
        4103, 4130, 4159, 4192, 4222, 4255, 4285, 4314, 4341, 4368, 4398, 4426, 4454, 4482, 4512, 4543, 4572, 4601, 4629, 4656,
        4686, 4714, 4742, 4773, 4802, 4830, 4859, 4887, 4915, 4943, 4970, 4999, 5029, 5060, 5088, 5112, 5137, 5161, 5186, 5211,
        5235, 5258, 5281, 5306, 5330, 5354, 5377, 5401, 5425, 5450, 5474, 5497, 5517, 5536, 5557, 5577, 5597, 5620, 5642, 5663,
        5683, 5702, 5721, 5740, 5761, 5782, 5802, 5824, 5847, 5870, 5893, 5915, 5938, 5963, 5985, 6009, 6035, 6058, 6080, 6105,
        6127, 6147, 6168, 6190, 6212, 6234, 6258, 6280, 6301, 6324, 6347, 6371, 6393, 6414, 6437, 6458, 6481, 6503, 6525, 6547,
        6571, 6593, 6615, 6636, 6657, 6677, 6694, 6713,
    ]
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
            let printed = value(after: "datetime=\"", in: card).flatMap(RomanianDateParser.parse).flatMap { found -> RomanianDateParser.Result? in
                guard let settled = ProTVArchiveService.settled(VerifiedDate(date: found.date, precision: DatePrecision(found.precision)), of: url) else { return nil }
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
