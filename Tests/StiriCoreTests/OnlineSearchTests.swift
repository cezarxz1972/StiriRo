import Foundation
import Synchronization
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StiriCore

@Suite("Online search")
struct OnlineSearchTests {
    static func feed(_ items: [(title: String, site: String, name: String)]) -> Data {
        let rows = items.enumerated().map { index, item in
            let link = "https://news.google.com/rss/articles/CBMi\(index)?oc=5"
            return """
            <item><title>\(item.title) - \(item.name)</title><link>\(link)</link><guid isPermaLink="false">CBMi\(index)</guid>\
            <pubDate>Thu, 24 Dec 2026 08:07:53 GMT</pubDate>\
            <description>&lt;a href="\(link)" target="_blank"&gt;\(item.title)&lt;/a&gt;&amp;nbsp;&amp;nbsp;&lt;font color="#6f6f6f"&gt;\(item.name)&lt;/font&gt;</description>\
            <source url="\(item.site)">\(item.name)</source></item>
            """
        }.joined()
        return Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><rss version=\"2.0\"><channel><title>x</title>\(rows)</channel></rss>".utf8)
    }

    static let sample = feed([
        ("Bugetul, retrimis în Parlament", "https://stirileprotv.ro", "Stirile ProTV"),
        ("Bugetul, retrimis în Parlament", "https://www.g4media.ro", "G4Media.ro"),
        ("Video - Bugetul retrimis in parlament!", "https://stirileprotv.ro", "Stirile ProTV"),
    ])

    /// Counts requests and answers with `body`.
    final class Site: Sendable {
        let requests = Mutex<[URL]>([])
        let body: @Sendable (URL) async throws -> Data
        init(_ body: @escaping @Sendable (URL) async throws -> Data = { _ in OnlineSearchTests.sample }) { self.body = body }
        var service: NewsSearchService {
            NewsSearchService(pacer: GoogleNewsPacer(scale: 0), retryPause: 0...0) { url in
                self.requests.withLock { $0.append(url) }
                return try await self.body(url)
            }
        }
        var count: Int { requests.withLock { $0.count } }
        var queries: [String] {
            requests.withLock { $0.map { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value ?? "" } }
        }
    }

    static func article(_ title: String, url: String, source: NewsSource) -> Article {
        Article(id: url, source: source, title: title, summary: "", url: URL(string: url)!, imageURL: nil, publishedAt: .now,
                category: .divers, rawCategory: nil, isNoise: false)
    }

    // MARK: Addresses

    @Test("Addresses carry site: only with an outlet, and escape everything special")
    func addresses() {
        #expect(NewsSearchURL.buildNewsSearchURL(query: "Nicușor  Dan ", sourceDomain: "stirileprotv.ro")?.absoluteString
            == "https://news.google.com/rss/search?q=site%3Astirileprotv.ro%20Nicu%C8%99or%20Dan&hl=ro&gl=RO&ceid=RO:ro")
        #expect(NewsSearchURL.buildNewsSearchURL(query: "a+b & c#d")?.absoluteString
            == "https://news.google.com/rss/search?q=a%2Bb%20%26%20c%23d&hl=ro&gl=RO&ceid=RO:ro")
        #expect(NewsSearchURL.buildBrowserSearchURL(query: "buget")?.absoluteString == "https://news.google.com/search?q=buget&hl=ro&gl=RO&ceid=RO:ro")
        #expect(NewsSearchURL.buildNewsSearchURL(query: "   ", sourceDomain: "digi24.ro") == nil)
        #expect(NewsSource.builtIn.map(NewsSearchURL.domain) == ["digi24.ro", "stirileprotv.ro", "observatornews.ro", "agerpres.ro", "kanald.ro", "hotnews.ro"])
    }

    @Test("Only an address outside Google is the outlet's page")
    func publisherPages() {
        for google in ["https://news.google.com/rss/articles/CBMi1", "https://consent.google.com/m?continue=x", "https://www.google.ro/", "about:blank"] {
            #expect(NewsSearchURL.publisherURL(URL(string: google)) == nil)
        }
        let page = URL(string: "https://stirileprotv.ro/stiri/actualitate/buget.html")
        #expect(NewsSearchURL.publisherURL(page) == page)
    }

    // MARK: Reading the feed

    @Test("Headlines lose the outlet's name, the outlet is recognised, repeated headlines are listed once")
    func parsing() throws {
        let results = try NewsSearchParser.results(from: Self.sample)
        #expect(results.map(\.title) == ["Bugetul, retrimis în Parlament", "Bugetul, retrimis în Parlament"])
        #expect(results.map(\.domain) == ["stirileprotv.ro", "g4media.ro"])
        #expect(results.first?.source == .protv)
        #expect(results.last?.sourceName == "G4Media.ro")
        #expect(results.first?.summary == nil)
        #expect(results.first?.published == VerifiedDate(date: Date(timeIntervalSince1970: 1_798_099_673), precision: .second))
    }

    @Test("Midnight in California, summer or winter, stands for a day without an hour", arguments: [
        ("Sun, 18 Jul 2021 07:00:00 GMT", DatePrecision.day), ("Thu, 31 Dec 2025 08:00:00 GMT", .day), ("Sun, 18 Jul 2021 08:00:00 GMT", .second),
    ])
    func dayOnly(text: String, precision: DatePrecision) throws {
        let feed = String(decoding: Self.sample, as: UTF8.self).replacing("Thu, 24 Dec 2026 08:07:53 GMT", with: text)
        #expect(try NewsSearchParser.results(from: Data(feed.utf8)).first?.published?.precision == precision)
    }

    @Test("Online results already saved are left out, by headline of the same outlet or by address")
    func duplicates() throws {
        let online = try NewsSearchParser.results(from: Self.sample)
        let saved = Self.article("BUGETUL retrimis în parlament", url: "https://stirileprotv.ro/buget.html", source: .protv)
        #expect(NewsSearchParser.excluding([saved], from: online).map(\.domain) == ["g4media.ro"])
        #expect(NewsSearchParser.excluding([], from: online).count == 2)
    }

    // MARK: Cache and failures

    @Test("The same search is answered from memory for two hours, per outlet")
    func cache() async throws {
        let site = Site(), service = site.service, start = Date.now
        _ = try await service.search("buget", sourceDomain: nil, now: start)
        _ = try await service.search(" buget ", sourceDomain: nil, now: start + 7199)
        #expect(site.count == 1)
        _ = try await service.search("buget", sourceDomain: "digi24.ro", now: start)
        #expect(site.queries == ["buget", "site:digi24.ro buget"])
        _ = try await service.search("buget", sourceDomain: nil, now: start + 7201)
        #expect(site.count == 3)
    }

    @Test("A second refusal is remembered while typing, and only an explicit retry asks again")
    func refusal() async throws {
        let isOpen = Mutex(false)
        let site = Site { _ in
            if isOpen.withLock({ $0 }) { return Self.sample }
            throw HTTPClient.HTTPError.status(429)
        }
        let service = site.service, start = Date.now
        await #expect(throws: NewsSearchFailure.blocked) { try await service.search("a b", sourceDomain: nil, now: start) }
        await #expect(throws: NewsSearchFailure.blocked) { try await service.search("a b c", sourceDomain: nil, now: start + 5) }
        #expect(site.count == 2, "the first search and its second try")
        isOpen.withLock { $0 = true }
        let results = try await service.search("a b", sourceDomain: nil, isExplicit: true, now: start + 6)
        #expect(results.count == 2)
    }

    @Test("A page instead of a feed is a refusal, a lost connection is a network failure")
    func failures() async {
        await #expect(throws: NewsSearchFailure.blocked) {
            try await Site { _ in Data("<!doctype html><title>Consent</title>".utf8) }.service.search("buget", sourceDomain: nil)
        }
        await #expect(throws: NewsSearchFailure.network) {
            try await Site { _ in throw URLError(.notConnectedToInternet) }.service.search("buget", sourceDomain: nil)
        }
        #expect(NewsSearchService.failure(for: HTTPClient.HTTPError.status(500)) == .server)
    }

    // MARK: Typing

    @MainActor
    private func settled(_ model: OnlineSearchModel) async throws {
        for _ in 0..<500 where model.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.isWorking)
    }

    @Test("Typing makes one request after the pause, for the last text")
    @MainActor
    func debounce() async throws {
        let site = Site()
        let model = OnlineSearchModel(service: site.service, debounce: .milliseconds(150)) { _ in [] }
        for text in ["bu", "bug", "buge", "buget"] { model.update(text: text) }
        #expect(model.isWorking)
        #expect(site.count == 0)
        try await settled(model)
        #expect(site.queries == ["buget"])
        #expect(model.online.count == 2)
        // The same search again, however it is asked, makes no request.
        model.update(text: "buget ")
        model.submit()
        #expect(!model.isWorking)
        #expect(site.count == 1)
    }

    @Test("Enter does not wait for the pause")
    @MainActor
    func enter() async throws {
        let site = Site()
        let model = OnlineSearchModel(service: site.service, debounce: .seconds(3600)) { _ in [] }
        model.update(text: "buget")
        model.submit()
        try await settled(model)
        #expect(site.queries == ["buget"])
    }

    @Test("Typing on cancels the request under way, and its answer never shows")
    @MainActor
    func cancellation() async throws {
        let cancelled = Mutex(false)
        let site = Site { url in
            guard url.absoluteString.contains("q=vechi") else { return Self.sample }
            do { try await Task.sleep(for: .seconds(30)) } catch {
                cancelled.withLock { $0 = true }
                throw error
            }
            return Self.feed([("Vechi", "https://a.ro", "A")])
        }
        let model = OnlineSearchModel(service: site.service, debounce: .zero) { _ in [] }
        model.update(text: "vechi")
        for _ in 0..<200 where site.count == 0 { try await Task.sleep(for: .milliseconds(10)) }
        model.update(text: "nou")
        try await settled(model)
        for _ in 0..<200 where !cancelled.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(cancelled.withLock { $0 })
        #expect(model.shown?.query == "nou")
        #expect(model.online.count == 2)
    }

    @Test("Changing the outlet searches at once, filters both lists and offers the search without it")
    @MainActor
    func outletFilter() async throws {
        let site = Site { url in url.absoluteString.contains("site%3A") ? Self.feed([]) : Self.sample }
        let asked = Mutex<[Set<NewsSource>]>([])
        let model = OnlineSearchModel(service: site.service, debounce: .zero) { query in
            asked.withLock { $0.append(query.sources) }
            return []
        }
        model.select(.protv)
        #expect(!model.isWorking, "an outlet alone is no search")
        model.update(text: "buget")
        try await settled(model)
        #expect(model.isEmptyAnswer)
        #expect(model.browserURL?.absoluteString.contains("q=site%3Astirileprotv.ro%20buget") == true)
        model.select(nil)
        try await settled(model)
        #expect(site.queries == ["site:stirileprotv.ro buget", "buget"])
        #expect(asked.withLock { $0 } == [[.protv], []])
        #expect(model.online.count == 2)
    }

    @Test("Local results stay when the online search fails, and clearing the text clears the page")
    @MainActor
    func failureKeepsLocal() async throws {
        let site = Site { _ in throw URLError(.timedOut) }
        let saved = Self.article("Buget", url: "https://hotnews.ro/buget", source: .hotnews)
        let model = OnlineSearchModel(service: site.service, debounce: .zero) { _ in [saved] }
        model.update(text: "buget")
        try await settled(model)
        #expect(model.local == [saved])
        #expect(model.failure == .network)
        #expect(!model.isEmptyAnswer)
        model.update(text: "")
        #expect(model.local.isEmpty)
        #expect(model.failure == nil)
        #expect(model.shown == nil)
    }
}
