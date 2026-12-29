import Foundation

/// Reads the pages behind the cards of a search that were found by their address alone (month files,
/// saved addresses) and show neither a real headline nor a picture yet.
///
/// - **What is seen comes first:** the first dozen cards at once, the others when they scroll into
///   view. A search with hundreds of such cards never reads more pages than somebody looks at.
/// - **One generation per search:** `begin()` stops everything that belongs to the search before it,
///   and nothing read for an old one is ever handed to a new one. Cards that leave the screen before
///   their turn give it up.
/// - **Polite:** at most three pages of a site under way, a fraction of a second apart, each address
///   once. A site that asks for a pause gets it, and only its own cards wait.
/// - **Nothing while idle:** `pause()` stops the pages under way and puts them back first in line.
///   There is no timer: one task sleeps until the next page may leave, and only while one waits.
@MainActor
public final class SearchCardHydrationQueue {
    public enum State: Sendable, Equatable {
        case waiting
        case loading
        /// Its site rests; read by itself when that is over.
        case resting
        /// Not read, not even from a saved copy. The person may ask again.
        case failed(isGone: Bool)

        /// The real headline is on its way.
        public var isUnderWay: Bool { self == .waiting || self == .loading }
    }

    /// How one card's page ended.
    public enum Outcome: Sendable, Equatable {
        case done
        case paused(until: Date)
        case failed(isGone: Bool)
        case cancelled
    }

    /// Cards read as soon as results are there, before anything scrolls.
    public static let firstBatch = 12

    /// Reads one page and delivers what it says; `isAsked` when the person pressed "Reîncearcă".
    public typealias Read = @MainActor (_ article: Article, _ isAsked: Bool) async -> Outcome

    /// A card's state changed; nil once its page was read.
    public var onChange: @MainActor (_ id: String, _ state: State?) -> Void = { _, _ in }
    public var read: Read = { _, _ in .cancelled }

    private let perSite: Int
    private let maxConcurrent: Int
    private let spacing: ClosedRange<TimeInterval>

    private struct Page {
        var article: Article
        var site: String
        /// Among the first ones, or asked for: read even if it is not on screen.
        var isKept: Bool
        var isAsked = false
    }

    private var generation = 0
    private var states: [String: State] = [:]
    /// Next first.
    private var line: [Page] = []
    private var running: [String: (page: Page, task: Task<Void, Never>)] = [:]
    private var done: Set<String> = []
    private var visible: Set<String> = []
    private var nextStart: [String: Date] = [:]
    /// Sites that asked for a pause, and until when.
    private var restsUntil: [String: Date] = [:]
    private var wake: Task<Void, Never>?
    public private(set) var isPaused = false

    /// - Parameters:
    ///   - perSite: pages of one site under way at the same time.
    ///   - spacing: seconds between two of them.
    public init(perSite: Int = 3, maxConcurrent: Int = 6, spacing: ClosedRange<TimeInterval> = 0.2...0.35) {
        self.perSite = max(1, perSite)
        self.maxConcurrent = max(1, maxConcurrent)
        self.spacing = spacing
    }

    public func state(of id: String) -> State? { states[id] }
    /// Waiting for their turn (tests, diagnostics).
    public var waitingIDs: [String] { line.map(\.article.id) }
    public var runningIDs: Set<String> { Set(running.keys) }
    /// Its page was read here, is about to be, or could not be: nobody else needs to ask for it.
    public func takesCare(of id: String) -> Bool { done.contains(id) || states[id] != nil }

    // MARK: Cards

    /// Another search, another filter, or none: nothing of the one before goes on.
    public func begin() {
        generation += 1
        for (_, task) in running.values { task.cancel() }
        running = [:]
        line = []
        wake?.cancel()
        wake = nil
        let shown = states.keys
        states = [:]
        for id in shown { onChange(id, nil) }
        done = []
        visible = []
    }

    /// The first cards of the list as it is now, in order: read at once, whatever part of the list is
    /// on screen. Those that were among the first a moment ago and are not on screen give up their turn.
    public func offer(_ cards: [Article]) {
        let ids = Set(cards.map(\.id))
        for index in line.indices.reversed() where !line[index].isAsked && !ids.contains(line[index].article.id) {
            let id = line[index].article.id
            line[index].isKept = false
            guard !visible.contains(id) else { continue }
            line.remove(at: index)
            set(nil, id)
        }
        for card in cards { add(card, isKept: true) }
        advance()
    }

    /// A card scrolled into view.
    public func appeared(_ card: Article) {
        visible.insert(card.id)
        add(card, isKept: false)
        advance()
    }

    /// It left again: whatever was not asked for yet is not.
    public func disappeared(_ id: String) {
        visible.remove(id)
        guard let index = line.firstIndex(where: { $0.article.id == id }), !line[index].isKept else { return }
        line.remove(at: index)
        set(nil, id)
    }

