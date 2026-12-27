import Foundation

/// A search that names a month, a year or a stretch of time, optionally with words
/// ("decembrie 2014", "inundații mai 2012", "iohannis 2014 - 2016").
public struct PeriodQuery: Hashable, Sendable {
    public var period: ArchiveDateFilter
    /// The other words, spelled as typed. Empty = everything published in the period.
    public var keywords: String
}

/// Reads the period typed among the words of a search. Single days belong to `DateQueryParser`.
///
/// Alone, anything `ArchiveDateFilter.parse` reads is a period. Next to other words a month needs its
/// year ("mai 2012", "12.2014"), and a bare year stays a word ("buget 2027") unless it is introduced
/// as a time: "anul 2014", "din 2014", "în 2014". Years nobody can have news from are words too.
public enum PeriodQueryParser {
    public static func parse(_ text: String, now: Date = .now) -> PeriodQuery? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, raw.count <= 200, DateQueryParser.parse(raw, now: now) == nil || isRange(raw, now: now) else { return nil }
        if let period = ArchiveDateFilter.parse(raw, now: now), !period.isSingleDay, isPlausible(period, now: now) {
            return PeriodQuery(period: period, keywords: "")
        }
        let typed = raw.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\t" || $0 == "\n" }).map(String.init)
        let tokens = typed.map { RomanianText.foldKeepingPunctuation($0).lowercased() }
        guard typed.count > 1 else { return nil }
        for index in tokens.indices {
            for length in [2, 1] where index + length <= tokens.count {
                guard let period = period(Array(tokens[index..<(index + length)]), now: now) else { continue }
                var first = index
                // "din luna mai 2012" is said about the time, not searched for.
                while first > 0, fillers.contains(tokens[first - 1]) { first -= 1 }
                var kept = typed
                kept.removeSubrange(first..<(index + length))
                return PeriodQuery(period: period, keywords: kept.joined(separator: " "))
            }
        }
        return nil
    }

    private static let fillers: Set<String> = ["in", "din", "luna", "lunii", "anul", "anului"]

    /// "mai 2012", "12.2014" or "anul 2014".
    private static func period(_ tokens: [String], now: Date) -> ArchiveDateFilter? {
        if tokens.count == 1 {
            guard tokens[0].contains(where: { "./-".contains($0) }) else { return nil }
        } else if DateQueryParser.monthNumber(tokens[0]) == nil {
            guard fillers.contains(tokens[0]), !tokens[0].hasPrefix("lun") else { return nil }
            guard tokens[1].count == 4, let year = Int(tokens[1]) else { return nil }
            return isPlausible(.year(year), now: now) ? .year(year) : nil
        }
        guard let period = ArchiveDateFilter.parse(tokens.joined(separator: " "), now: now), !period.isSingleDay else { return nil }
        return isPlausible(period, now: now) ? period : nil
    }

    /// "1.03.2021 - 15.03.2021" holds two days: a stretch, not a day with words.
    private static func isRange(_ text: String, now: Date) -> Bool {
        ArchiveDateFilter.parse(text, now: now).map { !$0.isSingleDay } ?? false
    }

    private static func isPlausible(_ period: ArchiveDateFilter, now: Date) -> Bool {
        guard let first = period.firstDay, let last = period.lastDay else { return false }
        return first <= CalendarDay(containing: now) && last.year >= ArchiveDateFilter.earliestYear
    }
}
