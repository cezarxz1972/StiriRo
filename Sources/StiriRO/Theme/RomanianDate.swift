import Foundation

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
}
