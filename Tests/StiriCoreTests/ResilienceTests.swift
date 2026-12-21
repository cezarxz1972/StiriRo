import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import StiriCore

/// Answers each request from a script and records what it was asked.
private actor ScriptedClient: HTTPFetching {
    enum Step: Sendable {
        case ok(String, etag: String?)
        case notModified
        case status(Int)
        case urlError(Int)
        case cancelled
    }

    private var steps: [Step]
    private(set) var requests: [(url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy)] = []

    init(_ steps: [Step]) { self.steps = steps }

    var count: Int { requests.count }

    func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
        requests.append((url, validators, policy))
        // The last step repeats.
        let step = steps.count > 1 ? steps.removeFirst() : steps[0]
        switch step {
        case .ok(let body, let etag): return .data(Data(body.utf8), HTTPValidators(etag: etag, lastModified: nil))
        case .notModified: return .notModified
        case .status(let code): throw HTTPClient.HTTPError.status(code)
        case .urlError(let code): throw NSError(domain: NSURLErrorDomain, code: code)
        case .cancelled: throw CancellationError()
        }
    }
}

private let page = URL(string: "https://exemplu.ro/feed")!
private func fetcher(_ client: ScriptedClient, _ breaker: SourceCircuitBreaker = SourceCircuitBreaker()) -> ResilientFetcher {
    ResilientFetcher(client, breaker: breaker, backoff: 0...1)
}

@Suite("Retry and circuit breaker")
struct ResilientFetcherTests {
    @Test("One retry recovers from a 5xx, a timeout and a dropped connection", arguments: [
        ScriptedClient.Step.status(503), .urlError(NSURLErrorTimedOut), .urlError(NSURLErrorNetworkConnectionLost),
    ])
    fileprivate func retryRecovers(first: ScriptedClient.Step) async {
        let client = ScriptedClient([first, .ok("bun", etag: nil)])
        guard case .data(let data, _, _) = await FetchOutcome.attempt(fetcher(client), page) else {
            Issue.record("the retry should have succeeded")
            return
        }
        #expect(data == Data("bun".utf8))
        #expect(await client.count == 2)
    }

    @Test("At most one retry; definite answers and offline are not retried", arguments: [
        (ScriptedClient.Step.status(500), 2, "HTTP 500"), (.status(403), 1, "HTTP 403"), (.status(404), 1, "HTTP 404"),
        (.urlError(NSURLErrorTimedOut), 2, "Timeout"), (.urlError(NSURLErrorNotConnectedToInternet), 1, "Fără conexiune"),
    ])
    fileprivate func attempts(step: ScriptedClient.Step, expected: Int, reason: String) async {
        let client = ScriptedClient([step])
        guard case .failed(_, let message) = await FetchOutcome.attempt(fetcher(client), page) else {
            Issue.record("should fail")
            return
        }
        #expect(message == reason)
        #expect(await client.count == expected)
    }

    @Test("Three failed requests open the circuit; a forced refresh still goes through; success closes it")
    func circuit() async {
        let breaker = SourceCircuitBreaker()
        let client = ScriptedClient([.status(502)])
        for _ in 0..<3 { _ = await FetchOutcome.attempt(fetcher(client, breaker), page) }
        #expect(await client.count == 6)
        _ = await FetchOutcome.attempt(fetcher(client, breaker), page)
        #expect(await client.count == 6, "an open circuit sends nothing")
        let healthy = ScriptedClient([.ok("bun", etag: nil)])
        _ = await FetchOutcome.attempt(fetcher(healthy, breaker), page, policy: .forceRefresh)
        #expect(await healthy.count == 1)
        #expect(await breaker.blockedUntil("exemplu.ro") == nil)
    }

