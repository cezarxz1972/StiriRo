import Foundation

/// Searches the text of stories through GDELT, a free public index of the world's news, from 2017 on.
///
/// Asked only as part of "Caută în toți anii". GDELT wants at least five seconds between questions
/// and often answers slowly, so there are at most `maxPages` of them and one more try after a refusal.
public actor GdeltSearchService {
    public typealias Fetch = @Sendable (URL) async throws -> Data

    /// Most stories one answer holds.
    static let pageSize = 250
    static let maxPages = 4
    static let firstDay = "20170101000000"

    private let fetch: Fetch
    private let pause: Duration
    private var lastQuestion: ContinuousClock.Instant?

    public init() {
        let client = HTTPClient(timeout: 45)
        self.init(pause: .seconds(6)) { try await client.getData($0) }
    }

    init(pause: Duration, fetch: @escaping Fetch) {
        self.pause = pause
        self.fetch = fetch
    }

    /// Newest first. Pages follow each other by date: the next one ends where the last one stopped.
    public func search(_ query: String, sourceDomain: String?, now: Date = .now) async throws -> [NewsSearchResult] {
        // GDELT refuses a question with very short words.
        let typed: [Substring] = NewsSearchURL.normalized(query).split(separator: " ")
        let words = typed.filter { $0.count > 2 }.joined(separator: " ")
        guard !words.isEmpty else { return [] }
        var results: [NewsSearchResult] = [], seen = Set<URL>()
        var end = Self.stamp(now)
        for page in 0..<Self.maxPages {
            guard let url = Self.url(words: words, sourceDomain: sourceDomain, end: end) else { break }
            let stories: [Story]
            do {
                stories = try await ask(url)
            } catch where page > 0 && !(error is CancellationError) {
                break // What the earlier pages gave is kept.
            }
            let new = stories.compactMap(Self.result).filter { seen.insert($0.link).inserted }
            results += new
            guard stories.count >= Self.pageSize, !new.isEmpty, let oldest = stories.compactMap(\.seendate).min() else { break }
            end = oldest.filter(\.isNumber)
        }
        return results
    }

    private func ask(_ url: URL) async throws -> [Story] {
        do {
            return try await askOnce(url)
        } catch NewsSearchFailure.blocked {
            return try await askOnce(url)
        }
    }

    private func askOnce(_ url: URL) async throws -> [Story] {
        if let lastQuestion {
            let wait = pause - lastQuestion.duration(to: .now)
            if wait > .zero { try await Task.sleep(for: wait) }
        }
        do {
            defer { lastQuestion = .now }
            let data = try await fetch(url)
            try Task.checkCancellation()
            return try Self.stories(data)
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw NewsSearchService.failure(for: error)
        }
    }

    // MARK: Address and answer

    static func url(words: String, sourceDomain: String?, end: String) -> URL? {
        // Without an outlet: every site that writes in Romanian.
        let question = words + (sourceDomain.map { " domainis:\($0)" } ?? " sourcelang:romanian")
        return URL(string: "https://api.gdeltproject.org/api/v2/doc/doc?query=\(WaybackService.percentEncoded(question))"
            + "&mode=artlist&format=json&sort=datedesc&maxrecords=\(pageSize)&startdatetime=\(firstDay)&enddatetime=\(end)")
    }

    struct Story: Decodable, Sendable {
        var url: String
        var title: String?
        var seendate: String?
        var domain: String?
        var socialimage: String?
    }

    private struct Answer: Decodable { var articles: [Story]? }

    /// `{}` is "nothing found"; anything but JSON is a sentence that says why not.
    static func stories(_ data: Data) throws -> [Story] {
        if let answer = try? JSONDecoder().decode(Answer.self, from: data) { return answer.articles ?? [] }
        let text = String(decoding: data.prefix(400), as: UTF8.self).lowercased()
        throw text.contains("limit requests") ? NewsSearchFailure.blocked : NewsSearchFailure.server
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
