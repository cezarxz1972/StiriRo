import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Small wrapper around `URLSession` with conditional GET support.
public struct HTTPClient: Sendable {
    public enum Response: Sendable {
        case notModified
        case data(Data, HTTPValidators)
    }

    public enum HTTPError: Error, Sendable, LocalizedError {
        case status(Int)
        case notHTTP
        /// The site wants a person to pass a check in a browser first (see `SiteGate`).
        case browserCheck
        /// stirileprotv.ro holds back this kind of page for a moment, whether it was just refused or
        /// not asked for at all: a pause with an end, not a failure of the outlet.
        case paused(until: Date)

        /// Short reason shown next to the outlet.
        public static let browserCheckReason = "site-ul cere o verificare în browser"

        public var errorDescription: String? {
            switch self {
            case .status(let code): "Serverul a răspuns cu codul \(code)."
            case .notHTTP: "Răspuns invalid de la server."
            case .browserCheck: "Site-ul cere o verificare în browser."
            case .paused(let until): "Site-ul a cerut o pauză scurtă: \(ArchiveProgress.pausedPages(until: until))."
            }
        }
    }

    public static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Safari/605.1.15"

    /// "404 Not Found" or "410 Gone": the page is no longer there, however often it is asked for.
    public static func isGone(_ error: any Error) -> Bool {
        guard case HTTPError.status(let code) = error else { return false }
        return code == 404 || code == 410
    }

    private let session: URLSession

    private let gate: SiteGate
    private let isHurried: Bool
    /// Answers requests instead of the network (tests).
    private let transport: (@Sendable (URLRequest) async throws -> (Data, URLResponse))?

    /// - Parameter isHurried: for what the person has just opened: it does not queue behind pages read ahead.
    public init(timeout: TimeInterval = 15, gate: SiteGate = .shared, isHurried: Bool = false) {
        self.init(timeout: timeout, gate: gate, isHurried: isHurried, transport: nil)
    }

    init(timeout: TimeInterval = 15, gate: SiteGate, isHurried: Bool = false, transport: (@Sendable (URLRequest) async throws -> (Data, URLResponse))?) {
        self.gate = gate
        self.isHurried = isHurried
        self.transport = transport
        session = SessionPool.shared.session(timeout: timeout)
    }

    /// One `URLSession` per timeout, shared by every client in the process, so all services reuse
    /// the same HTTP/2 connection pools (no per-client or per-request sessions, sockets or TLS
    /// handshakes). Sessions live for the whole process and are never invalidated.
    final class SessionPool: @unchecked Sendable {
        static let shared = SessionPool()
        private let lock = NSLock()
        private var sessions: [TimeInterval: URLSession] = [:]

        var count: Int { lock.withLock { sessions.count } }

