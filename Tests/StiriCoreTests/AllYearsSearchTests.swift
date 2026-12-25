import Foundation
import Synchronization
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StiriCore

@Suite("Online search in all years")
struct AllYearsSearchTests {
    static let now = CalendarDay.literal(2026, 12, 25).start

    @Test("Years first, newest first; a full one is split into quarters, then months, never past the limit")
    func windows() throws {
        var plan = NewsSearchWindow.Plan(now: Self.now)
        #expect(plan.total == 19)
        let newest = plan.next()
        let first = try #require(newest)
        #expect(first.from == "2026-01-01" && first.to == "2027-01-01")
        #expect(first.parts.map(\.from) == ["2026-10-01", "2026-07-01", "2026-04-01", "2026-01-01"])
        #expect(first.parts[0].to == "2027-01-01")
        #expect(first.parts[0].parts.map(\.from) == ["2026-12-01", "2026-11-01", "2026-10-01"])
        #expect(first.parts[0].parts[0].parts.isEmpty)
        plan.split(first)
        #expect(plan.total == 23)
        var asked = 1
        while let window = plan.next() { asked += 1; plan.split(window) }
        #expect(asked == NewsSearchWindow.maxRequests)
        #expect(NewsSearchURL.buildNewsSearchURL(query: "buget", sourceDomain: "digi24.ro", window: first)?.absoluteString.contains("buget%20after%3A2026-01-01%20before%3A2027-01-01") == true)
    }

    @Test("GDELT's answer: direct links, headline without stray spaces, nothing and refusals")
    func gdelt() async throws {
        let json = #"{"articles":[{"url":"https://stirileprotv.ro/stiri/a-b-c.html","title":"Cutremur in Vrancea , anunta INFP","seendate":"20230207T101500Z","domain":"stirileprotv.ro"}]}"#
        let asked = Mutex<[String]>([])
        let service = GdeltSearchService(pause: .zero) { url in
            asked.withLock { $0.append(url.absoluteString) }
            return Data(json.utf8)
        }
        let found = try await service.search("cutremur în Vrancea", sourceDomain: "stirileprotv.ro", now: Self.now)
        #expect(found.map(\.title) == ["Cutremur in Vrancea, anunta INFP"])
        #expect(found.first?.source == .protv)
        #expect(found.first?.published?.precision == .day)
        #expect(asked.withLock { $0.first }?.contains("domainis%3Astirileprotv.ro") == true)
        #expect(try GdeltSearchService.stories(Data("{}".utf8)).isEmpty)
        let refusing = GdeltSearchService(pause: .zero) { _ in Data("Please limit requests to one every 5 seconds".utf8) }
        await #expect(throws: NewsSearchFailure.blocked) { try await refusing.search("cutremur", sourceDomain: nil) }
    }

    @Test("Adds the stories of every year, newest first, and says when it is done")
    @MainActor
    func model() async throws {
        let service = NewsSearchService { url in
            let year = url.absoluteString.firstMatch(of: /after%3A(\d{4})/).map { String($0.output.1) } ?? "2026"
            let feed = String(decoding: OnlineSearchTests.feed([("Bugetul pe \(year)", "https://stirileprotv.ro", "Stirile ProTV")]), as: UTF8.self)
            return Data(feed.replacing("Thu, 24 Dec 2026", with: "24 Dec \(year)").replacing("CBMi0", with: "CBMi\(year)").utf8)
        }
        let gdelt = GdeltSearchService(pause: .zero) { _ in throw URLError(.timedOut) }
        let model = OnlineSearchModel(service: service, gdelt: gdelt, debounce: .zero, yearPause: .zero) { _ in [] }
        model.update(text: "buget")
        for _ in 0..<500 where model.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.online.count == 1)
        model.searchAllYears(now: Self.now)
        for _ in 0..<500 where model.allYears?.isRunning == true { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.allYears?.done == 19)
        #expect(model.allYears?.texts == .unavailable)
        #expect(model.online.map(\.title) == (2008...2026).reversed().map { "Bugetul pe \($0)" })
        model.update(text: "")
        #expect(model.allYears == nil)
    }
}
