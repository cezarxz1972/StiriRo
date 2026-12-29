import Foundation

/// A stretch of days for one question to Google News (`after:` and `before:`).
public struct NewsSearchWindow: Hashable, Sendable {
    /// Most stories one answer of the feed holds.
    static let feedLimit = 100
    static let firstYear = 2008

    /// First day, "2012-01-01".
    let from: String
    /// First day after it.
    let to: String
    private let year: Int
    private let month: Int
    private let months: Int

    init(years: ClosedRange<Int>) {
        self.init(year: years.lowerBound, month: 1, months: years.count * 12)
    }

    private init(year: Int, month: Int, months: Int) {
        self.year = year
        self.month = month
        self.months = months
        let end = year * 12 + month - 1 + months
        from = String(format: "%04d-%02d-01", year, month)
        to = String(format: "%04d-%02d-01", end / 12, end % 12 + 1)
    }

    /// The shorter stretches it is made of, newest first: years, then quarters, then months; none for a month.
    var parts: [NewsSearchWindow] {
        let length = months > 12 ? 12 : months > 3 ? 3 : 1
        guard length < months else { return [] }
        return stride(from: 0, to: months, by: length).reversed().map { offset in
            let start = year * 12 + month - 1 + offset
            return NewsSearchWindow(year: start / 12, month: start % 12 + 1, months: length)
        }
    }

    /// What "Caută în toți anii" has read and what is left, so it can stop anywhere and go on from there.
    ///
    /// A pass has at most `passLimit` stretches. The first one covers every year since 2008, the older
    /// the wider; the shorter stretches of the ones that came back full wait in `older` until the
    /// person asks for them.
    struct Plan: Sendable {
        static let passLimit = 6
        /// Years in each stretch of the first pass, newest first; the last one takes all the rest.
        private static let firstPass = [1, 1, 2, 3, 5]

        /// Stretches of this pass still to be read, the next one first.
        private(set) var remaining: [NewsSearchWindow] = []
        /// Shorter stretches for the next passes.
        private(set) var older: [NewsSearchWindow] = []
        /// Stretches of this pass already read.
        private(set) var done = 0
        private let today: String

        init(now: Date) {
            let day = CalendarDay(containing: now)
            today = String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
            var last = day.year
            for years in Self.firstPass where last >= NewsSearchWindow.firstYear {
                let first = max(NewsSearchWindow.firstYear, last - years + 1)
                remaining.append(NewsSearchWindow(years: first...last))
                last = first - 1
            }
            if last >= NewsSearchWindow.firstYear { remaining.append(NewsSearchWindow(years: NewsSearchWindow.firstYear...last)) }
        }

        var next: NewsSearchWindow? { remaining.first }
        var total: Int { done + remaining.count }

        /// - Parameter isFull: Google News cut the list, so there is more inside.
        mutating func complete(_ window: NewsSearchWindow, isFull: Bool) {
            guard let index = remaining.firstIndex(of: window) else { return }
            remaining.remove(at: index)
            done += 1
            // Nothing was published yet in the months to come.
            if isFull { older += window.parts.filter { $0.from <= today } }
        }

        /// Takes the next shorter stretches, once this pass is read to its end.
        mutating func startNextPass() {
            guard remaining.isEmpty, !older.isEmpty else { return }
            remaining = Array(older.prefix(Self.passLimit))
            older.removeFirst(remaining.count)
            done = 0
        }
    }
}

/// How far "Caută în toți anii" got.
public struct AllYearsProgress: Hashable, Sendable {
    /// The search in the text of the stories (GDELT), with what it found so far.
    public enum Texts: Hashable, Sendable {
        case searching(found: Int)
        case found(Int)
        /// GDELT refused or did not answer.
        case unavailable(found: Int)
        case stopped(found: Int)
        /// Nothing in the search that GDELT can look for (only one or two letters).
        case unsuitable

        /// Whether asking again may bring more.
        public var canRetry: Bool {
            switch self {
            case .unavailable, .stopped: true
            case .searching, .found, .unsuitable: false
            }
        }
    }

    /// Google News is being asked.
    public internal(set) var isReading = false
    /// Stretches of time read, of those of this pass.
    public internal(set) var done = 0
    public internal(set) var total = 0
    /// Shorter stretches that can be read next.
    public internal(set) var older = 0
    public internal(set) var texts = Texts.searching(found: 0)
    /// Google News stopped answering before the end.
    public internal(set) var failure: NewsSearchFailure?

    public init() {}

    /// Stretches of this pass left out by a stop or a refusal.
    public var remaining: Int { total - done }
    public var isRunning: Bool {
        if case .searching = texts { return true }
        return isReading
    }

    // MARK: In words

    /// "Google News 4/6 · GDELT…"
    public var summary: String {
        var google = "Google News \(done)/\(total)"
        if failure != nil {
            google += ", apoi nu a mai răspuns"
        } else if !isReading, remaining > 0 {
            google += ", oprit"
        }
        let gdelt = switch texts {
        case .searching(0): "GDELT…"
        case .searching(let found): "GDELT: \(found) în textul știrilor…"
        case .found(let found): "GDELT: \(found) în textul știrilor"
        case .unavailable(0): "GDELT nu răspunde acum"
        case .unavailable(let found): "GDELT: \(found) în textul știrilor, apoi nu a mai răspuns"
        case .stopped(0): "GDELT oprit"
        case .stopped(let found): "GDELT: \(found) în textul știrilor, oprit"
        case .unsuitable: "GDELT cere cuvinte mai lungi"
        }
        return "\(google) · \(gdelt)"
    }

    /// The button that goes on with Google News: what a stop or a refusal left out, or else shorter
    /// stretches; nil while it is being asked and when everything was read.
    public var continueTitle: String? {
        if isReading { return nil }
        if remaining > 0 { return remaining == 1 ? "Continuă (1 interval rămas)" : "Continuă (\(remaining) intervale rămase)" }
        return older > 0 ? "Încarcă mai vechi" : nil
    }
}
