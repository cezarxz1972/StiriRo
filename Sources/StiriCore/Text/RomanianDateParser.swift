import Foundation

/// Parses publication dates as Romanian news sites print them, in Europe/Bucharest time:
///
/// - ISO 8601 / `<time datetime>`: `2023-05-14T10:22:31+03:00`
/// - Numeric: `14.05.2023 10:22`, `14-05-2023 10:22`, `pe 23.06.2020 la 23:15`, `14/05/2023`
/// - Long form: `14 Mai 2023`, `2 noiembrie 2024, 18:05`, `Duminică, 14 mai 2023 ora 10:22`
///
/// `precision` says whether the text carried seconds, minutes or only a day, so the Latest wire
/// can substitute a first-seen time when a listing omits seconds.
public enum RomanianDateParser {
    public enum Precision: Int, Sendable, Comparable {
        case day, minute, second
        public static func < (a: Precision, b: Precision) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Result: Sendable, Hashable {
        public var date: Date
        public var precision: Precision
    }

    public static let timeZone = TimeZone(identifier: "Europe/Bucharest") ?? TimeZone(secondsFromGMT: 7200) ?? .gmt

    static let months: [String: Int] = [
        "ianuarie": 1, "ian": 1, "februarie": 2, "feb": 2, "martie": 3, "mar": 3, "aprilie": 4, "apr": 4,
        "mai": 5, "iunie": 6, "iun": 6, "iulie": 7, "iul": 7, "august": 8, "aug": 8,
        "septembrie": 9, "sep": 9, "sept": 9, "octombrie": 10, "oct": 10, "noiembrie": 11, "noi": 11, "nov": 11,
        "decembrie": 12, "dec": 12,
    ]

    public static func date(from text: String) -> Date? { parse(text)?.date }

    public static func parse(_ raw: String) -> Result? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count < 300 else { return nil }
        if let iso = iso8601(text) { return iso }
        if let numeric = numeric(text) { return numeric }
        return longForm(text)
    }

    static func iso8601(_ text: String) -> Result? {
        plainISO8601(text) ?? searchISO8601(text)
    }

    /// "2023-12-04", "2023-12-04T21:00[:05[.123]][Z|+02:00|+0200]" and nothing around it, digit by
    /// digit: sitemaps bring tens of thousands of these, and a regex for each took most of the time.
    static func plainISO8601(_ text: String) -> Result? {
        var text = text
        return text.withUTF8 { bytes in
            var at = 0
            func number(_ digits: Int) -> Int? {
                guard at + digits <= bytes.count else { return nil }
                var value = 0
                for byte in bytes[at..<at + digits] {
                    guard (0x30...0x39).contains(byte) else { return nil }
                    value = value * 10 + Int(byte - 0x30)
                }
                at += digits
                return value
            }
            func skip(_ character: Unicode.Scalar) -> Bool {
                guard at < bytes.count, bytes[at] == UInt8(ascii: character) else { return false }
                at += 1
                return true
            }
            guard let year = number(4), skip("-"), let month = number(2), skip("-"), let day = number(2) else { return nil }
            if at == bytes.count { return make(year: year, month: month, day: day, precision: .day) }
            guard skip("T") || skip(" "), let hour = number(2), skip(":"), let minute = number(2) else { return nil }
            var second: Int?
            if skip(":") {
                guard let value = number(2) else { return nil }
                second = value
            }
            if skip(".") {
                guard number(1) != nil else { return nil }
                while number(1) != nil {}
            }
            var zone = timeZone
            if skip("Z") {
                zone = .gmt
            } else if at < bytes.count {
                let sign = skip("-") ? -1 : 1
                guard sign < 0 || skip("+"), let hours = number(2) else { return nil }
                _ = skip(":")
                guard let minutes = number(2) else { return nil }
                zone = TimeZone(secondsFromGMT: sign * (hours * 3600 + minutes * 60)) ?? timeZone
            }
            guard at == bytes.count else { return nil }
            return make(year: year, month: month, day: day, hour: hour, minute: minute, second: second, timeZone: zone,
                        precision: second == nil ? .minute : .second)
        }
    }

