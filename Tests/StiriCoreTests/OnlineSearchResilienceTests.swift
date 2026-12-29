import Foundation
import Synchronization
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StiriCore

@Suite("Online search when Google News and GDELT refuse, stall or are left")
struct OnlineSearchResilienceTests {
    static let now = CalendarDay.literal(2026, 12, 29).start
    static let firstPass = ["2026-01-01", "2025-01-01", "2023-01-01", "2020-01-01", "2015-01-01", "2008-01-01"]
    static let limitNotice = Data("Please limit requests to one every 5 seconds or contact us for larger queries.".utf8)

    /// Answers with one story per stretch of time (`full` ones with 100), after `gate` has had its say.
    final class Google: Sendable {
        let asked = Mutex<[String]>([])
        let underWay = Mutex((now: 0, most: 0))
        let full: Set<String>
        /// The stretch ("2020-01-01", "" for the plain search) and how often it was asked before.
        let gate: @Sendable (String, Int) async throws -> Data?

        init(full: Set<String> = [], gate: @escaping @Sendable (String, Int) async throws -> Data? = { _, _ in nil }) {
            self.full = full
            self.gate = gate
        }

        func service(timeLimit: Duration = .seconds(60)) -> NewsSearchService {
            NewsSearchService(pacer: GoogleNewsPacer(scale: 0), retryPause: 0...0, timeLimit: timeLimit) { try await self.answer($0) }
        }

        private func answer(_ url: URL) async throws -> Data {
            let from = url.absoluteString.firstMatch(of: /after%3A([\d-]+)/).map { String($0.output.1) } ?? ""
            let before = asked.withLock { asked in
                defer { asked.append(from) }
                return asked.count { $0 == from }
            }
            underWay.withLock { $0 = ($0.now + 1, max($0.most, $0.now + 1)) }
            defer { underWay.withLock { $0.now -= 1 } }
            if let other = try await gate(from, before) { return other }
            let titles = (0..<(full.contains(from) ? 100 : 1)).map { "Știrea \($0) din \(from.isEmpty ? "azi" : from)" }
            return OnlineSearchTests.feed(titles.map { ($0, "https://stirileprotv.ro", "Stirile ProTV") })
        }

        /// Without the plain search the page starts with.
        var windows: [String] { asked.withLock { $0.filter { !$0.isEmpty } } }
    }

    static func gdelt(timeLimit: Duration = .seconds(60), fetch: @escaping @Sendable (URL) async throws -> Data = { _ in Data("{}".utf8) }) -> GdeltSearchService {
        GdeltSearchService(pacer: GDELTPacer(spacing: .zero), retryPause: .zero, timeLimit: timeLimit, fetch: fetch)
    }

    static func gdeltPage(_ count: Int, day: Int) -> Data {
        let rows = (0..<count).map { #"{"url":"https://site.ro/\#(day)-\#($0)","title":"Textul \#(day) \#($0)","seendate":"202001\#(day)T\#(100_000 + $0)Z"}"# }
        return Data("{\"articles\":[\(rows.joined(separator: ","))]}".utf8)
    }

    @MainActor
    static func until(_ isDone: () -> Bool) async throws {
        for _ in 0..<6000 where !isDone() { try await Task.sleep(for: .milliseconds(5)) }
        try #require(isDone())
    }

    /// A page with "buget" searched and "Caută în toți anii" pressed.
    @MainActor
    static func searching(_ google: NewsSearchService, _ gdelt: GdeltSearchService = OnlineSearchResilienceTests.gdelt()) async throws -> OnlineSearchModel {
        let model = OnlineSearchModel(service: google, gdelt: gdelt, debounce: .zero) { _ in [] }
        model.update(text: "buget")
        try await until { !model.isWorking }
        model.searchAllYears(now: now)
        return model
    }

    // MARK: Stretches of time

    @Test("The first pass covers every year since 2008 in six questions, the older the wider")
    func firstPass() {
        let plan = NewsSearchWindow.Plan(now: Self.now)
        #expect(plan.total == 6)
        #expect(plan.remaining.map(\.from) == Self.firstPass)
        #expect(plan.remaining.map(\.to) == ["2027-01-01"] + Self.firstPass.dropLast(), "no day is left out or read twice")
        #expect(plan.older.isEmpty)
        #expect(NewsSearchURL.buildNewsSearchURL(query: "buget", sourceDomain: "digi24.ro", window: plan.remaining[2])?.absoluteString
            .contains("buget%20after%3A2023-01-01%20before%3A2025-01-01") == true)
    }

