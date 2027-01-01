import Foundation

/// The Wayback Machine's list of the addresses it saved from a site (its CDX server): finds stories
/// that the outlet's own lists no longer show.
public enum WaybackCatalog {
    /// The archive asks automated clients to say who they are.
    static let userAgent = "NewsRo/1.0 (macOS; personal news archive)"
    /// Addresses per request.
    static let pageSize = 5000

    /// Asks web.archive.org, which takes its time, under NewsRo's own name.
    public struct Client: HTTPFetching {
        private let client = HTTPClient(timeout: 40)

        public init() {}

        public func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
            .data(try await client.getData(url, headers: ["User-Agent": WaybackCatalog.userAgent]), HTTPValidators())
        }
    }

    struct Page: Sendable, Equatable {
        var stories: [TitleArchive.Story]
        /// Where the next request goes on; nil at the end.
        var resumeKey: String?
    }

    /// One saved page: its address as the outlet writes it today, the one that was saved, and when.
    struct Capture: Sendable, Hashable {
        var url: URL
        var original: URL
        /// `YYYYMMDDhhmmss`, UTC.
        var timestamp: String
        var savedAt: Date

        /// The page as it was, without the archive's own toolbar.
        var copyURL: URL { WaybackService.rawSnapshotURL(timestamp: timestamp, original: original) }
    }

    /// `YYYYMMDDhhmmss`, UTC: the archive answers with the copy nearest to it.
    static func timestamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d%02d%02d%02d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    }

    /// Stories saved from a day on, for `days` days, on any host of the site. Few of them are from
    /// that day: only the page itself says when it was published.
    /// - Parameter words: folded words the address must have (it is the headline without diacritics).
    static func url(domain: String, from day: CalendarDay, days: Int, words: [String] = [], limit: Int = 3000) -> URL? {
        func stamp(_ day: CalendarDay) -> String { String(format: "%04d%02d%02d", day.year, day.month, day.day) }
        let filters = words.compactMap { word -> String? in
            let clean = word.filter { $0.isLetter || $0.isNumber || $0 == "-" }
            return clean.isEmpty ? nil : "&filter=original:.*\(WaybackService.percentEncoded(clean)).*"
        }.prefix(3).joined()
        return URL(string: "https://web.archive.org/cdx/search/cdx?url=\(domain)&matchType=domain&from=\(stamp(day))&to=\(stamp(day.adding(days: max(0, days - 1))))"
            + "&fl=original,timestamp&collapse=urlkey&filter=statuscode:200&filter=mimetype:text/html&filter=original:.*%5C.html.*\(filters)&limit=\(limit)")
    }

    /// Pages the archive first saved in one year.
    static func url(domain: String, year: Int, resumeKey: String?) -> URL? {
        var text = "https://web.archive.org/cdx/search/cdx?url=\(domain)/&matchType=prefix&from=\(year)&to=\(year)"
            + "&fl=original,timestamp&collapse=urlkey&filter=statuscode:200&filter=mimetype:text/html"
            + "&limit=\(pageSize)&showResumeKey=true"
        if let resumeKey { text += "&resumeKey=\(WaybackService.percentEncoded(resumeKey.removingPercentEncoding ?? resumeKey))" }
        return URL(string: text)
    }

    /// Copies of one page, whatever follows its address ("?page=2").
    static func url(copiesOf page: URL, from first: CalendarDay, to last: CalendarDay, limit: Int = 12) -> URL? {
        func stamp(_ day: CalendarDay) -> String { String(format: "%04d%02d%02d", day.year, day.month, day.day) }
        guard let host = page.host() else { return nil }
        return URL(string: "https://web.archive.org/cdx/search/cdx?url=\(host)\(page.path(percentEncoded: true))*&from=\(stamp(first))&to=\(stamp(last))"
            + "&fl=original,timestamp&filter=statuscode:200&collapse=timestamp:6&limit=\(limit)")
    }

    /// The answer to that, oldest first; none when it is something else (an error page).
    static func copies(_ data: Data, of page: URL) -> [Capture] {
        let text = String(decoding: data, as: UTF8.self)
        return text.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ")
            guard fields.count == 2, let saved = WaybackService.date(fromTimestamp: String(fields[1])), let original = URL(string: String(fields[0])),
                  original.host()?.hasSuffix(page.host() ?? "") == true else { return nil }
            return Capture(url: page, original: original, timestamp: String(fields[1]), savedAt: saved)
        }
    }

    /// Lines "address timestamp"; after an empty line, the key to go on with. nil when the answer is
    /// something else (an error page).
    static func parse(_ data: Data, source: NewsSource) -> Page? {
        guard let (captures, resumeKey) = captures(data, source: source) else { return nil }
        // The day it was saved is not the day it was published: only its own page knows that one.
        return Page(stories: captures.map { capture in
            let day = DateArchiveProvider.urlDay(capture.url)
            return .init(url: capture.url, title: nil, published: day.map(DateArchiveProvider.noon) ?? capture.savedAt, precision: day == nil ? .unknown : .day)
        }, resumeKey: resumeKey)
    }

    static func captures(_ data: Data, source: NewsSource) -> (captures: [Capture], resumeKey: String?)? {
        let text = String(decoding: data, as: UTF8.self)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") else { return nil }
        var captures: [Capture] = [], resumeKey: String?
        var seen = Set<String>()
        var isAfterGap = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty { isAfterGap = true; continue }
            if isAfterGap { resumeKey = String(line).trimmingCharacters(in: .whitespaces); break }
            let fields = line.split(separator: " ")
            guard fields.count == 2, let saved = WaybackService.date(fromTimestamp: String(fields[1])), let original = URL(string: String(fields[0])),
                  let url = clean(String(fields[0])), TitleArchive.isStory(url, source: source),
                  seen.insert(URLCanonicalizer.canonical(url)).inserted else { continue }
            captures.append(.init(url: url, original: original, timestamp: String(fields[1]), savedAt: saved))
        }
        return (captures, resumeKey)
    }

    /// "http://www.stirileprotv.ro:80/stiri/x.html?utm=1" as the outlet writes it today.
    private static func clean(_ address: String) -> URL? {
        guard var parts = URLComponents(string: address) else { return nil }
        parts.scheme = "https"
        parts.port = nil
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }
}
