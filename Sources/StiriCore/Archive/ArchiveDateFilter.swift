import Foundation

/// The publication period of an archive search, in whole Bucharest days.
public enum ArchiveDateFilter: Hashable, Sendable {
    /// "Oricând"
    case allTime
    case year(Int)
    /// Both days included; a single day has `from == to`.
    case customRange(from: CalendarDay, to: CalendarDay)

    /// The first year any outlet's public archive reaches (Știrile ProTV: 28 July 2008).
    public static let earliestYear = 2008

    public var firstDay: CalendarDay? {
        switch self {
        case .allTime: nil
        case .year(let year): CalendarDay(year: year, month: 1, day: 1)
        case .customRange(let from, let to): min(from, to)
        }
    }

    public var lastDay: CalendarDay? {
        switch self {
        case .allTime: nil
        case .year(let year): CalendarDay(year: year, month: 12, day: 31)
        case .customRange(let from, let to): max(from, to)
        }
    }

    /// A day, a week or a month: short enough to read every story of it.
    public var isAboutAMonth: Bool {
        guard let start, let end else { return false }
        return end.timeIntervalSince(start) <= 32 * 24 * 3600
    }

    /// Midnight that opens the period (nil = no lower bound).
    public var start: Date? { firstDay?.start }
    /// Midnight after its last day (nil = no upper bound).
    public var end: Date? { lastDay?.nextStart }

    public func contains(_ date: Date) -> Bool {
        if let start, date < start { return false }
        if let end, date >= end { return false }
        return true
    }

    /// The period and the span between two days share at least one day.
    public func overlaps(_ first: CalendarDay, _ last: CalendarDay) -> Bool {
        if let lastDay, first > lastDay { return false }
        if let firstDay, last < firstDay { return false }
        return true
    }

    public var isSingleDay: Bool {
        guard case .customRange(let from, let to) = self else { return false }
        return from == to
    }

    /// The period ended long enough ago that an outlet's first pages do not reach it.
    public func isPast(now: Date = .now) -> Bool {
        guard let lastDay else { return false }
        return lastDay < CalendarDay(containing: now).adding(days: -7)
    }

    /// "Oricând", "2023", "14 aug 2023", "1 mai 2022 – 31 mai 2022".
    public var label: String {
        switch self {
        case .allTime: "Oricând"
        case .year(let year): String(year)
        case .customRange(let from, let to):
            from == to ? from.queryText : "\(min(from, to).queryText) – \(max(from, to).queryText)"
        }
    }

    /// `label` as a heading: "Decembrie 2014" for a whole month, "Anul 2014", "14 August 2023".
    public var title: String {
        switch self {
        case .allTime: return "Oricând"
        case .year(let year): return "Anul \(year)"
        case .customRange(let from, let to):
            let first = min(from, to), last = max(from, to)
            if first == last { return first.title }
            guard first.day == 1, last == first.lastOfMonth else { return label }
            return CalendarDay.monthTitle(year: first.year, month: first.month)
        }
    }

    /// The years offered next to "Oricând", newest first.
    public static func recentYears(now: Date = .now, count: Int = 5) -> [Int] {
        let year = CalendarDay(containing: now).year
        return (0..<count).map { year - $0 }
    }

    /// Every year with news, newest first.
    public static func years(now: Date = .now) -> [Int] {
        Array((earliestYear...max(earliestYear, CalendarDay(containing: now).year)).reversed())
    }

    /// Every other year down to `earliestYear` ("Alt an…").
    public static func olderYears(now: Date = .now, after count: Int = 5) -> [Int] {
        let year = CalendarDay(containing: now).year
        return Array((earliestYear...max(earliestYear, year - count)).reversed())
    }

    // MARK: Typed periods

    /// Reads a period typed in Romanian (diacritics and case ignored): "2023", "mai 2022",
    /// "14.08.2023", "14 august 2023", "ieri", and two of them with "–", "-" or "până la" between
    /// ("mai 2022 – iulie 2022", "1.03.2021 - 15.03.2021").
    public static func parse(_ text: String, now: Date = .now) -> ArchiveDateFilter? {
        let folded = RomanianText.foldKeepingPunctuation(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folded.isEmpty, folded.count <= 80 else { return nil }
        if let single = span(folded, now: now) { return filter(single) }
        for separator in [" pana la ", " pana in ", " – ", " — ", " - ", "–", "—", " la ", "-"] {
            let parts = folded.components(separatedBy: separator)
            guard parts.count == 2 else { continue }
            let first = parts[0].hasPrefix("de la ") ? String(parts[0].dropFirst(6)) : parts[0].hasPrefix("din ") ? String(parts[0].dropFirst(4)) : parts[0]
            guard let to = span(parts[1], now: now) else { continue }
            // "mai – iulie 2022": the first part borrows the year of the second.
            guard let from = span(first, now: now) ?? span(first + " \(to.first.year)", now: now) else { continue }
            guard from.first <= to.last else { return nil }
            return filter((from.first, to.last))
        }
        return nil
    }

    private static func filter(_ span: (first: CalendarDay, last: CalendarDay)) -> ArchiveDateFilter {
        let (first, last) = span
        if first.year == last.year, first.month == 1, first.day == 1, last.month == 12, last.day == 31 { return .year(first.year) }
        return .customRange(from: first, to: last)
    }

    /// One year, month or day.
    private static func span(_ raw: String, now: Date) -> (first: CalendarDay, last: CalendarDay)? {
        let text = raw.trimmingCharacters(in: CharacterSet(charactersIn: " ,").union(.whitespaces))
        if let date = DateQueryParser.parse(text, now: now) { return date.hasKeywords ? nil : (date.day, date.day) }
        let words = text.split(separator: " ").map(String.init)
        if words.count == 1, let year = Int(words[0]), words[0].count == 4,
           let first = CalendarDay(year: year, month: 1, day: 1), let last = CalendarDay(year: year, month: 12, day: 31) {
            return (first, last)
        }
        var month: Int?, year: Int?
        if words.count == 2, words[1].count == 4 {
            month = DateQueryParser.monthNumber(words[0])
            year = Int(words[1])
        } else if let match = text.wholeMatch(of: /(\d{1,2})[.\/\-](\d{4})/) {
            month = Int(match.output.1)
            year = Int(match.output.2)
        }
        guard let month, let year, let first = CalendarDay(year: year, month: month, day: 1) else { return nil }
        return (first, first.lastOfMonth)
    }
}

extension CalendarDay {
    /// The last day of this day's month (28 or 29 February included).
    public var lastOfMonth: CalendarDay {
        let next = month == 12 ? CalendarDay(year: year + 1, month: 1, day: 1) : CalendarDay(year: year, month: month + 1, day: 1)
        return next?.adding(days: -1) ?? self
    }
}
