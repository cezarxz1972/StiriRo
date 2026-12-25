import Foundation

/// A stretch of days for one question to Google News (`after:` and `before:`).
public struct NewsSearchWindow: Hashable, Sendable {
    /// Most stories one answer of the feed holds.
    static let feedLimit = 100
    static let firstYear = 2008
    /// Most questions one "Caută în toți anii" asks.
    static let maxRequests = 90

    enum Span: Sendable { case year, quarter, month }

    /// First day, "2012-01-01".
    let from: String
    /// First day after it.
    let to: String
    let span: Span
    let year: Int
    let month: Int

    init?(span: Span, year: Int, month: Int) {
        let months = switch span {
        case .year: 12
        case .quarter: 3
        case .month: 1
        }
        guard (1...12).contains(month), month + months <= 13 else { return nil }
        let end = month + months
        from = String(format: "%04d-%02d-01", year, month)
        to = end > 12 ? String(format: "%04d-01-01", year + 1) : String(format: "%04d-%02d-01", year, end)
        self.span = span
        self.year = year
        self.month = month
    }

    /// The shorter stretches it is made of, newest first; none for a month.
    var parts: [NewsSearchWindow] {
        switch span {
        case .year: [10, 7, 4, 1].compactMap { NewsSearchWindow(span: .quarter, year: year, month: $0) }
        case .quarter: [2, 1, 0].compactMap { NewsSearchWindow(span: .month, year: year, month: month + $0) }
        case .month: []
        }
    }

    /// Every year first, newest first, then the parts of the ones that were cut.
    struct Plan: Sendable {
        private var queue: [NewsSearchWindow]
        private var asked = 0

        init(now: Date) {
            let year = CalendarDay(containing: now).year
            queue = (NewsSearchWindow.firstYear...max(NewsSearchWindow.firstYear, year)).reversed().compactMap { NewsSearchWindow(span: .year, year: $0, month: 1) }
        }

        var total: Int { asked + min(queue.count, NewsSearchWindow.maxRequests - asked) }

        mutating func next() -> NewsSearchWindow? {
            guard asked < NewsSearchWindow.maxRequests, !queue.isEmpty else { return nil }
            asked += 1
            return queue.removeFirst()
        }

        mutating func split(_ window: NewsSearchWindow) { queue += window.parts }
    }
}

/// How far "Caută în toți anii" got.
public struct AllYearsProgress: Hashable, Sendable {
    /// The search in the text of the stories (GDELT).
    public enum Texts: Hashable, Sendable {
        case searching
        case found(Int)
        case unavailable
    }

    public var isRunning = true
    /// Stretches of time asked for, of all planned.
    public var done = 0
    public var total: Int
    public var texts = Texts.searching
    /// Google News stopped answering before the end.
    public var failure: NewsSearchFailure?
}
