import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The closest Internet Archive capture of a page.
public struct WaybackSnapshot: Hashable, Sendable {
    /// The page that was looked up.
    public let originalURL: URL
    /// The capture on web.archive.org (with the Wayback toolbar).
    public let snapshotURL: URL
    /// `YYYYMMDDhhmmss`, UTC.
    public let timestamp: String
    public let date: Date
    /// HTTP status the archive recorded for the capture (nil when it did not say).
    public let status: Int?

    init(originalURL: URL, snapshotURL: URL, timestamp: String, date: Date, status: Int?) {
        self.originalURL = originalURL
        self.snapshotURL = snapshotURL
        self.timestamp = timestamp
        self.date = date
        self.status = status
    }

    /// The capture behind `https://web.archive.org/web/<timestamp>id_/<address>` (`Article.archivedCopyURL`).
    public init?(copyURL: URL) {
        guard copyURL.host() == "web.archive.org",
              let match = copyURL.absoluteString.firstMatch(of: /\/web\/(\d{14})(?:id_)?\/(.+)$/),
              let date = WaybackService.date(fromTimestamp: String(match.output.1)), let original = URL(string: String(match.output.2)),
              let page = URL(string: "https://web.archive.org/web/\(match.output.1)/\(match.output.2)") else { return nil }
        self.init(originalURL: original, snapshotURL: page, timestamp: String(match.output.1), date: date, status: nil)
    }

    /// The raw capture (`id_` modifier): the page as archived, without the Wayback toolbar or
    /// rewritten links, so `ArticleExtractor` sees the outlet's own markup only.
    public var rawURL: URL { WaybackService.rawSnapshotURL(timestamp: timestamp, original: archivedTarget) }

    /// The URL the archive captured (from the snapshot path; falls back to the one looked up).
    var archivedTarget: URL {
        let text = snapshotURL.absoluteString
        guard let range = text.range(of: "/web/\(timestamp)/") else { return originalURL }
        return URL(string: String(text[range.upperBound...])) ?? originalURL
    }

    /// „19 Sep 2013" (Bucharest calendar).
    public var dayText: String { WaybackService.dayText(date) }
}

/// On-demand Wayback Machine client against link rot (404/410, moved or deleted pages).
///
/// Only ever called from a user action in the Reader („Caută în Wayback Machine", „Verifică
/// arhiva Wayback", „Citește copia în Reader"): never on a timer, a refresh or in the background.
public struct WaybackService: Sendable {
    public enum Failure: Error, LocalizedError, Equatable {
        case notArchived
        case invalidResponse
        case timedOut
        case status(Int)
        case unreachable(String)
        case notReadable

        public var errorDescription: String? {
            switch self {
            case .notArchived: "Wayback Machine nu are nicio copie arhivată a acestei pagini."
            case .invalidResponse: "Răspunsul Wayback Machine nu a putut fi citit."
            case .timedOut: "Wayback Machine nu a răspuns în \(Int(WaybackService.timeout)) secunde."
            case .status(let code): "Wayback Machine a răspuns cu codul \(code)."
            case .unreachable(let reason): "Wayback Machine nu a putut fi contactat. \(reason)"
            case .notReadable: "Copia arhivată nu conține un text de articol care poate fi citit în Reader."
            }
        }
    }