    @Test("Cooldown doubles, is capped, and concerns only its own host")
    func cooldown() async {
        let breaker = SourceCircuitBreaker(threshold: 3, baseCooldown: 60, maxCooldown: 600)
        let now = Date(timeIntervalSince1970: 1_000_000)
        for _ in 0..<2 { await breaker.recordFailure("a.ro", now: now) }
        #expect(await breaker.blockedUntil("a.ro", now: now) == nil)
        await breaker.recordFailure("a.ro", now: now)
        #expect(await breaker.blockedUntil("a.ro", now: now) == now.addingTimeInterval(60))
        #expect(await breaker.blockedUntil("a.ro", now: now.addingTimeInterval(61)) == nil, "half-open after the cooldown")
        #expect(await breaker.blockedUntil("b.ro", now: now) == nil)
        await breaker.recordFailure("a.ro", now: now)
        #expect(await breaker.blockedUntil("a.ro", now: now) == now.addingTimeInterval(120))
        for _ in 0..<8 { await breaker.recordFailure("a.ro", now: now) }
        #expect(await breaker.blockedUntil("a.ro", now: now) == now.addingTimeInterval(600))
        await breaker.recordSuccess("a.ro")
        #expect(await breaker.blockedUntil("a.ro", now: now) == nil)
    }

    @Test("Cancelled, offline and 4xx requests never count against an outlet")
    func neutralFailures() async {
        let breaker = SourceCircuitBreaker(threshold: 1)
        for step in [ScriptedClient.Step.cancelled, .urlError(NSURLErrorCancelled), .urlError(NSURLErrorNotConnectedToInternet), .status(403)] {
            _ = await FetchOutcome.attempt(fetcher(ScriptedClient([step]), breaker), page)
        }
        #expect(await breaker.blockedUntil("exemplu.ro") == nil)
    }

    @Test("Redirects never step down from https")
    func redirects() throws {
        let http = URLRequest(url: try #require(URL(string: "http://exemplu.ro/a?b=1")))
        #expect(HTTPClient.RedirectPolicy.secured(http, from: page).url?.absoluteString == "https://exemplu.ro/a?b=1")
        #expect(HTTPClient.RedirectPolicy.secured(http, from: URL(string: "http://exemplu.ro")).url?.scheme == "http")
    }
}

@Suite("Cancelled refreshes")
struct CancelledRefreshTests {
    @Test("A cancelled request is neither an error state nor a health record")
    func cancelledFeed() async {
        let health = SourceHealthTracker()
        let service = FeedService(client: ScriptedClient([.urlError(NSURLErrorCancelled)]), health: health)
        let snapshot = await service.refresh(validators: [:], sources: [.digi24, .agerpres])
        for source in [NewsSource.digi24, .agerpres] {
            guard case .cancelled = snapshot.results[source] else {
                Issue.record("\(source.rawValue) should be cancelled, not failed")
                continue
            }
            #expect(snapshot.health[source] == nil)
        }
        #expect(await health.reports().allSatisfy { $0.channels.isEmpty })
    }

    @Test("One outlet's failure never touches its siblings")
    func siblings() async throws {
        let feed = try Fixture.string("feed_digi.xml")
        struct Client: HTTPFetching {
            let feed: String
            func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
                guard url.host()?.contains("digi24") == true else { throw URLError(.timedOut) }
                return .data(Data(feed.utf8), HTTPValidators())
            }
        }
        let snapshot = await FeedService(client: Client(feed: feed), health: SourceHealthTracker()).refresh(validators: [:], sources: [.digi24, .protv])
        guard case .fresh(let articles) = snapshot.results[.digi24] else {
            Issue.record("Digi24 should be fresh")
            return
        }
        #expect(!articles.isEmpty)
        guard case .failed(let reason) = snapshot.results[.protv] else {
            Issue.record("ProTV should have failed")
            return
        }
        #expect(reason.contains("Timeout"))
    }
}

