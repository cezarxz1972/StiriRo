import Foundation
import StiriCore

/// Romanian date strings used across the UI.
enum RomanianDate {
    static let locale = Locale(identifier: "ro_RO")

    // Built once: these run for every card, row and footer on each render, so no formatter,
    // calendar or array is allocated inside a SwiftUI `body` or a scrolling row.
    private static let bucharest: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = CalendarDay.timeZone
        return calendar
    }()
    private static let months = ["Ian", "Feb", "Mar", "Apr", "Mai", "Iun", "Iul", "Aug", "Sep", "Oct", "Noi", "Dec"]
    /// Romanian time everywhere, like the outlets: with the Mac set to another time zone, one row
    /// showed two different clocks.
    private static let romania: Date.FormatStyle = {
        var style = Date.FormatStyle.dateTime.locale(locale)
        style.timeZone = CalendarDay.timeZone
        return style
    }()
    private static let dayMonthWide = romania.day().month(.wide)
    private static let dayMonthShort = romania.day().month(.abbreviated)
    private static let dayMonthYearShort = romania.day().month(.abbreviated).year()
    private static let fullStyle = romania.day().month(.wide).year().hour().minute()
    private static let archiveStyle = romania.day().month(.wide).year()
    private static let hourMinuteStyle = romania.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
    private static let clockStyle = romania.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)

    /// "13 Decembrie" — month capitalized like the Apple News masthead.
    static func masthead(_ date: Date) -> String {
        let text = date.formatted(dayMonthWide)
        return text.split(separator: " ").map { part in
            part.first?.isLetter == true ? part.prefix(1).uppercased() + part.dropFirst() : String(part)
        }.joined(separator: " ")
    }

    /// Shown while an article's publication date is still being read from its page.
    static let verifying = "Se verifică data…"

    /// "acum 25 min", "acum 3 ore", "ieri", "acum 4 zile", for a *verified* date. "chiar acum"
    /// only when the real publication time is less than 60 seconds old.
    static func relative(_ date: Date, now: Date = .now) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        let minutes = Int(seconds / 60)
        switch minutes {
        case ..<1: return "chiar acum"
        case ..<60: return "acum \(minutes) min"
        case ..<120: return "acum o oră"
        case ..<(24 * 60):
            let hours = minutes / 60
            return hours < 20 ? "acum \(hours) ore" : "acum \(hours) de ore"
        case ..<(48 * 60): return "ieri"
        default:
            let days = minutes / (24 * 60)
            return days < 20 ? "acum \(days) zile" : shortDay(date, now: now)
        }
    }

    /// "12 decembrie 2026, 19:33"
    static func full(_ date: Date) -> String {
        date.formatted(fullStyle)
    }

    /// The same for a date of which maybe only the day is known ("12 decembrie 2010"); nil when
    /// nothing is.
    static func full(_ verified: VerifiedDate?) -> String? {
        guard let verified, verified.precision != .unknown else { return nil }
        return verified.precision == .day ? verified.date.formatted(archiveStyle) : full(verified.date)
    }

    /// "14 Mai 2023" — exact calendar date for archive results.
    static func archive(_ date: Date) -> String {
        let text = date.formatted(archiveStyle)
        return text.split(separator: " ").map { part in
            part.first?.isLetter == true ? part.prefix(1).uppercased() + part.dropFirst() : String(part)
        }.joined(separator: " ")
    }

    /// Recent items read relatively; anything older than a week shows its full date.
    static func smart(_ date: Date, now: Date = .now) -> String {
        now.timeIntervalSince(date) < 7 * 24 * 3600 ? relative(date, now: now) : archive(date)
    }

    /// "5 Dec 2023 · 14:22" in Bucharest time (date-archive rows). Agerpres digest items only
    /// carry a day (stored at 12:00:00 exactly), so they show the date alone.
    static func dayAndTime(_ date: Date) -> String {
        let c = bucharest.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let month = months[max(0, min(11, (c.month ?? 1) - 1))]
        let day = "\(c.day ?? 1) \(month) \(c.year ?? 2000)"
        if c.hour == 12 && c.minute == 0 && c.second == 0 { return day }
        return day + String(format: " · %02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// A verified date relative to now (a day-only date reads as its calendar date, never a
    /// time), or nil when the date is unknown: callers then show `verifying` or nothing.
    static func relative(_ verified: VerifiedDate?, now: Date = .now) -> String? {
        guard let verified, verified.precision != .unknown else { return nil }
        if verified.precision == .day { return exact(verified) }
        return relative(verified.date, now: now)
    }

    /// `smart` for a verified date (nil when unknown).
    static func smart(_ verified: VerifiedDate?, now: Date = .now) -> String? {
        guard let verified, verified.precision != .unknown else { return nil }
        if verified.precision == .day { return exact(verified) }
        return smart(verified.date, now: now)
    }

    /// Exact Romanian date in Bucharest time: "13 Dec 2026 · 21:37", or "17 Mai 2026" when only
    /// the day is known. nil when the date is unknown.
    static func exact(_ verified: VerifiedDate?) -> String? {
        guard let verified, verified.precision != .unknown else { return nil }
        let c = bucharest.dateComponents([.year, .month, .day, .hour, .minute], from: verified.date)
        let month = months[max(0, min(11, (c.month ?? 1) - 1))]
        let day = "\(c.day ?? 1) \(month) \(c.year ?? 2000)"
        if verified.precision == .day { return day }
        return day + String(format: " · %02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// "14:05" today, "12 dec. 14:05" on an earlier day (revision times).
    static func hourMinute(_ date: Date, now: Date = .now) -> String {
        let time = date.formatted(hourMinuteStyle)
        guard !bucharest.isDate(date, inSameDayAs: now) else { return time }
        return "\(shortDay(date, now: now)) \(time)"
    }

    /// "12 dec.", or "12 dec. 2014" for a day of another year: an old story never reads as this year's.
    private static func shortDay(_ date: Date, now: Date) -> String {
        date.formatted(bucharest.isDate(date, equalTo: now, toGranularity: .year) ? dayMonthShort : dayMonthYearShort)
    }

    /// "14:09" today, "23 Dec, 14:09" on an earlier day, "23 Dec 2014, 14:09" in another year, in
    /// Bucharest time.
    static func stamp(_ date: Date, now: Date = .now) -> String {
        let c = bucharest.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let time = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        guard !bucharest.isDate(date, inSameDayAs: now) else { return time }
        let year = bucharest.isDate(date, equalTo: now, toGranularity: .year) ? "" : " \(c.year ?? 2000)"
        return "\(c.day ?? 1) \(months[max(0, min(11, (c.month ?? 1) - 1))])\(year), \(time)"
    }

    /// Latest: "14:09:31" today, with the day in front on earlier ones ("23 Dec, 14:09"), so
    /// yesterday's story never reads as today's.
    static func wireTime(_ date: Date, now: Date = .now) -> String {
        bucharest.isDate(date, inSameDayAs: now) ? clock(date) : stamp(date, now: now)
    }

    /// "01:44:42"
    static func clock(_ date: Date) -> String {
        date.formatted(clockStyle)
    }

    /// "acum 24 sec", "acum 3 min", then `relative`.
    static func live(_ date: Date, now: Date = .now) -> String {
        let seconds = Int(max(0, now.timeIntervalSince(date)))
        if seconds < 60 { return "acum \(seconds) sec" }
        return relative(date, now: now)
    }
}
