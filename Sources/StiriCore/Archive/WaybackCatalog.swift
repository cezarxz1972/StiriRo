import Foundation

/// The Wayback Machine's list of the addresses it saved from a site (its CDX server): finds stories
/// that the outlet's own lists no longer show.
enum WaybackCatalog {
    /// The archive asks automated clients to say who they are.
    static let userAgent = "NewsRo/1.0 (macOS; personal news archive)"
    /// Addresses per request.
    static let pageSize = 5000

    struct Page: Sendable, Equatable {
        var stories: [TitleArchive.Story]
        /// Where the next request goes on; nil at the end.
        var resumeKey: String?
    }

    /// Pages the archive first saved in one year.
    static func url(domain: String, year: Int, resumeKey: String?) -> URL? {
        var text = "https://web.archive.org/cdx/search/cdx?url=\(domain)/&matchType=prefix&from=\(year)&to=\(year)"
            + "&fl=original,timestamp&collapse=urlkey&filter=statuscode:200&filter=mimetype:text/html"
            + "&limit=\(pageSize)&showResumeKey=true"
        if let resumeKey { text += "&resumeKey=\(WaybackService.percentEncoded(resumeKey.removingPercentEncoding ?? resumeKey))" }
        return URL(string: text)
    }

    /// Lines "address timestamp"; after an empty line, the key to go on with. nil when the answer is
    /// something else (an error page).
    static func parse(_ data: Data, source: NewsSource) -> Page? {
        let text = String(decoding: data, as: UTF8.self)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") else { return nil }
        var stories: [TitleArchive.Story] = [], resumeKey: String?
        var seen = Set<String>()
        var isAfterGap = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty { isAfterGap = true; continue }
            if isAfterGap { resumeKey = String(line).trimmingCharacters(in: .whitespaces); break }
            let fields = line.split(separator: " ")
            guard fields.count == 2, let saved = WaybackService.date(fromTimestamp: String(fields[1])), let url = clean(String(fields[0])),
                  TitleArchive.isStory(url, source: source), seen.insert(URLCanonicalizer.canonical(url)).inserted else { continue }
            // The day it was saved is not the day it was published: only its own page knows that one.
            let day = DateArchiveProvider.urlDay(url)
            stories.append(.init(url: url, title: nil, published: day.map(DateArchiveProvider.noon) ?? saved, precision: day == nil ? .unknown : .day))
        }
        return Page(stories: stories, resumeKey: resumeKey)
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
