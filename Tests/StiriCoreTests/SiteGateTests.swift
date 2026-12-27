import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import StiriCore

@Suite("Sites that ask for a browser check")
struct SiteGateTests {
    private let page = URL(string: "https://agerpres.ro/politic")!
    private let photo = URL(string: "https://foto.agerpres.ro/storage/1.jpg")!
    private let other = URL(string: "https://www.digi24.ro/rss")!
    private let start = Date(timeIntervalSince1970: 1_798_000_000)

    @Test("Only Cloudflare's challenge header counts, not every 403")
    func detection() throws {
        let challenge = try #require(HTTPURLResponse(url: page, statusCode: 403, httpVersion: nil, headerFields: ["cf-mitigated": "challenge"]))
        let forbidden = try #require(HTTPURLResponse(url: page, statusCode: 403, httpVersion: nil, headerFields: ["server": "cloudflare"]))
        #expect(SiteGate.isBrowserCheck(challenge))
        #expect(!SiteGate.isBrowserCheck(forbidden))
    }

    @Test("A check stops the whole site, pictures included, and no other site")
    func blocksSite() async {
        let gate = SiteGate(baseCooldown: 1800)
        await gate.recordBrowserCheck(page, now: start)
        #expect(await !gate.admits(page, now: start + 10))
        #expect(await gate.isBlocked(photo))
        #expect(await gate.admits(other, now: start + 10))
        #expect(await !gate.isBlocked(other))
    }

    @Test("After the pause one trial goes through; another refusal doubles the pause; an answer ends it")
    func cooldown() async {
        let gate = SiteGate(baseCooldown: 1800)
        await gate.recordBrowserCheck(page, now: start)
        // A request sent with the first one is the same refusal.
        await gate.recordBrowserCheck(page, now: start + 1)
        #expect(await gate.admits(page, now: start + 1801))
        // The feed and Latest ask at the same moment: one trial.
        #expect(await gate.admits(page, now: start + 1802))
        #expect(await !gate.admits(page, now: start + 1810))
        await gate.recordBrowserCheck(page, now: start + 1803)
        #expect(await !gate.admits(page, now: start + 1803 + 3500))
        #expect(await gate.admits(page, now: start + 1803 + 3601))
        await gate.recordAnswer(page)
        #expect(await gate.admits(page, now: start + 1803 + 3602))
        #expect(await !gate.isBlocked(photo))
    }

    @Test("⌘R may try a blocked site once a minute")
    func forced() async {
        let gate = SiteGate(baseCooldown: 1800)
        await gate.recordBrowserCheck(page, now: start)
        #expect(await gate.admits(page, forced: true, now: start + 5))
        #expect(await gate.admits(page, forced: true, now: start + 6))
        #expect(await !gate.admits(page, forced: true, now: start + 20))
        #expect(await gate.admits(page, forced: true, now: start + 70))
    }

    @Test("Another network starts fresh")
    func networkChange() async {
        let gate = SiteGate(baseCooldown: 1800)
        await gate.recordBrowserCheck(page, now: start)
        await gate.networkChanged()
        #expect(await gate.admits(page, now: start + 5))
        #expect(await !gate.isBlocked(photo))
    }

    @Test("Agerpres pages are one second apart, as its robots.txt asks; other sites do not wait")
    func crawlDelay() async {
        let gate = SiteGate()
        #expect(await gate.reserveSlot(page, now: start) == 0)
        #expect(await gate.reserveSlot(page, now: start) == 1)
        #expect(await gate.reserveSlot(page, now: start) == 2)
        await gate.releaseSlot(page)
        #expect(await gate.reserveSlot(page, now: start) == 3)
        #expect(await gate.reserveSlot(page, now: start + 60) == 0)
        #expect(await gate.reserveSlot(other, now: start) == 0)
        #expect(await gate.reserveSlot(other, now: start) == 0)
    }

    @Test("No site gets its pages in one rush, and the story just opened does not queue")
    func rush() async {
        let gate = SiteGate()
        var sent: [TimeInterval] = []
        for _ in 0..<60 { sent.append(await gate.reserveSlot(other, now: start)) }
        #expect(sent[..<8].allSatisfy { $0 == 0 } && sent[8] == 0.25)
        func most(in window: TimeInterval) -> Int { sent.map { from in sent.count { $0 >= from && $0 < from + window } }.max() ?? 0 }
        #expect(most(in: 2) <= 16 && most(in: 10) <= 48)
        #expect(await gate.reserveSlot(other, isHurried: true, now: start) == 0)
        // Pages that are no longer wanted (the list was scrolled past them) leave their turns.
        for _ in 0..<61 { await gate.releaseSlot(other) }
        #expect(await gate.reserveSlot(other, now: start) == 0)
        for _ in 0..<60 { _ = await gate.reserveSlot(other, now: start) }
        #expect(await gate.reserveSlot(other, now: start + 60) == 0)
    }

    @Test("The refusal is named, not retried, and leads to no second download of the page")
    func outcome() async {
        let client = RefusingClient()
        guard case .failed(let status, let reason) = await FetchOutcome.attempt(ResilientFetcher(client, breaker: SourceCircuitBreaker()), page)
        else {
            Issue.record("expected a failure")
            return
        }
        #expect(status == 403)
        #expect(reason == HTTPClient.HTTPError.browserCheckReason)
        #expect(await client.count == 1)
        let latest = await LatestWireService.fetch(source: .agerpres, client: client)
        #expect(latest == nil)
        #expect(await client.count == 2)
    }

    @Test("Headlines are read from a homepage opened by the person; a check page gives none")
    func openedPage() throws {
        let html = try Fixture.string("home_agerpres.html")
        #expect(FeedService.articles(homepage: html, source: .agerpres).count >= 10)
        #expect(FeedService.articles(homepage: "<html><title>Just a moment...</title><body></body></html>", source: .agerpres).isEmpty)
    }
}

private actor RefusingClient: HTTPFetching {
    private(set) var count = 0

    func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
        count += 1
        throw HTTPClient.HTTPError.browserCheck
    }
}
