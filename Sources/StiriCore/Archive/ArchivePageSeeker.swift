import Foundation

/// Finds the page of a newest-first listing where a past period begins, in a handful of requests.
///
/// Pages 1, 2, 3… of "klaus iohannis" on Digi24 are all from this year; 2019 is on page 900. The
/// seeker reads a few pages' dates and closes in on it with guesses drawn from the dates already
/// seen (about 6 requests for 350 pages, 8 for 5,000).
/// Every probe is one page request, at most `maxProbes`, and cancelling the task stops it.
public enum ArchivePageSeeker {
    public static let maxProbes = 10

    /// Dates printed on one listing page.
    public struct Span: Sendable, Equatable {
        public var newest: Date
        public var oldest: Date
        /// Last page of the listing, when this page's paging links say.
        public var lastPage: Int?

        public init(newest: Date, oldest: Date, lastPage: Int? = nil) {
            self.newest = newest
            self.oldest = oldest
            self.lastPage = lastPage
        }
    }

    public enum Probe: Sendable, Equatable {
        case span(Span)
        /// Past the last page (404, or no dated story at all).
        case beyondEnd
        case failed
    }

    public struct Result: Sendable, Equatable {
        /// First page to read. Pages before it are all newer than the period, so nothing is
        /// skipped even when the probes ran out early (it is then a little too new).
        public var page: Int
        public var probes: Int
        /// false when the whole archive is newer than the period: there is nothing to read.
        public var reachesPeriod: Bool
        /// false when not even the first page is there.
        public var exists = true
    }

    /// - Parameters:
    ///   - end: first instant after the period; the page wanted is the first one that holds a
    ///     story older than this.
    ///   - lastPage: total pages, when known.
    ///   - estimate: a first guess of the page, when the outlet's pace is known.
    public static func seek(before end: Date, lastPage: Int? = nil, estimate: Int? = nil, maxProbes: Int = maxProbes,
                            probe: @Sendable (Int) async -> Probe) async -> Result {
        var low = 1                         // every page below is known to be too new
        var high = lastPage                 // the wanted page is not above this
        var isHighGuessed = false           // `high` only means the page after it does not exist
        var isHighSeen = false              // `high` was read and reaches the period
        var newer: (page: Int, date: Date)? // closest page known to be too new
        var older: (page: Int, date: Date)? // closest page known to reach the period
        // A side that keeps its place twice in a row counts half as much the next time, so the
        // guesses close in from both sides however unevenly the outlet published.
        var weights = (newer: 1.0, older: 1.0)
        var wasOlder: Bool?
        var probes = 0
        var next = 1

        while probes < maxProbes, !Task.isCancelled {
            probes += 1
            let isOlder: Bool
            switch await probe(next) {
            case .failed:
                return Result(page: low, probes: probes, reachesPeriod: true)
            case .beyondEnd:
                guard next > 1 else { return Result(page: 1, probes: probes, reachesPeriod: false, exists: false) }
                high = next - 1
                isHighSeen = false
                isHighGuessed = true
                isOlder = true
            case .span(let span):
                isOlder = span.oldest < end
                if isOlder {
                    high = next
                    isHighSeen = true
                    older = (next, span.oldest)
                } else {
                    low = next + 1
                    newer = (next, span.oldest)
                    // Paging links may show only the pages nearby: the limit moves as we do.
                    if !isHighSeen, let last = span.lastPage { high = max(high ?? 0, last) }
                }
            }
            if isOlder == wasOlder {
                if isOlder { weights.newer /= 2 } else { weights.older /= 2 }
            } else {
                weights = (1, 1)
            }
            wasOlder = isOlder

            if let high {
                if low > high { return Result(page: high, probes: probes, reachesPeriod: isHighSeen) }
                // Walking through two pages costs no more than another probe or two.
                if isHighSeen, high - low <= 2 { return Result(page: low, probes: probes, reachesPeriod: true) }
            }
            if probes == 1, let estimate {
                next = min(max(estimate, low), high ?? .max)
            } else if let newer, let older, let high {
                let above = newer.date.timeIntervalSince(end) * weights.newer, below = end.timeIntervalSince(older.date) * weights.older
                let fraction = above + below > 0 ? above / (above + below) : 0.5
                let guess = newer.page + Int((Double(older.page - newer.page) * fraction).rounded())
                let margin = high - low > 6 ? max(1, (high - low) / 20) : 0
                next = max(low + margin, min(guess, high - margin))
            } else if let high {
                // Only too-new pages so far: the last page shows the archive's pace at once.
                next = isHighGuessed ? (low + high) / 2 : high
            } else {
                // Nothing says how long the listing is.
                next = max(low, (newer?.page ?? 1) * 4)
            }
        }
        return Result(page: low, probes: probes, reachesPeriod: true)
    }
}
