import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Raised instead of a request while an outlet's circuit is open.
public struct CircuitOpenError: Error, LocalizedError, Sendable {
    public let retryAt: Date

    public init(retryAt: Date) { self.retryAt = retryAt }

    public var errorDescription: String? { "Pauză scurtă după erori repetate" }
}

/// Per-host circuit breaker: after `threshold` consecutive transient failures (5xx, timeouts,
/// dropped connections) an outlet is left alone for a cooldown that doubles with every further
/// failure, then one attempt is let through (half-open). Any answer closes the circuit. Holds a few
/// bytes per host and uses no timer: the cooldown is only compared with the clock on a request.
/// On stirileprotv.ro each kind of page has a circuit of its own, open for 90 seconds at most.
public actor SourceCircuitBreaker {
    public static let shared = SourceCircuitBreaker()

    private struct Entry {
        var failures = 0
        var openUntil: Date?
    }

    private let threshold: Int
    private let baseCooldown: TimeInterval
    private let maxCooldown: TimeInterval
    private var entries: [String: Entry] = [:]

    public init(threshold: Int = 3, baseCooldown: TimeInterval = 60, maxCooldown: TimeInterval = 15 * 60) {
        self.threshold = max(1, threshold)
        self.baseCooldown = baseCooldown
        self.maxCooldown = maxCooldown
    }

    /// What an address is counted under.
    static func key(_ url: URL) -> String {
        SiteGate.site(of: url) == SiteGate.protvSite ? SiteGate.lane(of: url) : url.host()?.lowercased() ?? ""
    }

    /// When requests to `host` may start again; nil when they may start now.
    public func blockedUntil(_ host: String, now: Date = .now) -> Date? {
        guard let until = entries[host]?.openUntil, until > now else { return nil }
        return until
    }

    public func recordSuccess(_ host: String) { entries[host] = nil }

    public func recordFailure(_ host: String, now: Date = .now) {
        var entry = entries[host] ?? Entry()
        entry.failures += 1
        if entry.failures >= threshold {
            let doublings = min(entry.failures - threshold, 10)
            let longest = host.hasPrefix(SiteGate.protvSite + "/") ? min(maxCooldown, SiteGate.shortPauses.last ?? maxCooldown) : maxCooldown
            entry.openUntil = now.addingTimeInterval(min(longest, baseCooldown * pow(2, Double(doublings))))
        }
        entries[host] = entry
    }
}

/// What kind of failure an error is, for retries, the circuit breaker and diagnostics.
public enum FetchFailureKind: Sendable, Equatable {
    /// The caller stopped the request: says nothing about the outlet.
    case cancelled
    /// The Mac is offline: retrying or blaming the outlet is pointless.
    case offline
    /// Worth one retry: 5xx, 408, 429, timeout, dropped connection.
    case transient
    /// The site asks for a check in a browser: not retried here, tried again after `SiteGate`'s pause.
    case browserCheck
    /// stirileprotv.ro holds this kind of page back for a moment (`SiteGate`): neither retried here
    /// nor counted against the outlet.
    case paused
    /// A definite answer (403, 404, bad TLS…).
    case permanent

    public init(_ error: any Error) {
        if error is CancellationError {
            self = .cancelled
            return
        }
        if case HTTPClient.HTTPError.browserCheck = error {
            self = .browserCheck
            return
        }
        if case HTTPClient.HTTPError.paused = error {
            self = .paused
            return
        }
        if case HTTPClient.HTTPError.status(let code) = error {
            self = code >= 500 || code == 408 || code == 429 ? .transient : .permanent
            return
        }
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else {
            self = .permanent
            return
        }
        switch nsError.code {
        case NSURLErrorCancelled: self = .cancelled
        case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff: self = .offline
        case NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed,
             NSURLErrorBadServerResponse:
            self = .transient
        default: self = .permanent
        }
    }
}

extension HTTPClient {
    /// The host refuses or does not answer (403, 429, 5xx, timeout), as opposed to one missing page:
    /// asking it for the next picture right away is pointless.
    static func isRefusal(_ error: any Error) -> Bool {
        if case HTTPError.status(let code) = error, code == 401 || code == 403 { return true }
        return FetchFailureKind(error) == .transient
    }
}

/// `HTTPFetching` with one jittered retry on a transient failure and the per-host circuit breaker.
/// A forced refresh (⌘R) always reaches the outlet, whatever the breaker says. Each request waits
/// only for itself, so a struggling outlet never delays its siblings.
public struct ResilientFetcher: HTTPFetching {
    private let client: any HTTPFetching
    private let breaker: SourceCircuitBreaker
    /// Bounds of the random pause before the retry, in milliseconds.
    private let backoff: ClosedRange<Int>

    public init(_ client: any HTTPFetching, breaker: SourceCircuitBreaker = .shared, backoff: ClosedRange<Int> = 250...700) {
        self.client = client
        self.breaker = breaker
        self.backoff = backoff
    }

    public func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
        let host = SourceCircuitBreaker.key(url)
        if policy != .forceRefresh, let until = await breaker.blockedUntil(host) { throw CircuitOpenError(retryAt: until) }
        do {
            return try await attempt(url, host: host, validators: validators, policy: policy)
        } catch {
            guard FetchFailureKind(error) == .transient, !Task.isCancelled else { throw error }
            try await Task.sleep(for: .milliseconds(Int.random(in: backoff)))
            do {
                return try await attempt(url, host: host, validators: validators, policy: policy)
            } catch {
                if FetchFailureKind(error) == .transient { await breaker.recordFailure(host) }
                throw error
            }
        }
    }

    public func prefix(_ url: URL, maxBytes: Int) async throws -> Data { try await client.prefix(url, maxBytes: maxBytes) }

    private func attempt(_ url: URL, host: String, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws
        -> HTTPClient.Response {
        do {
            let response = try await client.get(url, validators: validators, policy: policy)
            await breaker.recordSuccess(host)
            return response
        } catch {
            // A 403 / 404 is still an answer: the outlet is up.
            if case HTTPClient.HTTPError.status = error, FetchFailureKind(error) == .permanent { await breaker.recordSuccess(host) }
            throw error
        }
    }
}
