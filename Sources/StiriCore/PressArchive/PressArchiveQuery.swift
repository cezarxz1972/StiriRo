import Foundation

/// What is asked of the 2008-2017 press archive: exact phrases ("Legea 1/2011"), the other words, and
/// the days. The same rules as the web app (`web/lib/archive-2008.js`, `web/public/search-core.js`).
public struct PressArchiveQuery: Hashable, Sendable {
    public static let firstDay = CalendarDay.literal(2008, 1, 1), lastDay = CalendarDay.literal(2017, 12, 31)

    /// As sent to the sites, with straight quotes and without the years.
    public let text: String
    public let from: CalendarDay
    public let to: CalendarDay
    /// Folded; each must appear word for word.
    let phrases: [String]
    /// Folded; short words and numbers must match whole, longer ones may go on ("alegeri" finds "alegerile").
    let words: [String]

    /// Years written in the text ("criza 2009-2012", "buget 2010") win over `from` and `to`.
    public init(_ typed: String, from: CalendarDay = Self.firstDay, to: CalendarDay = Self.lastDay) {
        let typed = typed.replacing(/[„“”«»]/, with: "\"").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let named = Self.years(in: typed)
        text = named?.rest ?? typed
        let days = [named?.from ?? from, named?.to ?? to].map { min(max($0, Self.firstDay), Self.lastDay) }
        self.from = days.min()!
        self.to = days.max()!

        var phrases: [String] = [], words: [String] = []
        for (index, part) in text.split(separator: "\"", omittingEmptySubsequences: false).enumerated() {
            if !index.isMultiple(of: 2) {
                phrases.append(Self.fold(part))
                continue
            }
            for word in part.split(separator: " ") {
                let folded = Self.fold(word)
                // "34/2009" stays together.
                if folded.contains(" "), word.contains(/[\/-]/), word.contains(/\d/) {
                    phrases.append(folded)
                } else {
                    words += folded.split(separator: " ").map(String.init)
                }
            }
        }
        self.phrases = Self.unique(phrases)
        self.words = Self.unique(words)
    }

    public var isEmpty: Bool { phrases.isEmpty && words.isEmpty }

    /// Without quotes, for sites whose search ignores them.
    var plainText: String { text.replacing("\"", with: " ").split(separator: " ").joined(separator: " ") }

    /// "2008–2017", or "2010".
    public var yearsLabel: String { from.year == to.year ? String(from.year) : "\(from.year)–\(to.year)" }

    /// Words and phrases to mark in headlines.
    public var terms: [String] { phrases + words.filter { $0.count >= 2 } }

    // MARK: Matching

    /// Lowercase ASCII letters and digits, one space between words.
    static func fold(_ text: some StringProtocol) -> String {
        String(text).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.joined(separator: " ")
    }

    /// The sites also answer with stories that hold only some of the words, or a phrase in pieces.
    func matches(folded: String) -> Bool {
        let text = " \(folded) "
        return phrases.allSatisfy { text.contains(" \($0) ") }
            && words.allSatisfy { text.contains(Self.isWhole($0) ? " \($0) " : " \($0)") }
    }

    static func isWhole(_ word: String) -> Bool { word.count < 4 || word.allSatisfy(\.isNumber) }

    /// Phrases and words of the headline first.
    func relevance(ofTitle title: String) -> Int {
        let title = " \(Self.fold(title)) "
        let found = words.count { title.contains(" \($0)") }
        return phrases.count { title.contains(" \($0) ") } * 30 + found * 8 + (found == words.count && found > 0 ? 15 : 0)
    }

    /// About 240 characters of the text around the first term.
    func snippet(of body: String, length: Int = 240) -> String {
        guard body.count > length else { return body }
        let first = terms.lazy.compactMap { term in
            body.range(of: term, options: [.caseInsensitive, .diacriticInsensitive])?.lowerBound
        }.first ?? body.startIndex
        var start = body.index(first, offsetBy: -70, limitedBy: body.startIndex) ?? body.startIndex
        if start > body.startIndex { start = body[start..<first].firstIndex(of: " ").map(body.index(after:)) ?? first }
        let end = body.index(start, offsetBy: length, limitedBy: body.endIndex) ?? body.endIndex
        var cut = body[start..<end]
        if end < body.endIndex, let space = cut.lastIndex(of: " ") { cut = cut[..<space] }
        return (start > body.startIndex ? "…" : "") + cut + (end < body.endIndex ? "…" : "")
    }

    // MARK: Years in the text

    private static let preposition = #"(?:(?:în|in|din|între|intre|anul|anului|perioada)\s+)*"#
    private static let edge = #"(?=$|[\s.,;!?])"#
    private static let patterns = [
        #"(?:^|\s)\#(preposition)(\d{4}-\d{2}-\d{2})\s*(?:\.\.|[-–—]|și|si|până\s+în|pana\s+in)\s*(\d{4}-\d{2}-\d{2})\#(edge)"#,
        #"(?:^|\s)\#(preposition)(\d{4})\s*(?:\.\.|[-–—]|(?<=\s)(?:până|pana)\s+(?:în|in)\s)\s*(\d{4})\#(edge)"#,
        #"(?:^|\s)(?:între|intre)\s+(\d{4})\s+(?:și|si)\s+(\d{4})\#(edge)"#,
        #"(?:^|\s)\#(preposition)(\d{4})\#(edge)"#,
    ].map { try! NSRegularExpression(pattern: $0, options: .caseInsensitive) }

    /// A year alone is a word to look for, and so is one inside quotes or after a slash.
    private static func years(in text: String) -> (from: CalendarDay, to: CalendarDay, rest: String)? {
        for pattern in patterns {
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let bounds = (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
                guard let whole = Range(match.range, in: text), text[..<whole.lowerBound].count(where: { $0 == "\"" }).isMultiple(of: 2),
                      let first = bounds.first.flatMap({ day($0, isEnd: false) }), let last = bounds.last.flatMap({ day($0, isEnd: true) }) else { continue }
                let rest = (text[..<whole.lowerBound] + " " + text[whole.upperBound...]).split(separator: " ").joined(separator: " ")
                guard !fold(rest).isEmpty else { continue }
                if first <= last { return (first, last, rest) }
                guard let start = day(bounds.last!, isEnd: false), let end = day(bounds.first!, isEnd: true) else { continue }
                return (start, end, rest)
            }
        }
        return nil
    }

    private static func day(_ text: String, isEnd: Bool) -> CalendarDay? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard let year = parts.first, (firstDay.year...lastDay.year).contains(year) else { return nil }
        if parts.count == 3 { return CalendarDay(year: year, month: parts[1], day: parts[2]) }
        return isEnd ? CalendarDay(year: year, month: 12, day: 31) : CalendarDay(year: year, month: 1, day: 1)
    }

    private static func unique(_ texts: [String]) -> [String] {
        var seen: Set<String> = []
        return texts.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