    /// "Reîncearcă": this one goes first, and a pause of its site is no reason to wait.
    public func retry(_ card: Article) {
        guard running[card.id] == nil else { return }
        line.removeAll { $0.article.id == card.id }
        done.remove(card.id)
        let page = Page(article: card, site: SiteGate.site(of: card.url), isKept: true, isAsked: true)
        restsUntil[page.site] = nil
        line.insert(page, at: 0)
        set(.waiting, card.id)
        advance()
    }

    /// The connection is back: cards that failed are asked for again when they are looked at.
    /// - Parameter onScreen: the cards of the list, of which only those on screen go on at once.
    public func retryFailed(_ cards: [Article]) {
        for card in cards where states[card.id] == .failed(isGone: false) {
            set(nil, card.id)
            if visible.contains(card.id) { add(card, isKept: false) }
        }
        advance()
    }

    private func add(_ card: Article, isKept: Bool) {
        if let index = line.firstIndex(where: { $0.article.id == card.id }) {
            line[index].isKept = line[index].isKept || isKept
            return
        }
        guard running[card.id] == nil, !done.contains(card.id), states[card.id] == nil else { return }
        let page = Page(article: card, site: SiteGate.site(of: card.url), isKept: isKept)
        line.append(page)
        set(rests(page.site) ? .resting : .waiting, card.id)
    }

    private func set(_ state: State?, _ id: String) {
        guard states[id] != state else { return }
        states[id] = state
        onChange(id, state)
    }

    // MARK: Pausing

    /// Hidden, minimized or asleep: the pages under way stop, and go first later.
    public func pause() {
        guard !isPaused else { return }
        isPaused = true
        wake?.cancel()
        wake = nil
        let stopped = running.values.map(\.page).sorted { $0.article.id < $1.article.id }
        for (_, task) in running.values { task.cancel() }
        running = [:]
        line.insert(contentsOf: stopped, at: 0)
        for page in stopped { set(.waiting, page.article.id) }
    }

    public func resume() {
        guard isPaused else { return }
        isPaused = false
        advance()
    }

    // MARK: Turns

    private func rests(_ site: String, now: Date = .now) -> Bool { restsUntil[site].map { $0 > now } ?? false }

    /// Starts whatever may start now, and sleeps until the next one may.
    private func advance() {
        guard !isPaused else { return }
        let now = Date.now
        var perSite: [String: Int] = [:], earliest: Date?
        for (page, _) in running.values { perSite[page.site, default: 0] += 1 }
        // What somebody looks at goes before the first ones of the list: a site may have only a few
        // pages left for now.
        func rank(_ page: Page) -> Int { page.isAsked ? 0 : visible.contains(page.article.id) ? 1 : 2 }
        line = line.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
        var index = 0
        while index < line.count, running.count < maxConcurrent {
            let page = line[index], site = page.site
            // One of its own pages ending starts the next one.
            guard perSite[site, default: 0] < self.perSite else { index += 1; continue }
            let mayLeave = max(nextStart[site] ?? .distantPast, restsUntil[site] ?? .distantPast)
            guard mayLeave <= now else {
                earliest = min(earliest ?? mayLeave, mayLeave)
                index += 1
                continue
            }
            restsUntil[site] = nil
            nextStart[site] = now.addingTimeInterval(.random(in: spacing))
            perSite[site, default: 0] += 1
            line.remove(at: index)
            start(page)
        }
        wake?.cancel()
        wake = nil
        guard running.count < maxConcurrent, let earliest else { return }
        wake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.01, earliest.timeIntervalSinceNow)), tolerance: .milliseconds(20))
            guard !Task.isCancelled else { return }
            self?.advance()
        }
    }

    private func start(_ page: Page) {
        let generation = generation, id = page.article.id, read = read
        set(.loading, id)
        let task = Task { [weak self] in
            let outcome = await read(page.article, page.isAsked)
            guard !Task.isCancelled else { return }
            self?.finish(page, outcome, generation: generation)
        }
        running[id] = (page, task)
    }

    private func finish(_ page: Page, _ outcome: Outcome, generation: Int) {
        guard generation == self.generation, !isPaused else { return }
        let id = page.article.id
        running[id] = nil
        switch outcome {
        case .done:
            done.insert(id)
            set(nil, id)
        case .paused(let until):
            restsUntil[page.site] = max(restsUntil[page.site] ?? .distantPast, until.addingTimeInterval(0.5))
            var again = page
            again.isAsked = false
            line.insert(again, at: 0)
            for waiting in line where waiting.site == page.site { set(.resting, waiting.article.id) }
        case .failed(let isGone):
            set(.failed(isGone: isGone), id)
        case .cancelled:
            // Somebody else stopped it; it is asked for again when it is looked at.
            set(nil, id)
        }
        advance()
    }
}