    /// One GET: response body and HTTP status. Stubbed in tests.
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, Int)

    public static let timeout: TimeInterval = 6
    /// An honest, identifiable agent: the archive asks automated clients to say who they are.
    public static let userAgent = "NewsRo/1.0 (macOS; Wayback lookup on demand)"
    static let availabilityEndpoint = "https://archive.org/wayback/available"

    private let fetch: Fetch

    public init(fetch: Fetch? = nil) {
        self.fetch = fetch ?? Self.liveFetch
    }

    /// Shared ephemeral session for the 6 s timeout (no cache, no cookies).
    static let liveFetch: Fetch = { request in
        let session = HTTPClient.SessionPool.shared.session(timeout: WaybackService.timeout)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        return (data, http.statusCode)
    }

    // MARK: URLs

    /// `https://archive.org/wayback/available?url=<percent-encoded URL>`, for the capture closest to `day` if one is given.
    public static func availabilityURL(for url: URL, near day: CalendarDay? = nil) -> URL {
        URL(string: "\(availabilityEndpoint)?url=\(percentEncoded(url.absoluteString))"
            + (day.map { "&timestamp=" + $0.iso.replacing("-", with: "") } ?? ""))!
    }

    /// `https://web.archive.org/web/<timestamp>id_/<original URL>`.
    public static func rawSnapshotURL(timestamp: String, original: URL) -> URL {
        URL(string: "https://web.archive.org/web/\(timestamp)id_/\(original.absoluteString)")!
    }

    /// Everything but unreserved characters is escaped, so `&`, `?`, `#` and `=` of the article
    /// URL stay inside the `url` parameter.
    static func percentEncoded(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        // `alphanumerics` includes non-ASCII letters; restrict to ASCII.
        return text.unicodeScalars.map { scalar -> String in
            if scalar.isASCII, allowed.contains(scalar) { return String(scalar) }
            return String(scalar).utf8.map { String(format: "%%%02X", $0) }.joined()
        }.joined()
    }

    static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    // MARK: Parsing

    /// `YYYYMMDDhhmmss` (UTC) → Date; nil for anything else.
    public static func date(fromTimestamp timestamp: String) -> Date? {
        guard timestamp.count == 14, timestamp.allSatisfy(\.isASCII), timestamp.allSatisfy(\.isNumber) else { return nil }
        let digits = Array(timestamp)
        func number(_ from: Int, _ length: Int) -> Int { Int(String(digits[from..<(from + length)]))! }
        var components = DateComponents()
        components.year = number(0, 4)
        components.month = number(4, 2)
        components.day = number(6, 2)
        components.hour = number(8, 2)
        components.minute = number(10, 2)
        components.second = number(12, 2)
        guard (1...12).contains(components.month!), (1...31).contains(components.day!), components.hour! < 24,
              components.minute! < 60, components.second! < 61 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: components),
              calendar.component(.day, from: date) == components.day else { return nil }
        return date
    }

    private struct AvailabilityResponse: Decodable {
        struct Snapshots: Decodable {
            let closest: Closest?
        }
        struct Closest: Decodable {
            let available: Bool?
            let url: String?
            let timestamp: String?
            let status: String?
        }
        let archived_snapshots: Snapshots?
    }

    /// The `archived_snapshots.closest` capture, or nil when the page was never archived (or
    /// the archive only holds an error page for it).
    public static func parseAvailability(_ data: Data, original: URL) throws -> WaybackSnapshot? {
        guard let response = try? JSONDecoder().decode(AvailabilityResponse.self, from: data) else {
            throw Failure.invalidResponse
        }
        guard let closest = response.archived_snapshots?.closest, closest.available == true,
              let timestamp = closest.timestamp, let date = date(fromTimestamp: timestamp),
              let raw = closest.url, var components = URLComponents(string: raw) else { return nil }
        let status = closest.status.flatMap { Int($0) }
        if let status, !(200..<400).contains(status) { return nil }
        // The API answers with http:// links; the archive serves everything over HTTPS.
        if components.scheme == "http" { components.scheme = "https" }
        guard let url = components.url else { return nil }
        return WaybackSnapshot(originalURL: original, snapshotURL: url, timestamp: timestamp, date: date, status: status)
    }

    // MARK: Requests

    /// Looks up the closest capture of `url` (at most 6 s). nil = never archived.
    public func closestSnapshot(for url: URL, near day: CalendarDay? = nil) async throws -> WaybackSnapshot? {
        let (data, status) = try await perform(Self.request(Self.availabilityURL(for: url, near: day)))
        guard (200..<300).contains(status) else { throw Failure.status(status) }
        return try Self.parseAvailability(data, original: url)
    }

    /// The archived article as clean Reader blocks, from the raw `id_` capture.
    public func archivedContent(of snapshot: WaybackSnapshot, article: Article? = nil) async throws -> ExtractedArticle {
        let (data, status) = try await perform(Self.request(snapshot.rawURL))
        guard (200..<300).contains(status) else { throw Failure.status(status) }
        let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        var extracted = ArticleExtractor.extract(html: html, url: snapshot.archivedTarget,
                                                 fallbackTitle: article?.title ?? "", fallbackSummary: "")
        guard extracted.method != .feedSummary, !extracted.blocks.isEmpty else { throw Failure.notReadable }
        if extracted.title.isEmpty { extracted.title = article?.title ?? "" }
        if extracted.leadImageURL == nil { extracted.leadImageURL = article?.imageURL }
        return extracted
    }

    /// Runs one request with the strict 6 s limit (even if the transport ignores its timeout).
    private func perform(_ request: URLRequest) async throws -> (Data, Int) {
        let fetch = fetch
        do {
            return try await withThrowingTaskGroup(of: (Data, Int).self) { group in
                group.addTask { try await fetch(request) }
                group.addTask {
                    try await Task.sleep(for: .seconds(Self.timeout))
                    throw Failure.timedOut
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw CancellationError() }
                return first
            }
        } catch let failure as Failure {
            throw failure
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .timedOut {
            throw Failure.timedOut
        } catch {
            throw Failure.unreachable(error.localizedDescription)
        }
    }

    // MARK: Display

    private static let months = ["Ian", "Feb", "Mar", "Apr", "Mai", "Iun", "Iul", "Aug", "Sep", "Oct", "Noi", "Dec"]

    /// „19 Sep 2013" in Bucharest time.
    public static func dayText(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Bucharest") ?? .current
        let parts = calendar.dateComponents([.day, .month, .year], from: date)
        return String(format: "%02d", parts.day ?? 1) + " \(months[(parts.month ?? 1) - 1]) \(parts.year ?? 1970)"
    }
}