    /// The same anywhere in a longer text.
    static func searchISO8601(_ text: String) -> Result? {
        guard let match = text.firstMatch(of: /(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2}))?(?:\.\d+)?(Z|[+-]\d{2}:?\d{2})?/) else {
            if let day = text.firstMatch(of: /^(\d{4})-(\d{2})-(\d{2})$/) {
                return make(year: Int(day.output.1), month: Int(day.output.2), day: Int(day.output.3), precision: .day)
            }
            return nil
        }
        let (_, y, mo, d, h, mi, s, zone) = match.output
        var tz = timeZone
        if let zone {
            if zone == "Z" {
                tz = .gmt
            } else {
                let digits = zone.dropFirst().replacing(":", with: "")
                let hours = Int(digits.prefix(2)) ?? 0, minutes = Int(digits.suffix(2)) ?? 0
                let sign = zone.first == "-" ? -1 : 1
                tz = TimeZone(secondsFromGMT: sign * (hours * 3600 + minutes * 60)) ?? timeZone
            }
        }
        return make(year: Int(y), month: Int(mo), day: Int(d), hour: Int(h), minute: Int(mi),
                    second: s.flatMap { Int($0) }, timeZone: tz, precision: s == nil ? .minute : .second)
    }

    static func numeric(_ text: String) -> Result? {
        guard let match = text.firstMatch(of: /(\d{1,2})[.\-\/](\d{1,2})[.\-\/](\d{4})(?:[^\d]{1,12}?(\d{1,2}):(\d{2})(?::(\d{2}))?)?/) else { return nil }
        let (_, d, mo, y, h, mi, s) = match.output
        let precision: Precision = s != nil ? .second : (h != nil ? .minute : .day)
        return make(year: Int(y), month: Int(mo), day: Int(d), hour: h.flatMap { Int($0) }, minute: mi.flatMap { Int($0) },
                    second: s.flatMap { Int($0) }, precision: precision)
    }

    static func longForm(_ text: String) -> Result? {
        let folded = RomanianText.normalize(text) // "14 mai 2023 10 22" (punctuation becomes spaces)
        let pattern = /(\d{1,2})\s+([a-z]{3,10})\s+(\d{4})(?:\s+(?:ora\s+|la\s+)?(\d{1,2})\s+(\d{2})(?:\s+(\d{2}))?)?/
        for match in folded.matches(of: pattern) {
            let (_, d, name, y, h, mi, s) = match.output
            guard let month = months[String(name)] else { continue }
            let precision: Precision = s != nil ? .second : (h != nil ? .minute : .day)
            return make(year: Int(y), month: month, day: Int(d), hour: h.flatMap { Int($0) }, minute: mi.flatMap { Int($0) },
                        second: s.flatMap { Int($0) }, precision: precision)
        }
        return nil
    }

    private static func make(
        year: Int?, month: Int?, day: Int?, hour: Int? = nil, minute: Int? = nil, second: Int? = nil,
        timeZone: TimeZone = timeZone, precision: Precision
    ) -> Result? {
        guard let year, let month, let day, (1990...2100).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        if let hour, !(0...23).contains(hour) { return nil }
        if let minute, !(0...59).contains(minute) { return nil }
        if let second, !(0...59).contains(second) { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        // A day-only date sits at noon so it never slips to the previous day in another zone.
        let components = DateComponents(year: year, month: month, day: day,
                                        hour: hour ?? (precision == .day ? 12 : 0), minute: minute ?? 0, second: second ?? 0)
        guard let date = calendar.date(from: components) else { return nil }
        // Calendar silently rolls impossible days over ("31.02" → 3 March); reject them instead.
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        return Result(date: date, precision: precision)
    }
}
