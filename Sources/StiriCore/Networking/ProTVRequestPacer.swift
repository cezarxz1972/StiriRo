import Foundation

/// The pace of stirileprotv.ro's pages, kept over the whole process.
///
/// The site gives an address only so many pages in a short time, then refuses all of them for some
/// minutes. Measured on 29 Dec 2026, one address at a time: 26 pages one after another in 58 s were
/// answered and the 27th was refused, with every other page of the site; of month files at two a
/// second, 20 were answered; 75 pages, lists, month
/// files and stories, ten at first and then one every 5 s, were all answered.
///
/// So pages are paid from a purse: `Pace.burst` of them may leave almost at once, and one more comes
/// back every few seconds. An empty purse is a wait of seconds. It is not a window that shuts for
/// minutes and whose end moves with every page asked for. The news and what the person opens pay as
/// well, but never wait; whoever reads ahead leaves most of the purse to a search.
///
/// Uses no timer: a reader sleeps until its own page may leave, and nothing runs in between.
public actor ProTVRequestPacer {
    /// Who asks for a page, the most pressing first.
    public enum Urgency: Int, Sendable, Comparable, CaseIterable {
        /// A story the person opened, the feed, Latest.
        case now
        /// What a search begins with: when the purse is empty it may still owe a page or two.
        case first
        /// The next pages of a search.
        case search
        /// The long rest of a deep reading.
        case further
        /// What a card or a row on screen lacks.
        case visible
        /// Read ahead: bylines nobody looks at yet, the indexes of names and headlines.
        case background

        /// Pages it leaves in the purse for the more pressing ones; below zero, those it may owe.
        var leaves: Double {
            switch self {
            case .first: -2
            case .now, .search: 0
            case .further: 4
            case .visible: 5
            case .background: 7
            }
        }

        public static func < (a: Urgency, b: Urgency) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Pace: Sendable {
        /// Pages that may leave almost at once.
        public var burst: Double
        /// Seconds until one more may.
        public var refill: TimeInterval
        /// Pages under way at the same time; what never waits is not held back by it.
        public var concurrent: Int
        /// Seconds between the starts of two pages.
        public var breath: ClosedRange<TimeInterval>
        /// Pages that never wait may still owe this many when the purse is empty.
        public var debt: Double

        public init(burst: Double = 13, refill: TimeInterval = 8, concurrent: Int = 2, breath: ClosedRange<TimeInterval> = 0.35...0.6, debt: Double = 4) {
            self.burst = max(1, burst)
            self.refill = refill
            self.concurrent = max(1, concurrent)
            self.breath = breath
            self.debt = max(0, debt)
        }

        /// Stories on screen: a dozen cards at once and as many again while scrolling, then one every
        /// second and a half, three under way, 200 to 350 ms apart.
        public static let stories = Pace(burst: 30, refill: 1.5, concurrent: 3, breath: 0.2...0.35)
    }

    /// The page's turn would come later than its reader is ready to wait.
    public struct Impatient: Error {
        public init() {}
    }

    /// How pressing the readings of this task are.
    @TaskLocal public static var urgency: Urgency = .search
    /// The page this task has the turn for: whoever sends it neither waits nor pays again.
    @TaskLocal static var held: URL?

    private struct Waiter {
        var id: Int
        var urgency: Urgency
        var turn: CheckedContinuation<Void, any Error>
    }

    private let pace: Pace
    private var purse: Double
    private var countedAt = Date.distantPast
    private var underWay = 0
    private var line: [Waiter] = []
    private var lastID = 0
    private var nextStart = Date.distantPast
    /// 1 while the site answers well, up to 2 after a refusal or slow answers: everything goes that
    /// much slower, and a little faster again with every good answer.
    private var care = 1.0
    /// A list takes about 2.5 s; from here on the site is struggling.
    static let slowAnswer: TimeInterval = 6
    /// What a refusal leaves in the purse: enough to find out which other kinds of pages still answer.
    static let afterRefusal = 3.0

    public init(pace: Pace = Pace()) {
        self.pace = pace
        purse = pace.burst
    }

    // MARK: The purse

    /// Pages that may leave right now; negative when some are owed.
    public func balance(now: Date = .now) -> Double {
        min(pace.burst, purse + max(0, now.timeIntervalSince(countedAt)) / (pace.refill * care))
    }

    private func settle(_ now: Date) {
        purse = balance(now: now)
        countedAt = max(countedAt, now)
    }

    /// How long until the purse has a page for a reader this pressing.
    public func wait(as urgency: Urgency, now: Date = .now) -> TimeInterval {
        guard urgency > .now else { return 0 }
        let missing = 1 + urgency.leaves - balance(now: now)
        return missing < 0.001 ? 0 : missing * pace.refill * care
    }

    /// The same for a reader that does other things meanwhile. Whoever reads ahead comes back when
    /// the purse is full, for a few pages together, instead of every few seconds for one.
    func rest(as urgency: Urgency, now: Date = .now) -> TimeInterval {
        let wait = wait(as: urgency, now: now)
        return wait > 0 && urgency == .background ? (pace.burst - balance(now: now)) * pace.refill * care : wait
    }

    /// A page that leaves now, whatever the purse holds.
    func pay(now: Date = .now) {
        settle(now)
        purse = max(-pace.debt, purse - 1)
    }

    /// Pays for a page if the purse has one for a reader this pressing, for whoever has other things
    /// to do than wait.
    func claim(as urgency: Urgency, now: Date = .now) -> Bool {
        guard wait(as: urgency, now: now) == 0 else { return false }
        pay(now: now)
        return true
    }

    /// A page that was paid for and never sent.
    func refund(now: Date = .now) {
        settle(now)
        purse = min(pace.burst, purse + 1)
    }

    /// The site refused a page: what follows is slower, and from an almost empty purse.
    func refused(now: Date = .now) {
        settle(now)
        purse = min(purse, Self.afterRefusal)
        care = max(care, 1.5)
    }

    private func answered(in time: TimeInterval, now: Date) {
        settle(now)
        care = time > Self.slowAnswer ? min(2, care * 1.25) : max(1, care * 0.85)
    }

    /// The person asks again: a page may leave at once.
    func grant(now: Date = .now) {
        settle(now)
        purse = max(purse, 1)
    }

    /// Another network: the site judges the address, and this one is new.
    func reset() {
        purse = pace.burst
        countedAt = .distantPast
        care = 1
    }

    // MARK: Turns

    /// Runs one request in its turn: never more pages than the purse holds, at most two under way,
    /// with a breath in between. The wait for its turn is not part of the time a request takes.
    /// - Parameters:
    ///   - patience: longest wait for the purse; past it `Impatient` is thrown.
    ///   - isPaid: the page was already paid for with `claim`.
    public nonisolated func run<T: Sendable>(_ url: URL, as urgency: Urgency, patience: TimeInterval = .infinity, isPaid: Bool = false,
                                             _ request: @Sendable () async throws -> T) async throws -> T {
        // Asked for from inside another turn: it goes along with it.
        if let held = Self.held {
            if held != url, !isPaid { await pay() }
            return try await Self.$held.withValue(url) { try await request() }
        }
        try await begin(as: urgency, patience: patience, isPaid: isPaid)
        let start = ContinuousClock.now
        do {
            let answer = try await Self.$held.withValue(url) { try await request() }
            await end(as: urgency, after: start.duration(to: .now), isAnswered: true)
            return answer
        } catch {
            // A page that is not there is an answer like any other.
            await end(as: urgency, after: start.duration(to: .now), isAnswered: HTTPClient.isGone(error))
            throw error
        }
    }

    private func begin(as urgency: Urgency, patience: TimeInterval, isPaid: Bool) async throws {
        do {
            try Task.checkCancellation()
        } catch {
            if isPaid { refund() }
            throw error
        }
        guard urgency > .now else {
            if !isPaid { pay() }
            return
        }
        if !isPaid {
            let deadline = Date.now.addingTimeInterval(patience)
            var pause = wait(as: urgency)
            while pause > 0 {
                guard Date.now.addingTimeInterval(pause) <= deadline else { throw Impatient() }
                try await Task.sleep(for: .seconds(pause))
                pause = wait(as: urgency)
            }
            pay()
        }
        do {
            try await enter(as: urgency)
        } catch {
            refund()
            throw error
        }
        do {
            try await breathe()
        } catch {
            leave()
            refund()
            throw error
        }
    }

    private func end(as urgency: Urgency, after time: Duration, isAnswered: Bool) {
        if isAnswered { answered(in: time / .seconds(1), now: .now) }
        if urgency > .now { leave() }
    }

    /// A little apart from the page before, and never at a fixed beat.
    private func breathe() async throws {
        let now = Date.now, start = max(now, nextStart)
        nextStart = start.addingTimeInterval(.random(in: pace.breath) * care)
        if start > now { try await Task.sleep(for: .seconds(start.timeIntervalSince(now))) }
    }

    private func enter(as urgency: Urgency) async throws {
        guard underWay >= pace.concurrent else {
            underWay += 1
            return
        }
        lastID += 1
        let id = lastID
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                guard !Task.isCancelled else { return continuation.resume(throwing: CancellationError()) }
                line.append(Waiter(id: id, urgency: urgency, turn: continuation))
            }
        } onCancel: {
            Task { [weak self] in await self?.giveUp(id) }
        }
    }

    /// Hands the place to the most pressing reader in line, or frees it.
    private func leave() {
        guard let next = line.indices.min(by: { (line[$0].urgency, line[$0].id) < (line[$1].urgency, line[$1].id) }) else {
            underWay = max(0, underWay - 1)
            return
        }
        line.remove(at: next).turn.resume()
    }

    private func giveUp(_ id: Int) {
        guard let index = line.firstIndex(where: { $0.id == id }) else { return }
        line.remove(at: index).turn.resume(throwing: CancellationError())
    }
}