        func session(timeout: TimeInterval) -> URLSession {
            lock.withLock {
                if let existing = sessions[timeout] { return existing }
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForRequest = timeout
                configuration.timeoutIntervalForResource = timeout * 2
                configuration.urlCache = nil
                configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
                configuration.httpMaximumConnectionsPerHost = 4
                configuration.httpAdditionalHeaders = [
                    "User-Agent": HTTPClient.userAgent,
                    "Accept-Language": "ro-RO,ro;q=0.9,en;q=0.5",
                    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,application/json;q=0.9,*/*;q=0.8",
                ]
                let session = URLSession(configuration: configuration, delegate: RedirectPolicy(), delegateQueue: nil)
                sessions[timeout] = session
                return session
            }
        }

        /// Identity check for tests.
        func isShared(_ session: URLSession, timeout: TimeInterval) -> Bool {
            lock.withLock { sessions[timeout] === session }
        }
    }

    /// Whether this client uses the process-wide session for its timeout (tests).
    func usesSharedSession(timeout: TimeInterval) -> Bool {
        SessionPool.shared.isShared(session, timeout: timeout)
    }

    /// Follows redirects without ever stepping down from https: an outlet that answers with an
    /// `http://` address is asked over https instead (App Transport Security refuses plain http).
    final class RedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            // stirileprotv.ro never leads to protv.md: the redirect is not followed and the request
            // fails with its 3xx code.
            guard !Self.leavesProTV(to: request.url, from: response.url) else { return completionHandler(nil) }
            completionHandler(Self.secured(request, from: response.url))
        }

        static func leavesProTV(to target: URL?, from origin: URL?) -> Bool {
            guard let target, ProTVArchiveService.isForeign(host: target.host()) else { return false }
            return !ProTVArchiveService.isForeign(host: origin?.host())
        }

        static func secured(_ request: URLRequest, from origin: URL?) -> URLRequest {
            guard origin?.scheme?.lowercased() == "https", let target = request.url, target.scheme?.lowercased() == "http",
                  var components = URLComponents(url: target, resolvingAgainstBaseURL: true) else { return request }
            components.scheme = "https"
            if components.port == 80 { components.port = nil }
            var secured = request
            secured.url = components.url ?? target
            return secured
        }
    }

    /// How a request treats caches.
    public enum FetchPolicy: Sendable, Equatable {
        /// Conditional GET with stored validators; no local cache (the session has none).
        case standard
        /// True force-refresh: bypasses every cache layer (local and intermediary), sends
        /// `Cache-Control: no-cache` + `Pragma: no-cache`, and ignores stored ETags.
        case forceRefresh
    }

    /// Builds the request; separated out so cache-bypass behaviour is unit-testable.
    public static func request(for url: URL, validators: HTTPValidators? = nil, policy: FetchPolicy = .standard) -> URLRequest {
        var request = URLRequest(url: url)
        // A story is opened from a page of the site.
        if ProTVEndpointClass.classify(url) == .articleReader { request.setValue("https://stirileprotv.ro/", forHTTPHeaderField: "Referer") }
        switch policy {
        case .standard:
            request.cachePolicy = .reloadIgnoringLocalCacheData
            if let etag = validators?.etag {
                request.setValue(etag, forHTTPHeaderField: "If-None-Match")
            }
            if let lastModified = validators?.lastModified {
                request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
            }
        case .forceRefresh:
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            request.setValue("no-cache, no-store, max-age=0", forHTTPHeaderField: "Cache-Control")
            request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        }
        return request
    }

    /// Every page request goes through the site's gate: none while the site asks for a browser check
    /// or wants a pause.
    private func send(_ request: URLRequest, to url: URL, forced: Bool = false) async throws -> (Data, HTTPURLResponse) {
        let sentAt = try await waitForTurn(url, forced: forced)
        let (data, response) = if let transport { try await transport(request) } else { try await session.data(for: request) }
        return (data, try await checked(response, from: url, sentAt: sentAt))
    }

    /// Returns when the request leaves.
    private func waitForTurn(_ url: URL, forced: Bool = false) async throws -> Date {
        guard await gate.admits(url, forced: forced, isHurried: isHurried) else {
            // Held back between two pauses too, while a first page finds out whether the site answers again.
            throw SiteGate.site(of: url) == SiteGate.protvSite ? HTTPError.paused(until: await gate.pausedUntil(url) ?? .now.addingTimeInterval(5)) : HTTPError.browserCheck
        }
        try Task.checkCancellation()
        let pause = await gate.reserveSlot(url, isHurried: isHurried)
        if pause > 0 {
            do {
                try await Task.sleep(for: .seconds(pause))
            } catch {
                await gate.releaseSlot(url)
                throw error
            }
        }
        if ProTVRequestPacer.held != url, ProTVEndpointClass.isCounted(url) { await gate.pacer(for: url, as: .now).pay() }
        return .now
    }

    private func checked(_ response: URLResponse, from url: URL, sentAt: Date) async throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw HTTPError.notHTTP }
        let isCheck = SiteGate.isBrowserCheck(http), isProTV = SiteGate.site(of: url) == SiteGate.protvSite
        if isProTV, isCheck || http.statusCode == 429 || http.statusCode == 503 {
            throw HTTPError.paused(until: await gate.recordRefusal(url, retryAfter: Self.retryAfter(http), sentAt: sentAt))
        }
        if isCheck {
            await gate.recordBrowserCheck(url, isRateLimit: http.statusCode == 429)
            throw HTTPError.browserCheck
        }
        // A page that is not there is an answer as well.
        if http.statusCode < 400 || (isProTV && [404, 410].contains(http.statusCode)) { await gate.recordAnswer(url, sentAt: sentAt) }
        return http
    }

    /// `Retry-After`, in seconds from now: the header holds seconds or a date.
    static func retryAfter(_ response: HTTPURLResponse, now: Date = .now) -> TimeInterval? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = TimeInterval(value) { return seconds >= 0 ? seconds : nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSince(now)) }
    }

    public func refusal(for url: URL) async -> String? { await gate.refusal(for: url) }

    public func get(_ url: URL, validators: HTTPValidators? = nil, policy: FetchPolicy = .standard) async throws -> Response {
        let request = Self.request(for: url, validators: validators, policy: policy)
        let (data, http) = try await send(request, to: url, forced: policy == .forceRefresh)
        if http.statusCode == 304 { return .notModified }
        guard (200..<300).contains(http.statusCode) else { throw HTTPError.status(http.statusCode) }
        let newValidators = HTTPValidators(
            etag: http.value(forHTTPHeaderField: "ETag"),
            lastModified: http.value(forHTTPHeaderField: "Last-Modified")
        )
        return .data(data, newValidators)
    }

    public func getData(_ url: URL, policy: FetchPolicy = .standard) async throws -> Data {
        switch try await get(url, policy: policy) {
        case .data(let data, _): data
        case .notModified: Data()
        }
    }

    /// GET with extra request headers (e.g. `Range` probes, `Referer` for video players).
    /// Accepts any 2xx, including 206 Partial Content.
    public func getData(_ url: URL, headers: [String: String]) async throws -> Data {
        var request = Self.request(for: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, http) = try await send(request, to: url)
        guard (200..<300).contains(http.statusCode) else { throw HTTPError.status(http.statusCode) }
        return data
    }

    /// The first `maxBytes` of a resource: a `Range` request, and on Apple platforms a streamed
    /// read that stops after `maxBytes` even when the server ignores `Range` and sends the whole
    /// file (so a probe never downloads a multi-megabyte sitemap).
    public func prefix(_ url: URL, maxBytes: Int) async throws -> Data {
        var request = Self.request(for: url)
        request.setValue("bytes=0-\(max(0, maxBytes - 1))", forHTTPHeaderField: "Range")
        #if canImport(Darwin)
        if transport == nil {
            let sentAt = try await waitForTurn(url)
            let (bytes, response) = try await session.bytes(for: request)
            let http = try await checked(response, from: url, sentAt: sentAt)
            guard (200..<300).contains(http.statusCode) else { throw HTTPError.status(http.statusCode) }
            var data = Data()
            data.reserveCapacity(maxBytes)
            for try await byte in bytes {
                data.append(byte)
                if data.count >= maxBytes { break }
            }
            bytes.task.cancel()
            return data
        }
        #endif
        let (data, http) = try await send(request, to: url)
        guard (200..<300).contains(http.statusCode) else { throw HTTPError.status(http.statusCode) }
        return data.prefix(maxBytes)
    }
}
