import Foundation

/// One calendar day in Romanian local time (Europe/Bucharest).
public struct CalendarDay: Hashable, Sendable, Comparable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    /// nil when the components do not name a real day (e.g. 31.02.2023).
    public init?(year: Int, month: Int, day: Int) {
        guard (1990...2100).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        var components = DateComponents(year: year, month: month, day: day, hour: 12)
        components.timeZone = Self.timeZone
        guard let date = Self.calendar.date(from: components) else { return nil }
        let check = Self.calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    /// A day written in source code (known valid). Never traps: an impossible literal falls
    /// back to the day containing noon of the 1st of that month.
    static func literal(_ year: Int, _ month: Int, _ day: Int) -> CalendarDay {
        CalendarDay(year: year, month: month, day: day)
            ?? CalendarDay(year: year, month: month, day: 1)
            ?? CalendarDay(containing: Date(timeIntervalSince1970: 0))
    }

    /// The Bucharest calendar day that contains `date`.
    public init(containing date: Date) {
        let parts = Self.calendar.dateComponents([.year, .month, .day], from: date)
        year = parts.year ?? 2000
        month = parts.month ?? 1
        day = parts.day ?? 1
    }

    public static let timeZone = RomanianDateParser.timeZone

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }()

    /// 00:00:00 local time (DST-aware).
    public var start: Date {
        Self.calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 0, minute: 0, second: 0)) ?? .distantPast
    }

    /// 00:00:00 of the next day (exclusive end).
    public var nextStart: Date { adding(days: 1).start }

    /// 23:59:59 local time.
    public var end: Date { nextStart.addingTimeInterval(-1) }

    public var interval: DateInterval { DateInterval(start: start, end: end) }

    /// True when `date` falls between 00:00:00 and 23:59:59 of this day in Bucharest.
    public func contains(_ date: Date) -> Bool { date >= start && date < nextStart }

    public func adding(days: Int) -> CalendarDay {
        let noon = Self.calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) ?? .now
        return CalendarDay(containing: Self.calendar.date(byAdding: .day, value: days, to: noon) ?? noon)
    }

    /// The same day of another year; 28 February for a 29th that year does not have.
    public func inYear(_ year: Int) -> CalendarDay? {
        CalendarDay(year: year, month: month, day: day) ?? CalendarDay(year: year, month: month, day: 28)
    }

    /// 1 = Sunday … 7 = Saturday.
    public var weekday: Int {
        Self.calendar.component(.weekday, from: start.addingTimeInterval(12 * 3600))
    }

    public var isWeekend: Bool { weekday == 1 || weekday == 7 }

    /// "2023-12-05"
    public var iso: String { String(format: "%04d-%02d-%02d", year, month, day) }

    public var description: String { iso }

    static let monthNames = ["ianuarie", "februarie", "martie", "aprilie", "mai", "iunie", "iulie",
                             "august", "septembrie", "octombrie", "noiembrie", "decembrie"]
    static let shortMonthNames = ["ian", "feb", "mar", "apr", "mai", "iun", "iul", "aug", "sep", "oct", "noi", "dec"]

    /// "5 Decembrie 2023" (header pill).
    public var title: String {
        let name = Self.monthNames[month - 1]
        return "\(day) \(name.prefix(1).uppercased() + name.dropFirst()) \(year)"
    }

    /// "Decembrie 2023"
    public static func monthTitle(year: Int, month: Int) -> String {
        let name = monthNames[min(max(month, 1), 12) - 1]
        return "\(name.prefix(1).uppercased() + name.dropFirst()) \(year)"
    }

    /// "5 dec 2023": what the search field shows after day-by-day navigation.
    public var queryText: String { "\(day) \(Self.shortMonthNames[month - 1]) \(year)" }

    public static func < (a: CalendarDay, b: CalendarDay) -> Bool {
        (a.year, a.month, a.day) < (b.year, b.month, b.day)
    }
}

