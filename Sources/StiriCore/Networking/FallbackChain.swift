import Foundation

/// Anything that can perform a GET like `HTTPClient` (a stub in tests).
public protocol HTTPFetching: Sendable {
    func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response
    /// The first `maxBytes` of a resource (cheap probes of large sitemaps).
    func prefix(_ url: URL, maxBytes: Int) async throws -> Data
    /// A GET that gives up after `limit`. A reader that keeps a pace does not count the wait for its
    /// turn: a site that is slow and one that must be left alone for a minute are not the same thing.
    func get(_ url: URL, within limit: Duration) async throws -> HTTPClient.Response
    /// About how long before a request for this address may start.
    func expectedWait(for url: URL) async -> TimeInterval
    /// Why this site is not asked at all for now ("site-ul cere o verificare în browser…"), nil when it is.
    func refusal(for url: URL) async -> String?
}

extension HTTPClient: HTTPFetching {}

extension HTTPFetching {
    public func get(_ url: URL, within limit: Duration) async throws -> HTTPClient.Response {
        try await withThrowingTaskGroup(of: HTTPClient.Response.self) { group in
            group.addTask { try await self.get(url, validators: nil, policy: .standard) }
            group.addTask {
                try await Task.sleep(for: limit)
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    public func expectedWait(for url: URL) async -> TimeInterval { 0 }

    public func refusal(for url: URL) async -> String? { nil }

    /// Default: the whole body, cut (stubs and simple clients).
    public func prefix(_ url: URL, maxBytes: Int) async throws -> Data {
        try await data(from: url).prefix(maxBytes)
    }

    public func data(from url: URL, within limit: Duration) async throws -> Data {
        switch try await get(url, within: limit) {
        case .data(let data, _): data
        case .notModified: Data()
        }
    }

    /// Body of a GET (empty on 304).
    public func data(from url: URL, policy: HTTPClient.FetchPolicy = .standard) async throws -> Data {
        switch try await get(url, validators: nil, policy: policy) {
        case .data(let data, _): data
        case .notModified: Data()
        }
    }
}

/// Outcome of one HTTP attempt, with the status code kept for diagnostics.
public enum FetchOutcome: Sendable {
    case data(Data, HTTPValidators, status: Int)
    case notModified
    case failed(status: Int?, reason: String)

    public static func attempt(_ client: any HTTPFetching, _ url: URL, validators: HTTPValidators? = nil,
                               policy: HTTPClient.FetchPolicy = .standard) async -> FetchOutcome {
        await outcome { try await client.get(url, validators: validators, policy: policy) }
    }

    /// The same, given up after `limit` (`HTTPFetching.get(_:within:)`).
    public static func attempt(_ client: any HTTPFetching, _ url: URL, within limit: Duration) async -> FetchOutcome {
        await outcome { try await client.get(url, within: limit) }
    }

    private static func outcome(_ request: () async throws -> HTTPClient.Response) async -> FetchOutcome {
        do {
            switch try await request() {
            case .notModified: return .notModified
            case .data(let data, let validators): return .data(data, validators, status: 200)
            }
        } catch HTTPClient.HTTPError.status(let code) {
            return .failed(status: code, reason: "HTTP \(code)")
        } catch HTTPClient.HTTPError.browserCheck {
            return .failed(status: 403, reason: HTTPClient.HTTPError.browserCheckReason)
        } catch {
            if FetchFailureKind(error) == .cancelled { return .failed(status: nil, reason: cancelledReason) }
            return .failed(status: nil, reason: FetchOutcome.describe(error))
        }
    }

    /// Reason of a request its caller stopped. It is not a fault of the outlet, so it never becomes
    /// an error state (see `SourceFetchResult.cancelled`).
    public static let cancelledReason = "Anulat"

    /// Short Romanian reason for a transport error (timeouts, DNS, offline).
    static func describe(_ error: any Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorTimedOut: return "Timeout"
            case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed: return "Fără conexiune"
            case NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost: return "Conexiune întreruptă"
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return "Domeniu negăsit (DNS)"
            case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted: return "Conexiune securizată eșuată"
            default: break
            }
        }
        return error.localizedDescription
    }
}

/// One step of an ordered fallback chain.
public struct FallbackStep<Item: Sendable>: Sendable {
    public enum Input: Sendable {
        case url(URL)
        /// Data already downloaded by another part of the refresh (e.g. the homepage).
        case data(Data, status: Int)
        /// The upstream download failed; recorded, then skipped.
        case unavailable(status: Int?, reason: String)
    }

    public var label: String
    public var input: Input
    public var strategy: SourceStrategy
    public var parse: @Sendable (Data) -> [Item]

    public init(_ label: String, _ input: Input, strategy: SourceStrategy, parse: @escaping @Sendable (Data) -> [Item]) {
        self.label = label
        self.input = input
        self.strategy = strategy
        self.parse = parse
    }
}

public struct FallbackResult<Item: Sendable>: Sendable {
    public var items: [Item]
    public var health: SourceHealthSnapshot
}

/// Tries each step in order until one yields items. An HTTP error (403/404/5xx), a transport
/// failure or a page whose parser finds nothing moves on to the next step; the outcome is
/// summarised as a `SourceHealthSnapshot` (strategy of the winning step, first failure reason).
public enum FallbackChain {
    public static func run<Item: Sendable>(
        source: NewsSource,
        channel: SourceChannel,
        steps: [FallbackStep<Item>],
        client: any HTTPFetching,
        policy: HTTPClient.FetchPolicy = .standard,
        now: @Sendable () -> Date = { .now }
    ) async -> FallbackResult<Item> {
        var firstFailure: String?
        var lastStatus: Int?
        for step in steps {
            if Task.isCancelled { break }
            let data: Data
            let status: Int
            switch step.input {
            case .data(let given, let givenStatus):
                data = given
                status = givenStatus
            case .unavailable(let failedStatus, let reason):
                lastStatus = failedStatus ?? lastStatus
                firstFailure = firstFailure ?? "\(step.label): \(reason)"
                continue
            case .url(let url):
                switch await FetchOutcome.attempt(client, url, policy: policy) {
                case .data(let body, _, let code):
                    data = body
                    status = code
                case .notModified:
                    data = Data()
                    status = 304
                case .failed(let failedStatus, let reason):
                    lastStatus = failedStatus ?? lastStatus
                    firstFailure = firstFailure ?? "\(step.label): \(reason)"
                    continue
                }
            }
            lastStatus = status
            let items = data.isEmpty ? [] : step.parse(data)
            if items.isEmpty {
                firstFailure = firstFailure ?? "\(step.label): nicio știre găsită"
                continue
            }
            let health = SourceHealthSnapshot(
                source: source, channel: channel, checkedAt: now(), httpStatus: status, itemCount: items.count,
                strategy: step.strategy, endpoint: step.label, error: step.strategy == .primary ? nil : firstFailure
            )
            return FallbackResult(items: items, health: health)
        }
        let health = SourceHealthSnapshot(
            source: source, channel: channel, checkedAt: now(), httpStatus: lastStatus, itemCount: 0,
            strategy: steps.last?.strategy ?? .primary, endpoint: steps.last?.label ?? "—",
            error: firstFailure ?? "Nicio sursă disponibilă"
        )
        return FallbackResult(items: [], health: health)
    }
}
