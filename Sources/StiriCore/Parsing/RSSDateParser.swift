import Foundation

/// Parses RFC 822 (`Sat, 12 Dec 2026 22:59:22 +0200`) and ISO 8601 feed dates.
struct RSSDateParser {
    private let rfc822: DateFormatter
    private let rfc822NoSeconds: DateFormatter

    init() {
        rfc822 = Self.makeFormatter("EEE, dd MMM yyyy HH:mm:ss Z")
        rfc822NoSeconds = Self.makeFormatter("EEE, dd MMM yyyy HH:mm Z")
    }

    func date(from string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if let date = rfc822.date(from: trimmed) ?? rfc822NoSeconds.date(from: trimmed) {
            return date
        }
        return try? Date(trimmed, strategy: .iso8601)
    }

    private static func makeFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = format
        return formatter
    }
}