@Suite("Conditional requests")
struct ConditionalRequestTests {
    @Test("v9 table: validators per URL, legacy feed validators moved over, old rows pruned")
    func table() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "validators-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let store = try ArticleStore(fileURL: url)
            await store.rewind(legacy: #"{"digi24":{"etag":"\"abc\"","lastModified":"Mon"}}"#)
        }
        let store = try ArticleStore(fileURL: url)
        #expect(await store.validators()[.digi24] == HTTPValidators(etag: "\"abc\"", lastModified: "Mon"))
        let now = Date.now
        await store.storeHTTPValidators([page: HTTPValidators(etag: "1", lastModified: nil)], now: now.addingTimeInterval(-40 * 24 * 3600))
        #expect(await store.httpValidators(for: [page])[page]?.etag == "1")
        await store.pruneHTTPValidators(now: now)
        #expect(await store.httpValidators(for: [page]).isEmpty)
        #expect(await store.validators()[.digi24] != nil)
        await store.storeHTTPValidators([page: HTTPValidators(etag: "2", lastModified: nil)])
        await store.storeHTTPValidators([page: HTTPValidators()])
        #expect(await store.httpValidators(for: [page]).isEmpty, "an outlet that stops sending validators is asked plainly")
    }

    @Test("A homepage is revalidated only when its last result is known; 304 is healthy; ⌘R is unconditional")
    func homepage() async throws {
        let html = try Fixture.string("home_agerpres.html")
        let client = ScriptedClient([.ok(html, etag: "\"v1\""), .notModified, .ok(html, etag: "\"v2\"")])
        let health = SourceHealthTracker()
        let service = FeedService(client: client, health: health)
        guard case .fresh = await service.refresh(validators: [:], sources: [.agerpres]).results[.agerpres] else {
            Issue.record("first pass should be fresh")
            return
        }
        let second = await service.refresh(validators: [:], sources: [.agerpres])
        guard case .notModified = second.results[.agerpres] else {
            Issue.record("304 should be reported as unchanged")
            return
        }
        #expect(second.health[.agerpres]?.httpStatus == 304)
        #expect(second.health[.agerpres]?.error == nil)
        #expect(second.health[.agerpres]?.endpoint.contains("304 Neschimbat") == true)
        #expect(second.homepageSlugs[.agerpres]?.isEmpty == false, "prominence order is kept on a 304")
        _ = await service.refresh(validators: [:], policy: .forceRefresh, sources: [.agerpres])
        let sent = await client.requests
        #expect(sent.map(\.validators?.etag) == [nil, "\"v1\"", nil])
    }

    @Test("Latest: an unchanged feed keeps its items without parsing; ⌘R asks for everything")
    func latest() async throws {
        let client = ScriptedClient([.ok(try Fixture.string("feed_hotnews.xml"), etag: "\"x\""), .notModified])
        let memo = LatestLayerMemo()
        let request = LatestWireService.LayerRequest(client: client, policy: .standard, memo: memo)
        let first = await LatestWireService.fetchRSS(source: .hotnews, request: request)
        let second = await LatestWireService.fetchRSS(source: .hotnews, request: request)
        #expect(first.succeeded)
        #expect(second.succeeded)
        #expect(second.status == 304)
        #expect(second.candidates?.map(\.article.id) == first.candidates?.map(\.article.id))
        var forced = request
        forced.policy = .forceRefresh
        _ = await LatestWireService.fetchRSS(source: .hotnews, request: forced)
        #expect(await client.requests.map(\.validators?.etag) == [nil, "\"x\"", nil])
    }

    @Test("Latest: a listing page that hangs never discards the feed that arrived")
    func slowLayer() async throws {
        struct Client: HTTPFetching {
            let feed: String
            func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
                if url == NewsSource.digi24.homepageURL { try await Task.sleep(for: .seconds(20)) }
                return .data(Data(feed.utf8), HTTPValidators())
            }
        }
        let request = LatestWireService.LayerRequest(client: Client(feed: try Fixture.string("feed_digi.xml")), timeout: .milliseconds(300))
        let candidates = await LatestWireService.fetch(source: .digi24, request: request, health: nil)
        #expect(candidates?.isEmpty == false)
    }
}

extension ArticleStore {
    /// Puts the store back at v8 with the feed validators of the old `meta` JSON.
    fileprivate func rewind(legacy: String) {
        try? db.execute("DROP TABLE http_validators")
        try? db.execute("INSERT OR REPLACE INTO meta (key, value) VALUES ('validators', ?)", [.blob(Data(legacy.utf8))])
        try? db.execute("PRAGMA user_version = 8")
    }
}
