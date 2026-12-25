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

    public var message: String {
        switch self {
        case .network: "Nu m-am putut conecta la căutarea online. Verifică conexiunea la internet."
        case .blocked: "Google News nu acceptă acum căutări din aplicație. Încearcă peste câteva minute sau în browser."
        case .server: "Căutarea online nu a răspuns corect. Încearcă din nou sau deschide căutarea în browser."
        }
    }
}

/// Fetches online searches, one request per search the person makes, never on its own.
///
/// Answers stay in memory for two hours, keyed by query and outlet, so the same search is not asked
/// twice. Cancelling the calling task cancels the request. After a refusal, typing makes no new
/// requests for a minute; only an explicit retry does.
public actor NewsSearchService {
    public typealias Fetch = @Sendable (URL) async throws -> Data

    public static let timeToLive: TimeInterval = 2 * 3600
    static let cacheLimit = 30
    static let refusalPause: TimeInterval = 60

    private struct Key: Hashable {
        var query: String
        var sourceDomain: String?
    }

    private var cache: [Key: (results: [NewsSearchResult], at: Date)] = [:]
    private var refusedUntil: Date?
    private let fetch: Fetch

    public init() {
        let client = HTTPClient(timeout: 12)
        fetch = { try await client.getData($0) }
    }

    init(fetch: @escaping Fetch) { self.fetch = fetch }

    /// - Parameter isExplicit: Enter or "Reîncearcă", which may ask again right after a refusal.
    public func search(_ query: String, sourceDomain: String?, isExplicit: Bool = false, now: Date = .now) async throws -> [NewsSearchResult] {
        let key = Key(query: NewsSearchURL.normalized(query), sourceDomain: sourceDomain)
        cache = cache.filter { (0..<Self.timeToLive).contains(now.timeIntervalSince($0.value.at)) }
        if let hit = cache[key] { return hit.results }
        guard let url = NewsSearchURL.buildNewsSearchURL(query: key.query, sourceDomain: sourceDomain) else { return [] }
        if !isExplicit, let refusedUntil, now < refusedUntil { throw NewsSearchFailure.blocked }

        let results: [NewsSearchResult]
        do {
            let data = try await fetch(url)
            try Task.checkCancellation()
            // A consent or "unusual traffic" page arrives as an ordinary answer, but is no feed.
            guard data.prefix(2048).range(of: Data("<rss".utf8)) != nil else { throw NewsSearchFailure.blocked }
            results = try NewsSearchParser.results(from: data)
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            let failure = Self.failure(for: error)
            if failure == .blocked { refusedUntil = now.addingTimeInterval(Self.refusalPause) }
            throw failure
        }
        refusedUntil = nil
        cache[key] = (results, now)
        if cache.count > Self.cacheLimit, let oldest = cache.min(by: { $0.value.at < $1.value.at })?.key { cache[oldest] = nil }
        return results
    }

    /// One stretch of time of "Caută în toți anii". Not kept in memory: the page holds what it found.
    /// - Returns: the stories, and whether Google News cut the list at its limit.
    func search(_ query: String, sourceDomain: String?, window: NewsSearchWindow) async throws -> (results: [NewsSearchResult], isFull: Bool) {
        guard let url = NewsSearchURL.buildNewsSearchURL(query: query, sourceDomain: sourceDomain, window: window) else { return ([], false) }
        do {
            let data = try await fetch(url)
            try Task.checkCancellation()
            guard data.prefix(2048).range(of: Data("<rss".utf8)) != nil else { throw NewsSearchFailure.blocked }
            return (try NewsSearchParser.results(from: data), try RSSParser.parse(data).count >= NewsSearchWindow.feedLimit)
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw Self.failure(for: error)
        }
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