    @Test("Only stretches that came back full are split, into years, quarters and months, for later passes")
    func splitting() throws {
        var plan = NewsSearchWindow.Plan(now: CalendarDay.literal(2026, 5, 10).start)
        for window in plan.remaining { plan.complete(window, isFull: ["2026-01-01", "2015-01-01"].contains(window.from)) }
        #expect(plan.next == nil)
        // The quarters still to come are not asked for.
        #expect(plan.older.map(\.from) == ["2026-04-01", "2026-01-01", "2019-01-01", "2018-01-01", "2017-01-01", "2016-01-01", "2015-01-01"])
        plan.startNextPass()
        #expect(plan.total == NewsSearchWindow.Plan.passLimit)
        #expect(plan.older.count == 1)
        let quarter = try #require(plan.next)
        #expect(quarter.to == "2026-07-01")
        #expect(quarter.parts.map(\.from) == ["2026-06-01", "2026-05-01", "2026-04-01"])
        #expect(quarter.parts[0].parts.isEmpty)
        #expect(NewsSearchWindow(years: 2026...2026).parts.first?.to == "2027-01-01")
    }

    // MARK: Google News

    @Test("One click asks six questions, never two at once; shorter stretches only on the next click")
    @MainActor
    func passes() async throws {
        let google = Google(full: ["2026-01-01"])
        let model = try await Self.searching(google.service())
        try await Self.until { model.allYears?.isRunning == false }
        #expect(google.windows == Self.firstPass)
        #expect(google.underWay.withLock { $0.most } == 1)
        #expect(model.allYears?.summary == "Google News 6/6 · GDELT: 0 în textul știrilor")
        #expect(model.allYears?.continueTitle == "Încarcă mai vechi")
        let before = model.online.count
        model.continueAllYears()
        #expect(model.allYears?.isReading == true)
        try await Self.until { model.allYears?.isRunning == false }
        #expect(google.windows.dropFirst(6) == ["2026-10-01", "2026-07-01", "2026-04-01", "2026-01-01"])
        #expect(model.online.count == before + 3, "what was listed stays, and nothing is listed twice")
        #expect(model.allYears?.older == 3, "the first quarter was full as well: its months")
    }

    @Test("A single refusal is asked again once, and the search goes on", arguments: [429, 503])
    @MainActor
    func passingRefusal(code: Int) async throws {
        let google = Google { from, before in
            if from == "2023-01-01", before == 0 { throw HTTPClient.HTTPError.status(code) }
            return nil
        }
        let model = try await Self.searching(google.service())
        try await Self.until { model.allYears?.isRunning == false }
        #expect(google.windows == ["2026-01-01", "2025-01-01", "2023-01-01", "2023-01-01", "2020-01-01", "2015-01-01", "2008-01-01"])
        #expect(model.allYears?.failure == nil)
        #expect(model.allYears?.done == 6)
    }

    enum Trouble: CaseIterable { case tooMany, unavailable, personCheck, timeout }

    @Test("Refused twice, the search stops, keeps what it found, and goes on only with what is missing", arguments: Trouble.allCases)
    @MainActor
    func resume(trouble: Trouble) async throws {
        let isTroubled = Mutex(true)
        let google = Google { from, _ in
            guard from == "2020-01-01", isTroubled.withLock({ $0 }) else { return nil }
            switch trouble {
            case .tooMany: throw HTTPClient.HTTPError.status(429)
            case .unavailable: throw HTTPClient.HTTPError.status(503)
            case .personCheck: return Data("<!doctype html><title>Înainte de a continua</title>".utf8)
            case .timeout: throw URLError(.timedOut)
            }
        }
        let model = try await Self.searching(google.service())
        try await Self.until { model.allYears?.isRunning == false }
        #expect(google.windows == ["2026-01-01", "2025-01-01", "2023-01-01", "2020-01-01", "2020-01-01"])
        #expect(model.allYears?.failure == (trouble == .timeout ? .network : .blocked))
        #expect(model.allYears?.summary.hasPrefix("Google News 3/6, apoi nu a mai răspuns") == true)
        #expect(model.allYears?.continueTitle == "Continuă (3 intervale rămase)")
        #expect(model.online.count == 4)

        isTroubled.withLock { $0 = false }
        model.continueAllYears()
        #expect(model.allYears?.failure == nil)
        try await Self.until { model.allYears?.isRunning == false }
        #expect(google.windows.dropFirst(5) == ["2020-01-01", "2015-01-01", "2008-01-01"])
        #expect(model.allYears?.done == 6)
        #expect(model.online.count == 7)
    }

