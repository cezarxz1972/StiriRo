import Foundation
import StiriCore

/// Romanian date strings used across the UI.
enum RomanianDate {
    static let locale = Locale(identifier: "ro_RO")

    /// "13 Decembrie" — month capitalized like the Apple News masthead.
    static func masthead(_ date: Date) -> String {
        let text = date.formatted(.dateTime.day().month(.wide).locale(locale))
        return text.split(separator: " ").map { part in
            part.first?.isLetter == true ? part.prefix(1).uppercased() + part.dropFirst() : String(part)
        }.joined(separator: " ")
    }

    /// "acum 25 min", "acum 3 ore", "ieri", "acum 4 zile".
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
            return days < 20 ? "acum \(days) zile" : date.formatted(.dateTime.day().month(.abbreviated).locale(locale))
        }
    }

    /// "12 decembrie 2026, 19:33"
    static func full(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.wide).year().hour().minute().locale(locale))
    }

    /// "14 Mai 2023" — exact calendar date for archive results.
    static func archive(_ date: Date) -> String {
        let text = date.formatted(.dateTime.day().month(.wide).year().locale(locale))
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
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = CalendarDay.timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let months = ["Ian", "Feb", "Mar", "Apr", "Mai", "Iun", "Iul", "Aug", "Sep", "Oct", "Noi", "Dec"]
        let month = months[max(0, min(11, (c.month ?? 1) - 1))]
        let day = "\(c.day ?? 1) \(month) \(c.year ?? 2000)"
        if c.hour == 12 && c.minute == 0 && c.second == 0 { return day }
        return day + String(format: " · %02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// "01:44:42"
    /// "14:05" today, "12 dec. 14:05" on an earlier day (revision times).
    static func hourMinute(_ date: Date, now: Date = .now) -> String {
        let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(locale))
        guard !Calendar.current.isDate(date, inSameDayAs: now) else { return time }
        return "\(date.formatted(.dateTime.day().month(.abbreviated).locale(locale))) \(time)"
    }

    static func clock(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits).locale(locale))
    }

    /// "acum 24 sec", "acum 3 min", then `relative`.
    static func live(_ date: Date, now: Date = .now) -> String {
        let seconds = Int(max(0, now.timeIntervalSince(date)))
        if seconds < 60 { return "acum \(seconds) sec" }
        return relative(date, now: now)
    }
}
