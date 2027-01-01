import Foundation
import Observation

/// State of "Arhivă 2008–2017" on the page "Căutare online". Off until the person turns it on; each
/// outlet's stories are listed as soon as it answers.
@Observable
@MainActor
public final class PressArchiveModel {
    public enum Status: Hashable, Sendable {
        case waiting
        case found(Int)
        /// Its archive begins after the chosen days.
        case startsLater(Int)
        case refused
        case timedOut
        case failed
    }

    public enum Sort: String, CaseIterable, Identifiable, Sendable {
        case relevance = "Relevanță", newest = "Cele mai noi", oldest = "Cele mai vechi"
        public var id: Self { self }
    }

    public enum Scope: String, CaseIterable, Identifiable, Sendable {
        case all = "Peste tot", title = "În titlu", author = "Autor"
        public var id: Self { self }
    }

    public static let presets = [2008...2017, 2008...2010, 2011...2013, 2014...2017]

    public private(set) var isOn = false
    public private(set) var text = ""
    public private(set) var from = PressArchiveQuery.firstDay
    public private(set) var to = PressArchiveQuery.lastDay
    public var sort = Sort.relevance { didSet { arrange() } }
    public var scope = Scope.all { didSet { arrange() } }
    /// nil is every outlet.
    public var outlet: PressArchiveOutlet? { didSet { arrange() } }

    /// The search the list belongs to; nil before the first one.
    public private(set) var shown: PressArchiveQuery?
    /// Filtered and sorted.
    public private(set) var listed: [PressArchiveStory] = []
    public private(set) var status: [String: Status] = [:]
    /// Waiting for the typing to pause, or for an outlet.
    public private(set) var isWorking = false
    /// The story being opened, and the one that could not be.
    public private(set) var opening: PressArchiveStory.ID?
    public private(set) var failure: (id: PressArchiveStory.ID, message: String)?

    private var found: [PressArchiveStory] = []
    /// How many of them came from each place asked.
    private var counts: [String: Int] = [:]
    /// The page each outlet is asked for next; outlets read to the end are not in it.
    private var nextPage: [String: Int] = [:]
    @ObservationIgnored private var known: Set<String> = []
    @ObservationIgnored private var searching: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var run = 0
    /// Waiting for the typing to pause.
    @ObservationIgnored private var isPausing = false

    private var service: PressArchiveService
    private let debounce: Duration
    @ObservationIgnored private let keyFile: PressArchiveKeyFile?

    public init(service: PressArchiveService = PressArchiveService(), debounce: Duration = .milliseconds(500), keyFile: PressArchiveKeyFile? = nil) {
        self.service = service
        self.debounce = debounce
        self.keyFile = keyFile
        if let key = keyFile?.load() { self.service.index = PressArchiveIndex(key: key) }
    }

    // MARK: The Turso index

    public var hasIndex: Bool { service.index != nil }
    /// Everything asked by a search.
    public var asked: [PressArchiveOutlet] { PressArchiveOutlet.all + (hasIndex ? [.index] : []) }

    /// Keeps the key only after the index answered with it.
    public func connect(_ key: PressArchiveKey) async throws { try await connect(PressArchiveIndex(key: key)) }

    func connect(_ index: PressArchiveIndex) async throws {
        try await index.check()
        try keyFile?.save(index.key)
        service.index = index
        searchAgain()
    }

    public func disconnect() throws {
        try keyFile?.remove()
        service.index = nil
        searchAgain()
    }

    private func searchAgain() {
        guard isOn, shown != nil else { return }
        shown = nil
        search()
    }

    /// How many stories each outlet gave, the most first.
    public var outlets: [(outlet: PressArchiveOutlet, count: Int)] {
        Dictionary(grouping: found, by: \.outlet).map { ($0, $1.count) }.sorted { ($1.1, $0.0.name) < ($0.1, $1.0.name) }
    }

    public var total: Int { found.count }
    public var hasMore: Bool { !isWorking && !nextPage.isEmpty }
    /// Only outlets that did not answer are left.
    public var isRetry: Bool {
        hasMore && nextPage.keys.allSatisfy { id in
            if case .found = status[id] { false } else { true }
        }
    }

    // MARK: What the person does

    /// - Parameter typed: the text already on the page.
    public func turnOn(typed: String) {
        isOn = true
        text = typed
        search()
    }

    public func turnOff() {
        stop()
        isOn = false
    }

    public func update(text: String) {
        guard text != self.text else { return }
        self.text = text
        search(after: debounce)
    }

    /// Enter: no waiting, and outlets that did not answer are asked again.
    public func submit() {
        if PressArchiveQuery(text, from: from, to: to) == shown, isRetry { more() } else { search() }
    }

    public func setDays(from: CalendarDay, to: CalendarDay) {
        self.from = min(from, to)
        self.to = max(from, to)
        search()
    }

    public func setYears(_ years: ClosedRange<Int>) {
        setDays(from: .literal(years.lowerBound, 1, 1), to: .literal(years.upperBound, 12, 31))
    }

    /// The next page of every outlet that has one, and again the ones that did not answer.
    public func more() {
        guard hasMore, let shown else { return }
        begin(shown)
    }

    /// "Oprește", or the page was left: what was found stays.
    public func stop() {
        cancelSearch()
        reading?.cancel()
        reading = nil
        opening = nil
    }

