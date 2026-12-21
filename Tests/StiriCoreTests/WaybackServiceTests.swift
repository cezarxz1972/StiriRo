import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import StiriCore

/// Records the requests it answers.
final class WaybackStub: @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [String: (Data, Int)] = [:]
    private(set) var requests: [URLRequest] = []
    var delay: Duration?
    var error: (any Error)?

    func route(_ url: String, _ body: String, status: Int = 200) {
        lock.withLock { routes[url] = (Data(body.utf8), status) }
    }

    var fetch: WaybackService.Fetch {
        { [weak self] request in
            guard let self else { throw CancellationError() }
            if let delay = self.delay { try await Task.sleep(for: delay) }
            if let error = self.error { throw error }
            return try self.lock.withLock {
                self.requests.append(request)
                guard let hit = self.routes[request.url!.absoluteString] else { throw URLError(.cannotFindHost) }
                return hit
            }
        }
    }
}

@Suite("Wayback Machine on demand: parsing, raw snapshot URLs, errors")
struct WaybackServiceTests {
    static let original = URL(string: "https://www.digi24.ro/stiri/actualitate/articol-sters-4076341?utm=x&a=b")!

    static let availableJSON = """
        {"url": "https://www.digi24.ro/stiri/actualitate/articol-sters-4076341?utm=x&a=b",
         "archived_snapshots": {"closest": {"status": "200", "available": true,
           "url": "http://web.archive.org/web/20231205143015/https://www.digi24.ro/stiri/actualitate/articol-sters-4076341",
           "timestamp": "20231205143015"}}}
        """

