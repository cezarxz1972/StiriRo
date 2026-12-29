import Foundation

/// The pace of stirileprotv.ro's pages, kept over the whole process.
///
/// The site gives an address only so many pages a minute, of all kinds together: lists, month files
/// and stories. Measured on 29 Dec 2026, one address at a time: 17 pages in every 62 s were all
/// answered (85 of 85), and so was one every 5 s (80 of 80). After 20 to 25 within a minute, half a
/// second or three seconds apart, everything was refused, and the same address still was three and a
/// half minutes later.
///
/// So the pages of the last minute are counted, whoever asked for them, and there are never more than
/// `Pace.burst`. The next one leaves when the oldest of them is a minute old: a wait of seconds, whose
/// end nothing asked for meanwhile moves. The news and what the person opens count as well, but never
/// wait; the cards on screen go before the rest of a search, and whoever reads ahead leaves most of
/// the minute to them.
///
/// Uses no timer: a reader sleeps until its own page may leave, and nothing runs in between.
public actor ProTVRequestPacer {
    /// Who asks for a page, the most pressing first.
    public enum Urgency: Int, Sendable, Comparable, CaseIterable {
        /// A story the person opened, the feed, Latest.
        case now
        /// What a search begins with: it may still owe a page when none is left.
        case first
        /// The next pages of a search.
        case search
        /// The month files of a year, up to a dozen: the cards they bring need pages as well.
        case months
        /// The long rest of a deep reading.
        case further
        /// What a card or a row on screen lacks.
        case visible
        /// Read ahead: bylines nobody looks at yet, the indexes of names and headlines.
        case background

        /// Pages of the minute it leaves to the more pressing ones; below zero, those it may owe.
        /// The fewer, the sooner its turn comes.
        var leaves: Int {
            switch self {
            case .first: -1
            case .now: 0
            case .visible: 1
            case .search: 3
            case .months: 5
            case .further: 8
            case .background: 10
            }
        }

        /// Whose reading gives way when one is part of another. Not the order of their turns: what a
        /// card on screen lacks goes before the next pages of a search (`leaves`).
        public static func < (a: Urgency, b: Urgency) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Pace: Sendable {
        /// Pages that may leave within `window`.
        public var burst: Int
        /// Seconds until a page no longer counts.
        public var window: TimeInterval
        /// Pages under way at the same time; what never waits is not held back by it.
        public var concurrent: Int
        /// Seconds between the starts of two pages.
        public var breath: ClosedRange<TimeInterval>

        public init(burst: Int = 16, window: TimeInterval = 62, concurrent: Int = 2, breath: ClosedRange<TimeInterval> = 0.35...0.6) {
            self.burst = max(1, burst)
            self.window = window
            self.concurrent = max(1, concurrent)
            self.breath = breath
        }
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
    /// When the pages of the last minute left, the oldest first.
    private var sent: [Date] = []
    private var underWay = 0
    private var line: [Waiter] = []
    private var lastID = 0
    private var nextStart = Date.distantPast
    /// 1 while the site answers well, up to 2 after a refusal or slow answers: everything goes that
    /// much slower, and a little faster again with every good answer.
    private var care = 1.0
    /// A list takes about 2.5 s; from here on the site is struggling.
    static let slowAnswer: TimeInterval = 6
    /// Month files leave a few at a time, so that the cards of the first ones find pages left.
    static let monthsAtOnce = 5, monthsApart: TimeInterval = 15
    /// Pages that may still leave in the minute after a refusal: enough to begin a search, which finds
    /// out what still answers.
    static let afterRefusal = 1

    public init(pace: Pace = Pace()) {
        self.pace = pace
    }

    // MARK: The minute

    private var window: TimeInterval { pace.window * care }

    /// Pages that may leave right now; negative when what never waits took more than there were.
    public func balance(now: Date = .now) -> Int {
        let window = window
        return pace.burst - sent.count { now.timeIntervalSince($0) < window }
    }

    /// How long until a reader this pressing may send a page.
    public func wait(as urgency: Urgency, now: Date = .now) -> TimeInterval {
        guard urgency > .now else { return 0 }
        let rest = wait(for: pace.burst - min(urgency.leaves, pace.burst - 1), within: window, now: now)
        return urgency == .months && pace.burst > Self.monthsAtOnce ? max(rest, wait(for: Self.monthsAtOnce, within: min(window, Self.monthsApart), now: now)) : rest
    }

    /// How long until fewer than `most` pages left within `window`.
    private func wait(for most: Int, within window: TimeInterval, now: Date) -> TimeInterval {
        let counted = sent.filter { now.timeIntervalSince($0) < window }
        guard counted.count >= most else { return 0 }
        return max(0, counted[counted.count - most].addingTimeInterval(window).timeIntervalSince(now))
    }

    /// The same for a reader that does other things meanwhile. Whoever reads ahead comes back when the
    /// whole minute is free, for a few pages together, instead of every few seconds for one.
    func rest(as urgency: Urgency, now: Date = .now) -> TimeInterval {
        let wait = wait(as: urgency, now: now)
        guard wait > 0, urgency == .background, let last = sent.last else { return wait }
        return max(wait, last.addingTimeInterval(window).timeIntervalSince(now))
    }

    /// A page that leaves now, whatever was sent before.
    func pay(now: Date = .now) {
        // Twice the time of a page: `care` may still make the minute longer.
        sent.removeAll { now.timeIntervalSince($0) >= pace.window * 2 }
        sent.append(now)
    }

    /// Takes a page if a reader this pressing may send one, for whoever has other things to do than wait.
    func claim(as urgency: Urgency, now: Date = .now) -> Bool {
        guard wait(as: urgency, now: now) == 0 else { return false }
        pay(now: now)
        return true
    }

    /// A page that was counted and never sent.
    func refund() {
        _ = sent.popLast()
    }

    /// The site refused a page: hardly anything leaves for the next minute, and what follows is slower.
    func refused(now: Date = .now) {
        care = max(care, 1.5)
        sent += Array(repeating: now, count: max(0, balance(now: now) - Self.afterRefusal))
    }

    private func answered(in time: TimeInterval) {
        care = time > Self.slowAnswer ? min(2, care * 1.25) : max(1, care * 0.85)
    }

    /// The person asks again: a page may leave at once.
    func grant(now: Date = .now) {
        while balance(now: now) < 1, !sent.isEmpty { sent.removeFirst() }
    }

    /// Another network: the site judges the address, and this one is new.
    func reset() {
        sent = []
        care = 1
    }

    // MARK: Turns

    /// Runs one request in its turn: never more pages than the minute allows, at most two under way,
    /// with a breath in between. The wait for its turn is not part of the time a request takes.
    /// - Parameters:
    ///   - patience: longest wait for that; past it `Impatient` is thrown.
    ///   - isPaid: the page was already counted with `claim`.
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
        if isAnswered { answered(in: time / .seconds(1)) }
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
        guard let next = line.indices.min(by: { (line[$0].urgency.leaves, line[$0].id) < (line[$1].urgency.leaves, line[$1].id) }) else {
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