    /// - Parameter open: fetches the story and puts it on screen.
    public func open(_ story: PressArchiveStory, with open: @escaping @MainActor () async throws -> Void) {
        reading?.cancel()
        failure = nil
        opening = story.id
        reading = Task { [weak self] in
            var message: String?
            do { try await open() } catch { message = error.localizedDescription }
            guard !Task.isCancelled, let self else { return }
            self.opening = nil
            if let message { self.failure = (story.id, message) }
        }
    }

    // MARK: Searching

    private func cancelSearch() {
        run += 1
        searching?.cancel()
        searching = nil
        isWorking = false
        isPausing = false
        for (id, state) in status where state == .waiting { status[id] = nil }
    }

    private func search(after delay: Duration = .zero) {
        let query = PressArchiveQuery(text, from: from, to: to)
        // A space at the end, or a letter typed and deleted, is the same search.
        if query == shown {
            if isPausing { cancelSearch() }
            return
        }
        cancelSearch()
        guard !query.isEmpty else { return reset(to: nil) }
        guard delay > .zero else {
            reset(to: query)
            return begin(query)
        }
        isWorking = true
        isPausing = true
        let run = run
        searching = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, run == self.run else { return }
            self.isPausing = false
            self.reset(to: query)
            self.begin(query)
        }
    }

    private func reset(to query: PressArchiveQuery?) {
        shown = query
        found = []
        counts = [:]
        known = []
        outlet = nil
        failure = nil
        status = [:]
        nextPage = [:]
        guard let query else { return }
        for outlet in asked {
            if outlet.start > query.to { status[outlet.id] = .startsLater(outlet.start.year) } else { nextPage[outlet.id] = 1 }
        }
    }

    private func begin(_ query: PressArchiveQuery) {
        run += 1
        let run = run, pages = nextPage
        isWorking = true
        for id in pages.keys where counts[id, default: 0] == 0 { status[id] = .waiting }
        searching = Task { [weak self, service, asked] in
            await withTaskGroup(of: (PressArchiveOutlet, Result<PressArchiveService.Page, any Error>).self) { group in
                for outlet in asked {
                    guard let page = pages[outlet.id] else { continue }
                    group.addTask {
                        do { return (outlet, .success(try await service.page(page, of: outlet, for: query))) } catch { return (outlet, .failure(error)) }
                    }
                }
                for await (outlet, result) in group {
                    guard !Task.isCancelled, let self, run == self.run else { return group.cancelAll() }
                    self.note(result, of: outlet, page: pages[outlet.id] ?? 1)
                }
            }
            guard let self, run == self.run else { return }
            self.searching = nil
            self.isWorking = false
        }
    }

    private func note(_ result: Result<PressArchiveService.Page, any Error>, of outlet: PressArchiveOutlet, page: Int) {
        switch result {
        case .success(let answer):
            let new = answer.stories.filter { known.insert($0.id).inserted }
            found += new
            counts[outlet.id, default: 0] += new.count
            nextPage[outlet.id] = answer.hasMore ? page + 1 : nil
            status[outlet.id] = .found(counts[outlet.id, default: 0])
            arrange()
        case .failure(let error):
            status[outlet.id] = switch error {
            case HTTPClient.HTTPError.browserCheck, HTTPClient.HTTPError.status(403), HTTPClient.HTTPError.status(429), PressArchiveIndex.Failure.refusedKey: .refused
            case let error as URLError where error.code == .timedOut: .timedOut
            default: .failed
            }
        }
    }

    private func arrange() {
        guard let shown else { return listed = [] }
        let chosen = found.filter { story in
            guard outlet == nil || story.outlet == outlet else { return false }
            return switch scope {
            case .all: true
            case .title: shown.matches(folded: PressArchiveQuery.fold(story.article.title))
            case .author: shown.matches(folded: PressArchiveQuery.fold(story.article.author ?? ""))
            }
        }
        listed = switch sort {
        case .newest: chosen.sorted { $0.article.publishedAt > $1.article.publishedAt }
        case .oldest: chosen.sorted { $0.article.publishedAt < $1.article.publishedAt }
        case .relevance:
            chosen.map { (story: $0, score: shown.relevance(ofTitle: $0.article.title)) }
                .sorted { ($0.score, $0.story.article.publishedAt) > ($1.score, $1.story.article.publishedAt) }
                .map(\.story)
        }
    }
}

/// The list as files and text, with the same fields as the web app.
public enum PressArchiveExport {
    public static func name(_ query: PressArchiveQuery) -> String {
        let words = PressArchiveQuery.fold(query.text).replacing(" ", with: "-").prefix(32)
        return "stiri-arhiva-\(query.from.year)-\(query.to.year)-\(words)"
    }

    public static func json(_ stories: [PressArchiveStory], query: PressArchiveQuery, now: Date = .now) throws -> Data {
        struct Item: Encodable { let date, source, sourceName, title, author, snippet, url: String }
        struct File: Encodable { let query, from, to, exportedAt: String; let count: Int; let items: [Item] }
        let items = stories.map {
            Item(date: CalendarDay(containing: $0.article.publishedAt).iso, source: $0.outlet.id, sourceName: $0.outlet.name, title: $0.article.title,
                 author: $0.article.author ?? "", snippet: $0.article.summary, url: $0.article.url.absoluteString)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(File(query: query.text, from: query.from.iso, to: query.to.iso, exportedAt: now.ISO8601Format(), count: items.count, items: items))
    }

    public static func text(_ stories: [PressArchiveStory]) -> String {
        stories.map { "\(CalendarDay(containing: $0.article.publishedAt).iso) | \($0.outlet.name) | \($0.article.title) | \($0.article.url.absoluteString)" }
            .joined(separator: "\n")
    }
}