    @Test("Work that ignores its cancellation cannot hold the search past the limit")
    func deadline() async throws {
        let stuck = Mutex<CheckedContinuation<Void, Never>?>(nil), isFinished = Mutex(false)
        await #expect(throws: URLError.self) {
            try await Deadline.run(.milliseconds(300)) {
                await withCheckedContinuation { done in stuck.withLock { $0 = done } }
                isFinished.withLock { $0 = true }
            }
        }
        #expect(!isFinished.withLock { $0 })
        stuck.withLock { $0 }?.resume()
    }

    @Test("Stretches already read are answered from memory for half an hour")
    func windowCache() async throws {
        let google = Google(), service = google.service(), window = NewsSearchWindow(years: 2025...2025)
        for later in [0, 1799] {
            _ = try await service.search("buget", sourceDomain: nil, window: window, now: Self.now + TimeInterval(later))
        }
        #expect(google.windows.count == 1)
        _ = try await service.search("buget", sourceDomain: nil, window: window, now: Self.now + 1801)
        #expect(google.windows.count == 2)
    }

    @Test("Pauses grow at once after a refusal or slow answers, and shrink little by little")
    func pace() async throws {
        #expect(GoogleNewsPacer.pause(strain: 0) == 0.45...0.75)
        #expect(GoogleNewsPacer.pause(strain: 1) == 1.2...2.0)
        #expect(GoogleNewsPacer.strain(after: .seconds(4), from: 0) == 0.5)
        let pacer = GoogleNewsPacer(scale: 0)
        await #expect(throws: NewsSearchFailure.blocked) { try await pacer.run { throw NewsSearchFailure.blocked } }
        #expect(await pacer.strain == 1)
        try await pacer.run {}
        #expect(await pacer.strain == 0.6)
        await #expect(throws: CancellationError.self) { try await pacer.run { throw CancellationError() } }
        #expect(await pacer.strain == 0.6)
        for _ in 0..<6 { try await pacer.run {} }
        #expect(await pacer.strain == 0)
    }

    // MARK: GDELT

    @Test("GDELT is asked one question at a time, with a pause between them")
    func gdeltPace() async throws {
        #expect(GDELTPacer.spacing >= .milliseconds(5200))
        let pacer = GDELTPacer(spacing: .milliseconds(60)), times = Mutex<[ContinuousClock.Instant]>([])
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<3 { group.addTask { try await pacer.run { times.withLock { $0.append(.now) } } } }
            try await group.waitForAll()
        }
        let starts = times.withLock { $0 }
        #expect(zip(starts, starts.dropFirst()).allSatisfy { $0.duration(to: $1) >= .milliseconds(60) })
    }

    @Test("The five-second notice is recognised in an ordinary answer, and asked again once")
    func gdeltLimit() async throws {
        let asked = Mutex(0)
        let patient = Self.gdelt { _ in asked.withLock { $0 += 1; return $0 == 1 ? Self.limitNotice : Self.gdeltPage(2, day: 10) } }
        #expect(try await patient.page("buget", sourceDomain: nil).results.count == 2)
        // The same question again comes from memory.
        #expect(try await patient.page(" buget ", sourceDomain: nil).results.count == 2)
        #expect(asked.withLock { $0 } == 2)

        let refusals = Mutex(0)
        let refusing = Self.gdelt { _ in
            refusals.withLock { $0 += 1 }
            throw HTTPClient.HTTPError.status(429)
        }
        await #expect(throws: NewsSearchFailure.blocked) { try await refusing.page("buget", sourceDomain: nil) }
        #expect(refusals.withLock { $0 } == 2)
    }

    @Test("The same question asked twice at once reaches GDELT once")
    func gdeltSingleFlight() async throws {
        let asked = Mutex(0)
        let service = Self.gdelt { _ in
            asked.withLock { $0 += 1 }
            try await Task.sleep(for: .milliseconds(100))
            return Self.gdeltPage(1, day: 10)
        }
        async let first = service.page("buget", sourceDomain: nil)
        async let second = service.page("buget", sourceDomain: nil)
        #expect(try await first.results.count + second.results.count == 2)
        #expect(asked.withLock { $0 } == 1)
    }

    @Test("Empty answers, sentences and broken JSON are told apart")
    func gdeltAnswers() throws {
        #expect(throws: NewsSearchFailure.server) { try GdeltSearchService.stories(Data()) }
        #expect(throws: NewsSearchFailure.server) { try GdeltSearchService.stories(Data("<html>502</html>".utf8)) }
        #expect(throws: NewsSearchFailure.server) { try GdeltSearchService.stories(Data(#"{"articles":[{"url":"#.utf8)) }
        #expect(throws: NewsSearchFailure.blocked) { try GdeltSearchService.stories(Self.limitNotice) }
        #expect(throws: GdeltSearchService.UnsuitableQuery.self) { try GdeltSearchService.stories(Data("The specified phrase is too short.".utf8)) }
        let raw = Data("{\"articles\":[{\"url\":\"https://a.ro/1\",\"title\":\"Un\u{0B}titlu\"}]}".utf8)
        #expect(try GdeltSearchService.stories(raw).first?.title == "Un titlu")
    }

    @Test("Quoted names stay whole; operators, brackets and tiny words are left out", arguments: [
        ("\"Luca Niculescu\"", "\"Luca Niculescu\""), ("„Luca Niculescu” buget", "\"Luca Niculescu\" buget"),
        ("\"Casa de Cultură\"", "\"Casa de Cultură\""), ("cutremur în Vrancea", "cutremur Vrancea"),
        ("Breaking: (guvern -PSD OR", "Breaking guvern PSD"), ("\"guvern", "guvern"), ("domain:a.ro", "domain"),
    ])
    func gdeltTerms(typed: String, sent: String) {
        #expect(GdeltSearchService.terms(typed) == sent)
    }

    @Test("Nothing long enough to look for is said so, without a question")
    func gdeltUnsuitable() async {
        #expect(GdeltSearchService.terms("UE") == nil)
        #expect(GdeltSearchService.terms("\"\" -") == nil)
        await #expect(throws: GdeltSearchService.UnsuitableQuery.self) { try await Self.gdelt { _ in throw URLError(.badURL) }.page("UE", sourceDomain: nil) }
    }

    @Test("Diacritics and quotes are escaped, and the period is the three months GDELT holds")
    func gdeltAddress() async throws {
        let asked = Mutex<URL?>(nil), service = Self.gdelt { url in
            asked.withLock { $0 = url }
            return Data("{}".utf8)
        }
        _ = try await service.page("„Nicușor Dan”", sourceDomain: nil, now: Self.now + 3600)
        let url = try #require(asked.withLock { $0 })
        #expect(url.absoluteString.contains("query=%22Nicu%C8%99or%20Dan%22%20sourcecountry%3Aromania&"))
        #expect(url.absoluteString.hasSuffix("&startdatetime=20260929230000&enddatetime=20261228230000"))
    }

    @Test("While GDELT stalls, Google News finishes; then GDELT alone can be asked again")
    @MainActor
    func decoupled() async throws {
        let isStalled = Mutex(true), isDown = Mutex(true), google = Google()
        let gdelt = Self.gdelt(timeLimit: .seconds(3600)) { _ in
            while isStalled.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
            if isDown.withLock({ $0 }) { throw URLError(.timedOut) }
            return Self.gdeltPage(3, day: 10)
        }
        let model = try await Self.searching(google.service(), gdelt)
        try await Self.until { model.allYears?.isReading == false }
        #expect(model.allYears?.done == 6)
        #expect(model.allYears?.texts == .searching(found: 0), "Google News did not wait for GDELT")
        isStalled.withLock { $0 = false }
        try await Self.until { model.allYears?.isRunning == false }
        #expect(model.allYears?.texts == .unavailable(found: 0))
        #expect(model.allYears?.failure == nil)
        #expect(model.online.count == 7)

        isDown.withLock { $0 = false }
        model.retryTexts()
        try await Self.until { model.allYears?.isRunning == false }
        #expect(model.allYears?.texts == .found(3))
        #expect(model.online.count == 10)
        #expect(google.windows.count == 6, "Google News was not asked again")
    }

    @Test("GDELT goes on from the page it stopped at")
    @MainActor
    func gdeltResume() async throws {
        let ends = Mutex<[String]>([]), isRefusing = Mutex(true)
        let gdelt = Self.gdelt { url in
            let end = url.absoluteString.firstMatch(of: /enddatetime=(\d+)/).map { String($0.output.1) } ?? ""
            ends.withLock { $0.append(end) }
            if end.hasPrefix("2026") { return Self.gdeltPage(GdeltSearchService.pageSize, day: 20) }
            if isRefusing.withLock({ $0 }) { return Self.limitNotice }
            return Self.gdeltPage(1, day: 10)
        }
        let model = try await Self.searching(Google().service(), gdelt)
        try await Self.until { model.allYears?.isRunning == false }
        #expect(model.allYears?.texts == .unavailable(found: 250))
        isRefusing.withLock { $0 = false }
        model.retryTexts()
        try await Self.until { model.allYears?.isRunning == false }
        #expect(model.allYears?.texts == .found(251))
        #expect(ends.withLock { $0 }.map { String($0.prefix(8)) } == ["20261228", "20200120", "20200120", "20200120"])
    }

    // MARK: Leaving

    @Test("A new text cancels Google News and GDELT at once, and their late answers never show")
    @MainActor
    func newSearch() async throws {
        let cancelled = Mutex<Set<String>>([])
        let stall: @Sendable (String) async throws -> Void = { name in
            do { try await Task.sleep(for: .seconds(3600)) } catch {
                cancelled.withLock { _ = $0.insert(name) }
                throw error
            }
        }
        let google = Google { from, _ in
            if from == "2025-01-01" { try await stall("google") }
            return nil
        }
        let gdelt = Self.gdelt(timeLimit: .seconds(3600)) { _ in
            try await stall("gdelt")
            return Data()
        }
        let model = try await Self.searching(google.service(timeLimit: .seconds(3600)), gdelt)
        try await Self.until { model.allYears?.done == 1 && google.windows.count == 2 }
        model.update(text: "guvern")
        #expect(model.allYears?.isRunning != true)
        try await Self.until { cancelled.withLock { $0.count } == 2 }
        // The line is free again: the new search is answered.
        try await Self.until { !model.isWorking }
        #expect(model.shown?.query == "guvern")
        #expect(model.allYears == nil)
        #expect(model.online.count == 1)
    }

    @Test("Oprește keeps what was found and the place where it stopped")
    @MainActor
    func stopping() async throws {
        let isStalled = Mutex(true)
        let google = Google { from, _ in
            if from == "2023-01-01", isStalled.withLock({ $0 }) { try await Task.sleep(for: .seconds(3600)) }
            return nil
        }
        let model = try await Self.searching(google.service(), Self.gdelt { _ in
            if isStalled.withLock({ $0 }) { try await Task.sleep(for: .seconds(3600)) }
            return Data("{}".utf8)
        })
        try await Self.until { google.windows.count == 3 }
        model.stop()
        #expect(model.allYears?.isRunning == false)
        #expect(model.allYears?.summary == "Google News 2/6, oprit · GDELT oprit")
        #expect(model.online.count == 3)
        isStalled.withLock { $0 = false }
        model.continueAllYears()
        try await Self.until { model.allYears?.isReading == false }
        #expect(google.windows.dropFirst(3) == ["2023-01-01", "2020-01-01", "2015-01-01", "2008-01-01"])
        #expect(model.allYears?.texts == .stopped(found: 0), "GDELT waits for its own button")
        model.retryTexts()
        try await Self.until { model.allYears?.isRunning == false }
        #expect(model.allYears?.texts == .found(0))
    }

    @Test("Oprește during the first search leaves the local results and a way to ask again")
    @MainActor
    func stoppingFirstSearch() async throws {
        let isStalled = Mutex(true)
        let google = Google { _, _ in
            if isStalled.withLock({ $0 }) { try await Task.sleep(for: .seconds(3600)) }
            return nil
        }
        let saved = OnlineSearchTests.article("Buget", url: "https://hotnews.ro/buget", source: .hotnews)
        let model = OnlineSearchModel(service: google.service(), gdelt: Self.gdelt(), debounce: .zero) { _ in [saved] }
        model.update(text: "buget")
        try await Self.until { model.local == [saved] }
        model.stop()
        #expect(!model.isWorking)
        #expect(model.local == [saved])
        #expect(model.failure == .stopped)
        isStalled.withLock { $0 = false }
        model.retry()
        try await Self.until { !model.isWorking }
        #expect(model.failure == nil)
        #expect(model.online.count == 1)
    }
}