    @Test("Availability URL percent-encodes the whole article URL")
    func availabilityURL() {
        let url = WaybackService.availabilityURL(for: Self.original)
        #expect(url.absoluteString == "https://archive.org/wayback/available?url=https%3A%2F%2Fwww.digi24.ro%2Fstiri%2Factualitate%2Farticol-sters-4076341%3Futm%3Dx%26a%3Db")
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.count == 1)
        let diacritics = URL(string: "https://example.ro/%C8%99tiri")!
        #expect(WaybackService.availabilityURL(for: diacritics).absoluteString.hasSuffix("url=https%3A%2F%2Fexample.ro%2F%25C8%2599tiri"))
    }

    @Test("Timestamp YYYYMMDDhhmmss parses as an exact UTC date; malformed ones are rejected")
    func timestamps() {
        let date = WaybackService.date(fromTimestamp: "20231205143015")
        #expect(date == Date(timeIntervalSince1970: 1_701_786_615))
        #expect(WaybackService.dayText(date!) == "05 Dec 2023")
        // Bucharest is UTC+2: a capture at 23:30 UTC is already the next day there.
        #expect(WaybackService.dayText(WaybackService.date(fromTimestamp: "20231231233000")!) == "01 Ian 2024")
        for bad in ["", "2023120514301", "202312051430155", "2023120514301x", "20231305143015", "20230230120000", "20231205253015"] {
            #expect(WaybackService.date(fromTimestamp: bad) == nil, "\(bad)")
        }
    }

    @Test("available: true → snapshot (https), raw id_ URL keeps Wayback's toolbar out")
    func parseAvailable() throws {
        let snapshot = try #require(try WaybackService.parseAvailability(Data(Self.availableJSON.utf8), original: Self.original))
        #expect(snapshot.timestamp == "20231205143015")
        #expect(snapshot.status == 200)
        #expect(snapshot.snapshotURL.absoluteString == "https://web.archive.org/web/20231205143015/https://www.digi24.ro/stiri/actualitate/articol-sters-4076341")
        #expect(snapshot.rawURL.absoluteString == "https://web.archive.org/web/20231205143015id_/https://www.digi24.ro/stiri/actualitate/articol-sters-4076341")
        #expect(snapshot.dayText == "05 Dec 2023")
        #expect(WaybackService.rawSnapshotURL(timestamp: "20200101000000", original: URL(string: "https://a.ro/x?y=1")!).absoluteString
                == "https://web.archive.org/web/20200101000000id_/https://a.ro/x?y=1")
    }

    @Test("available: false, empty snapshots or an archived error page → nil; garbage → invalidResponse")
    func parseUnavailable() throws {
        let cases = [
            #"{"url": "x", "archived_snapshots": {}}"#,
            #"{"url": "x", "archived_snapshots": {"closest": {"available": false, "url": "http://web.archive.org/web/1/x", "timestamp": "20231205143015", "status": "200"}}}"#,
            #"{"url": "x", "archived_snapshots": {"closest": {"available": true, "url": "http://web.archive.org/web/20231205143015/x", "timestamp": "20231205143015", "status": "404"}}}"#,
            #"{"url": "x", "archived_snapshots": {"closest": {"available": true, "url": "http://web.archive.org/web/2023/x", "timestamp": "2023", "status": "200"}}}"#,
        ]
        for json in cases {
            #expect(try WaybackService.parseAvailability(Data(json.utf8), original: Self.original) == nil, "\(json)")
        }
        #expect(throws: WaybackService.Failure.invalidResponse) {
            try WaybackService.parseAvailability(Data("<html>rate limited</html>".utf8), original: Self.original)
        }
    }

    @Test("closestSnapshot: one GET with the clean User-Agent and the 6 s timeout")
    func lookup() async throws {
        let stub = WaybackStub()
        stub.route(WaybackService.availabilityURL(for: Self.original).absoluteString, Self.availableJSON)
        let service = WaybackService(fetch: stub.fetch)
        let snapshot = try await service.closestSnapshot(for: Self.original)
        #expect(snapshot?.timestamp == "20231205143015")
        #expect(stub.requests.count == 1)
        let request = try #require(stub.requests.first)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == WaybackService.userAgent)
        #expect(request.timeoutInterval == 6)
        #expect(!WaybackService.userAgent.contains("Safari"))
    }

    @Test("Errors: HTTP status, unreachable, strict timeout")
    func errors() async {
        let stub = WaybackStub()
        stub.route(WaybackService.availabilityURL(for: Self.original).absoluteString, "busy", status: 503)
        let service = WaybackService(fetch: stub.fetch)
        await #expect(throws: WaybackService.Failure.status(503)) { try await service.closestSnapshot(for: Self.original) }

        let offline = WaybackStub()
        offline.error = URLError(.notConnectedToInternet)
        await #expect {
            try await WaybackService(fetch: offline.fetch).closestSnapshot(for: Self.original)
        } throws: { error in
            if case .unreachable = error as? WaybackService.Failure { return true }
            return false
        }

        let slow = WaybackStub()
        slow.delay = .seconds(30)
        let started = ContinuousClock.now
        await #expect(throws: WaybackService.Failure.timedOut) {
            try await WaybackService(fetch: slow.fetch).closestSnapshot(for: Self.original)
        }
        #expect(ContinuousClock.now - started < .seconds(9))
    }

    @Test("Archived copy: extracted from the raw id_ capture; an empty capture is notReadable")
    func archivedContent() async throws {
        let snapshot = try #require(try WaybackService.parseAvailability(Data(Self.availableJSON.utf8), original: Self.original))
        let paragraphs = (1...6).map { "<p>Paragraful \($0) al articolului șters de pe site, păstrat de arhivă, cu destul text pentru extragere și pentru a fi citit în Reader fără probleme.</p>" }
        let html = "<html><head><title>Articol șters</title><meta property=\"og:title\" content=\"Articol șters de pe Digi24\"></head><body><article><h1>Articol șters de pe Digi24</h1>\(paragraphs.joined())</article></body></html>"
        let stub = WaybackStub()
        stub.route(snapshot.rawURL.absoluteString, html)
        let service = WaybackService(fetch: stub.fetch)
        let content = try await service.archivedContent(of: snapshot)
        #expect(content.method != .feedSummary)
        #expect(content.title.contains("Articol șters"))
        #expect(content.blocks.count >= 3)
        #expect(stub.requests.first?.url == snapshot.rawURL)
        #expect(stub.requests.first?.url?.absoluteString.contains("id_/") == true)

        let empty = WaybackStub()
        empty.route(snapshot.rawURL.absoluteString, "<html><body><div>Pagina nu există</div></body></html>")
        await #expect(throws: WaybackService.Failure.notReadable) {
            try await WaybackService(fetch: empty.fetch).archivedContent(of: snapshot)
        }
    }
}