/// A search that names one calendar day, optionally with keywords ("5 dec 2023 buget").
public struct DateQuery: Hashable, Sendable {
    public var day: CalendarDay
    /// Remaining words, used to filter that day's articles. Empty = the whole day.
    public var keywords: String

    public init(day: CalendarDay, keywords: String = "") {
        self.day = day
        self.keywords = keywords
    }

    /// The query text for the same keywords on another day.
    public func text(for day: CalendarDay) -> String {
        keywords.isEmpty ? day.queryText : "\(day.queryText) \(keywords)"
    }

    public var hasKeywords: Bool { !keywords.isEmpty }
}

/// Recognizes a standalone calendar date in the search field (diacritic- and case-insensitive):
///
/// - Romanian month names, full or short, with optional dot: `5 dec 2023`, `05 dec. 2023`,
///   `5 decembrie 2023`, `20 sept 2022`, `3 noi 2021`, `3 nov 2021`
/// - Numeric: `05.12.2023`, `5.12.2023`, `05/12/2023`, `05-12-2023`, `2023-12-05`
/// - Relative: `azi` / `astăzi`, `ieri`, `alaltăieri`
///
/// A bare year or number (`buget 2027`, `5 2023`) is never a date: the day must be fully named.
public enum DateQueryParser {
    public static func parse(_ text: String, now: Date = .now) -> DateQuery? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, raw.count <= 200 else { return nil }
        // Fold diacritics/case but keep the separators numeric dates need.
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "ro_RO"))
            .lowercased()
        var tokens = folded.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\t" || $0 == "\n" }).map(String.init)
        guard !tokens.isEmpty else { return nil }

        var found: CalendarDay?
        var consumed: Range<Int>?

        for index in tokens.indices where found == nil {
            let token = tokens[index]
            // Numeric single-token forms.
            if let day = numeric(token) {
                found = day
                consumed = index..<(index + 1)
                break
            }
            // Relative words.
            if let offset = relative(token) {
                found = CalendarDay(containing: now).adding(days: offset)
                consumed = index..<(index + 1)
                break
            }
            // "5 dec 2023" / "5 dec. 2023" / "5decembrie 2023" are three tokens.
            if index + 2 < tokens.count,
               let dayNumber = Int(token), token.count <= 2,
               let month = monthNumber(tokens[index + 1]),
               tokens[index + 2].count == 4, let year = Int(tokens[index + 2]),
               let day = CalendarDay(year: year, month: month, day: dayNumber) {
                found = day
                consumed = index..<(index + 3)
                break
            }
        }

        guard let day = found, let consumed else { return nil }
        tokens.removeSubrange(consumed)
        // Keywords keep the user's own spelling (with diacritics) for display and matching.
        let originalTokens = raw.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\t" || $0 == "\n" }).map(String.init)
        let keywords: [String]
        if originalTokens.count == tokens.count + consumed.count {
            var kept = originalTokens
            kept.removeSubrange(consumed)
            keywords = kept
        } else {
            keywords = tokens
        }
        return DateQuery(day: day, keywords: keywords.joined(separator: " "))
    }

    static func numeric(_ token: String) -> CalendarDay? {
        if let m = token.wholeMatch(of: /(\d{4})-(\d{1,2})-(\d{1,2})/) {
            return CalendarDay(year: Int(m.output.1) ?? 0, month: Int(m.output.2) ?? 0, day: Int(m.output.3) ?? 0)
        }
        if let m = token.wholeMatch(of: /(\d{1,2})([.\/\-])(\d{1,2})\2(\d{4})/) {
            return CalendarDay(year: Int(m.output.4) ?? 0, month: Int(m.output.3) ?? 0, day: Int(m.output.1) ?? 0)
        }
        return nil
    }

    static func relative(_ token: String) -> Int? {
        switch token {
        case "azi", "astazi": 0
        case "ieri": -1
        case "alaltaieri", "alaltaseara": -2
        default: nil
        }
    }

    static func monthNumber(_ token: String) -> Int? {
        var name = token
        while name.hasSuffix(".") { name.removeLast() }
        guard name.count >= 3 else { return nil }
        return RomanianDateParser.months[name]
    }
}
