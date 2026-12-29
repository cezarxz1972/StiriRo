import Foundation

/// Searches the text of stories through GDELT, a free public index of the world's news.
///
/// It holds the last three months, whatever period is asked for, and reads stories translated into
/// English: names are found, Romanian words mostly are not (measured December 2026).
///
/// Asked only as part of "Caută în toți anii", and never in the way of anything else: GDELT wants five
/// seconds between questions (`GDELTPacer`), answers slowly and often refuses, so it has its own line,
/// a hard time limit and one more try after a refusal. Answers stay in memory for half an hour.
public actor GdeltSearchService {
    public typealias Fetch = @Sendable (URL) async throws -> Data

    /// Most stories one answer holds.
    static let pageSize = 250
    static let maxPages = 4
    /// How far back it looks.
    static let period: TimeInterval = 90 * 24 * 3600
    static let timeToLive: TimeInterval = 30 * 60
    static let cacheLimit = 12
    /// Longest a question may take. Measured 29 December 2026: over https good answers came after 14 to
    /// 15 seconds, so a shorter limit would cut off almost all of them.
    static let timeLimit: Duration = .seconds(25)

    struct Page: Sendable {
        var results: [NewsSearchResult] = []
        /// Where the next page ends ("20190512081500"); nil after the last one.
        var next: String?
    }

    /// Nothing in the search is long enough for GDELT.
    struct UnsuitableQuery: Error {}

    private struct Key: Hashable {
        var question: String
        var end: String?
    }

    private var cache: [Key: (page: Page, at: Date)] = [:]
    private let pacer: GDELTPacer
    private let flights = SingleFlight<Key, Page>()
    private let retryPause: Duration
    private let timeLimit: Duration
    private let fetch: Fetch

    public init() {
        let client = HTTPClient(timeout: 25)
        self.init(pacer: GDELTPacer(), retryPause: .milliseconds(5500)) { try await client.getData($0) }
    }

    init(pacer: GDELTPacer, retryPause: Duration, timeLimit: Duration = GdeltSearchService.timeLimit, fetch: @escaping Fetch) {
        self.pacer = pacer
        self.retryPause = retryPause
        self.timeLimit = timeLimit
        self.fetch = fetch
    }

    /// Up to `pageSize` stories, newest first.
    /// - Parameter end: `next` of the page before; nil for the newest stories.
    func page(_ query: String, sourceDomain: String?, before end: String? = nil, now: Date = .now) async throws -> Page {
        guard let terms = Self.terms(query) else { throw UnsuitableQuery() }
        // Without an outlet: every site in Romania. `sourcelang:romanian` finds nothing at all, not even
        // the president's name (measured December 2026).
        let key = Key(question: terms + (sourceDomain.map { " domainis:\($0)" } ?? " sourcecountry:romania"), end: end)
        cache = cache.filter { (0..<Self.timeToLive).contains(now.timeIntervalSince($0.value.at)) }
        if let hit = cache[key] { return hit.page }
        guard let url = Self.url(question: key.question, start: Self.stamp(now - Self.period), end: end ?? Self.stamp(now)) else { throw UnsuitableQuery() }
        do {
            let page = try await flights.run(key) { [pacer, retryPause, timeLimit, fetch] in
                do {
                    return try await Self.ask(url, pacer: pacer, timeLimit: timeLimit, fetch: fetch)
                } catch where Self.mayPass(error) {
                    try await Task.sleep(for: retryPause)
                    return try await Self.ask(url, pacer: pacer, timeLimit: timeLimit, fetch: fetch)
                }
            }
            cache[key] = (page, now)
            if cache.count > Self.cacheLimit, let oldest = cache.min(by: { $0.value.at < $1.value.at })?.key { cache[oldest] = nil }
            return page
        } catch let error as UnsuitableQuery {
            throw error
        } catch {
            if Task.isCancelled || NewsSearchService.isCancellation(error) { throw CancellationError() }
            throw NewsSearchService.failure(for: error)
        }
    }

    /// Asked too often, or a connection that broke; not a silence, which has taken long enough.
    private static func mayPass(_ error: any Error) -> Bool {
        if let code = (error as? URLError)?.code { return [.networkConnectionLost, .secureConnectionFailed, .unknown].contains(code) }
        return !NewsSearchService.isCancellation(error) && NewsSearchService.failure(for: error) == .blocked
    }

    private static func ask(_ url: URL, pacer: GDELTPacer, timeLimit: Duration, fetch: @escaping Fetch) async throws -> Page {
        let stories = try stories(try await pacer.run { try await Deadline.run(timeLimit) { try await fetch(url) } })
        var seen = Set<URL>()
        let results = stories.compactMap(result).filter { seen.insert($0.link).inserted }
        // Pages follow each other by date: the next one ends where this one stopped.
        let oldest = stories.compactMap(\.seendate).min()?.filter(\.isNumber)
        let isLast = stories.count < pageSize || oldest == nil || oldest == stories.compactMap(\.seendate).max()?.filter(\.isNumber)
        return Page(results: results, next: isLast ? nil : oldest)
    }

    // MARK: Question and answer

    /// What was typed as GDELT reads it: quoted phrases stay whole, in plain quotes, and everything that
    /// would be an operator or an error is left out (punctuation, brackets, words of one or two letters).
    /// nil when nothing is left to look for.
    static func terms(_ query: String) -> String? {
        let plain = String(query.map { "„”“‟«»".contains($0) ? "\"" : $0 })
        var pieces = plain.split(separator: "\"", omittingEmptySubsequences: false)
        // A quote that is never closed quotes nothing.
        let unclosed = pieces.count.isMultiple(of: 2) ? pieces.removeLast() : ""
        var terms: [String] = []
        for (index, piece) in pieces.enumerated() {
            let words = words(piece)
            if index.isMultiple(of: 2) || words.count < 2 {
                terms += words.filter { $0.count > 2 }
            } else if words.contains(where: { $0.count > 2 }) {
                terms.append("\"\(words.joined(separator: " "))\"")
            }
        }
        terms += words(unclosed).filter { $0.count > 2 }
        return terms.isEmpty ? nil : terms.joined(separator: " ")
    }

    private static func words(_ text: Substring) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func url(question: String, start: String, end: String) -> URL? {
        URL(string: "https://api.gdeltproject.org/api/v2/doc/doc?query=\(WaybackService.percentEncoded(question))"
            + "&mode=artlist&format=json&sort=datedesc&maxrecords=\(pageSize)&startdatetime=\(start)&enddatetime=\(end)")
    }

    struct Story: Decodable, Sendable {
        var url: String
        var title: String?
        var seendate: String?
        var domain: String?
        var socialimage: String?
    }

    private struct Answer: Decodable { var articles: [Story]? }

    /// `{}` is "nothing found". Anything but JSON is a sentence that says why not, often with the code
    /// of an ordinary answer ("Please limit requests to one every 5 seconds").
    static func stories(_ data: Data) throws -> [Story] {
        if let answer = try? JSONDecoder().decode(Answer.self, from: data) { return answer.articles ?? [] }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("{") {
            // Headlines sometimes carry raw control characters, which JSON does not allow.
            let clean = Data(String(String.UnicodeScalarView(text.unicodeScalars.map { $0.value < 0x20 ? " " : $0 })).utf8)
            guard let answer = try? JSONDecoder().decode(Answer.self, from: clean) else { throw NewsSearchFailure.server }
            return answer.articles ?? []
        }
        let reason = text.prefix(400).lowercased()
        if reason.contains("limit requests") || reason.contains("5 seconds") { throw NewsSearchFailure.blocked }
        if reason.contains("too short") || reason.contains("too common") { throw UnsuitableQuery() }
        throw NewsSearchFailure.server
    }

    static func result(_ story: Story) -> NewsSearchResult? {
        guard let url = URL(string: story.url), let link = NewsSearchURL.publisherURL(url) else { return nil }
        // "Cutremur in Vrancea , anunta INFP": punctuation arrives with spaces around it.
        let title = HTMLText.plainText(story.title ?? "").replacing(/\s+([,.:;!?])/) { String($0.output.1) }
        guard !title.isEmpty else { return nil }
        let domain = ExternalURL.domain(of: link), source = NewsSource(articleURL: link)
        return NewsSearchResult(id: link.absoluteString, title: title, sourceName: source?.displayName ?? domain, domain: domain,
                                source: source ?? .external(domain: domain),
                                // When GDELT saw it, a little after it was published.
                                published: story.seendate.flatMap(date).map { VerifiedDate(date: $0, precision: .day) }, link: link)
    }

    /// "20230207T101500Z"
    static func date(_ text: String) -> Date? { WaybackService.date(fromTimestamp: text.filter(\.isNumber)) }

    static func stamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d%02d%02d%02d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }
}
