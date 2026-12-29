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

    @Test("GDELT's answer: direct links, headline without stray spaces, and nothing found")
    func gdelt() async throws {
        let json = #"{"articles":[{"url":"https://stirileprotv.ro/stiri/a-b-c.html","title":"Cutremur in Vrancea , anunta INFP","seendate":"20230207T101500Z","domain":"stirileprotv.ro"}]}"#
        let asked = Mutex<[String]>([])
        let service = GdeltSearchService(pacer: GDELTPacer(spacing: .zero), retryPause: .zero) { url in
            asked.withLock { $0.append(url.absoluteString) }
            return Data(json.utf8)
        }
        let found = try await service.page("cutremur în Vrancea", sourceDomain: "stirileprotv.ro", now: Self.now).results
        #expect(found.map(\.title) == ["Cutremur in Vrancea, anunta INFP"])
        #expect(found.first?.source == .protv)
        #expect(found.first?.published?.precision == .day)
        #expect(asked.withLock { $0.first }?.contains("domainis%3Astirileprotv.ro") == true)
        #expect(try GdeltSearchService.stories(Data("{}".utf8)).isEmpty)
    }

    @Test("Adds the stories of every stretch of time, newest first, and says when it is done")
    @MainActor
    func model() async throws {
        let service = NewsSearchService(pacer: GoogleNewsPacer(scale: 0), retryPause: 0...0) { url in
            let year = url.absoluteString.firstMatch(of: /after%3A(\d{4})/).map { String($0.output.1) } ?? "2026"
            let feed = String(decoding: OnlineSearchTests.feed([("Bugetul pe \(year)", "https://stirileprotv.ro", "Stirile ProTV")]), as: UTF8.self)
            return Data(feed.replacing("Thu, 24 Dec 2026", with: "24 Dec \(year)").replacing("CBMi0", with: "CBMi\(year)").utf8)
        }
        let gdelt = GdeltSearchService(pacer: GDELTPacer(spacing: .zero), retryPause: .zero) { _ in throw URLError(.timedOut) }
        let model = OnlineSearchModel(service: service, gdelt: gdelt, debounce: .zero) { _ in [] }
        model.update(text: "buget")
        for _ in 0..<500 where model.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.online.count == 1)
        model.searchAllYears(now: Self.now)
        for _ in 0..<500 where model.allYears?.isRunning == true { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.allYears?.done == 6)
        #expect(model.allYears?.texts == .unavailable(found: 0))
        #expect(model.online.map(\.title) == [2026, 2025, 2023, 2020, 2015, 2008].map { "Bugetul pe \($0)" })
        model.update(text: "")
        #expect(model.allYears == nil)
    }
}
