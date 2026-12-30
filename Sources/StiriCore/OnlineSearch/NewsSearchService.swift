import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Why an online search gave no answer.
public enum NewsSearchFailure: Error, Equatable, Sendable {
    /// No connection, or no answer in time.
    case network
    /// Google News refuses for now (too many requests, or a page meant for a person).
    case blocked
    case server
    /// The person pressed "Oprește".
    case stopped

    public var message: String {
        switch self {
        case .network: "Nu m-am putut conecta la căutarea online. Verifică conexiunea la internet."
        case .blocked: "Google News nu acceptă acum căutări din aplicație. Încearcă peste câteva minute sau în browser."
        case .stopped: "Căutarea online a fost oprită."
        case .server: "Căutarea online nu a răspuns corect. Încearcă din nou sau deschide căutarea în browser."
        }
    }
}

/// Asks Google News, only for what the person searches and never on its own.
///
/// Questions leave one at a time (`GoogleNewsPacer`), each with a hard time limit and one more try after
/// a refusal: Google often refuses a single question and answers the next. Answers stay in memory,
/// so nothing already read is asked again. Cancelling the calling task cancels the request. After a
/// second refusal typing makes no new requests for a minute; only an explicit retry does.
public actor NewsSearchService {
    public typealias Fetch = @Sendable (URL) async throws -> Data

    public static let timeToLive: TimeInterval = 2 * 3600
    /// How long a stretch of "Caută în toți anii" is kept.
    static let windowTimeToLive: TimeInterval = 30 * 60
    static let cacheLimit = 60
    static let refusalPause: TimeInterval = 60
    /// Longest a question may take.
    static let timeLimit: Duration = .seconds(12)

    struct Answer: Sendable {
        var results: [NewsSearchResult] = []
        /// Google News cut the list at its limit.
        var isFull = false
    }

    private struct Key: Hashable {
        var query: String
        var sourceDomain: String?
        var window: NewsSearchWindow?
    }

    private var cache: [Key: (answer: Answer, at: Date)] = [:]
    private var refusedUntil: Date?
    private let pacer: GoogleNewsPacer
    private let flights = SingleFlight<URL, Answer>()
    private let timeLimit: Duration
    /// Seconds before the second try.
    private let retryPause: ClosedRange<Double>
    private let fetch: Fetch

    public init() {
        let client = HTTPClient(timeout: 12)
        self.init(pacer: GoogleNewsPacer(), retryPause: 2...4) { try await client.getData($0) }
    }

    init(pacer: GoogleNewsPacer, retryPause: ClosedRange<Double>, timeLimit: Duration = NewsSearchService.timeLimit, fetch: @escaping Fetch) {
        self.pacer = pacer
        self.retryPause = retryPause
        self.timeLimit = timeLimit
        self.fetch = fetch
    }

    /// - Parameter isExplicit: Enter or "Reîncearcă", which may ask again right after a refusal.
    public func search(_ query: String, sourceDomain: String?, isExplicit: Bool = false, now: Date = .now) async throws -> [NewsSearchResult] {
        try await answer(query, sourceDomain: sourceDomain, window: nil, isExplicit: isExplicit, now: now).results
    }

    /// One stretch of time of "Caută în toți anii".
    func search(_ query: String, sourceDomain: String?, window: NewsSearchWindow, now: Date = .now) async throws -> Answer {
        try await answer(query, sourceDomain: sourceDomain, window: window, isExplicit: true, now: now)
    }

    /// Stories of one year (nil: any) of these outlets whose text has this name, in one question for all of
    /// them; a second one, with the name the other way round, only when that found nothing. Never asked
    /// again after a refusal, and the answer stays in memory with the others.
    func stories(naming name: String, sites: [String], year: Int?, now: Date = .now) async throws -> [NewsSearchResult] {
        for question in NewsSearchURL.naming(name, sites: sites) {
            let found = try await answer(question, sourceDomain: nil, window: year.map { NewsSearchWindow(years: $0...$0) }, isExplicit: false, isOnce: true, now: now).results
            if !found.isEmpty { return found }
        }
        return []
    }

    private func answer(_ query: String, sourceDomain: String?, window: NewsSearchWindow?, isExplicit: Bool, isOnce: Bool = false, now: Date) async throws -> Answer {
        let key = Key(query: NewsSearchURL.normalized(query), sourceDomain: sourceDomain, window: window)
        cache = cache.filter { (0..<($0.key.window == nil ? Self.timeToLive : Self.windowTimeToLive)).contains(now.timeIntervalSince($0.value.at)) }
        if let hit = cache[key] { return hit.answer }
        guard let url = NewsSearchURL.buildNewsSearchURL(query: key.query, sourceDomain: sourceDomain, window: window) else { return Answer() }
        if !isExplicit, let refusedUntil, now < refusedUntil { throw NewsSearchFailure.blocked }

        let answer: Answer
        do {
            answer = try await flights.run(url) { [pacer, retryPause, timeLimit, fetch] in
                do {
                    return try await Self.ask(url, pacer: pacer, timeLimit: timeLimit, fetch: fetch)
                } catch where !isOnce && Self.mayPass(error) {
                    try await Task.sleep(for: .seconds(Double.random(in: retryPause)))
                    return try await Self.ask(url, pacer: pacer, timeLimit: timeLimit, fetch: fetch)
                }
            }
        } catch {
            if Task.isCancelled || Self.isCancellation(error) { throw CancellationError() }
            let failure = Self.failure(for: error)
            if failure == .blocked { refusedUntil = now.addingTimeInterval(Self.refusalPause) }
            throw failure
        }
        refusedUntil = nil
        cache[key] = (answer, now)
        if cache.count > Self.cacheLimit, let oldest = cache.min(by: { $0.value.at < $1.value.at })?.key { cache[oldest] = nil }
        return answer
    }

    private static func ask(_ url: URL, pacer: GoogleNewsPacer, timeLimit: Duration, fetch: @escaping Fetch) async throws -> Answer {
        try await pacer.run {
            let data = try await Deadline.run(timeLimit) { try await fetch(url) }
            // A consent or "unusual traffic" page arrives as an ordinary answer, but is no feed.
            guard data.prefix(2048).range(of: Data("<rss".utf8)) != nil else { throw NewsSearchFailure.blocked }
            let (results, count) = try NewsSearchParser.read(data)
            return Answer(results: results, isFull: count >= NewsSearchWindow.feedLimit)
        }
    }

    static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// Whether the same question may be answered a moment later: not without a connection.
    private static func mayPass(_ error: any Error) -> Bool {
        if isCancellation(error) { return false }
        guard let code = (error as? URLError)?.code else { return true }
        return ![.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff].contains(code)
    }

    static func failure(for error: any Error) -> NewsSearchFailure {
        switch error {
        case let failure as NewsSearchFailure: failure
        case HTTPClient.HTTPError.browserCheck: .blocked
        case HTTPClient.HTTPError.status(let code): [401, 403, 429, 503].contains(code) ? .blocked : .server
        case is URLError: .network
        default: .server
        }
    }
}
