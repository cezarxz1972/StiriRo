import Foundation

/// Find-in-article ("⌘F" in the Reader): substring search over every readable text block of
/// the open article, with matches mapped back onto the original Romanian text exactly.
///
/// Default matching is case- and diacritic-insensitive (ă/â→a, î→i, ș/ş→s, ț/ţ→t, plus any other
/// accent), so `sedinta` finds `Ședința` and `ședința` finds `sedinta`. `exact` compares
/// characters as typed. Folding works per grapheme (`Character`) and every folded unit remembers
/// the character it came from, so a highlight never drifts, even across decomposed diacritics
/// (`s` + U+0326) or characters that fold to several letters (`ß` → `ss`).
public enum ArticleTextFinder {
    /// Which piece of the article a match is in.
    public enum SegmentID: Hashable, Sendable, Comparable {
        case title
        case lead
        /// Index into `ExtractedArticle.blocks` (paragraphs, headings, quotes, list items, captions).
        case block(Int)

        private var order: Int {
            switch self {
            case .title: -2
            case .lead: -1
            case .block(let index): index
            }
        }

        public static func < (lhs: SegmentID, rhs: SegmentID) -> Bool { lhs.order < rhs.order }
    }

    public struct Segment: Hashable, Sendable {
        public var id: SegmentID
        public var text: String

        public init(id: SegmentID, text: String) {
            self.id = id
            self.text = text
        }
    }

    public struct Match: Hashable, Sendable {
        public var segment: SegmentID
        /// Range in the segment's original text.
        public var range: Range<String.Index>
        /// The same range in UTF-16 code units (what `NSRange` / `NSString` use).
        public var utf16Offset: Int
        public var utf16Length: Int

        public var nsRange: NSRange { NSRange(location: utf16Offset, length: utf16Length) }
    }

    /// Readable segments of an article in reading order: headline, lead (when shown), then each
    /// text block; an image block contributes its caption.
    public static func segments(title: String, lead: String? = nil, blocks: [ArticleBlock]) -> [Segment] {
        var segments = [Segment(id: .title, text: title)]
        if let lead, !lead.isEmpty { segments.append(Segment(id: .lead, text: lead)) }
        for (index, block) in blocks.enumerated() {
            if let text = text(of: block) { segments.append(Segment(id: .block(index), text: text)) }
        }
        return segments
    }

    /// Between the parts of a block (table cells, callout lines): one character, so a highlight
    /// maps back to its part by offset.
    public static let partSeparator = "\n"

    /// The searchable text of one block (nil for an image without caption).
    public static func text(of block: ArticleBlock) -> String? {
        let text = block.textParts.joined(separator: partSeparator)
        return text.contains { !$0.isNewline } ? text : nil
    }

    /// Every non-overlapping occurrence of `query`, in reading order. A query that is empty or
    /// only whitespace matches nothing; 1–2 letters are searched like any other text.
    public static func find(_ query: String, in segments: [Segment], exact: Bool = false) -> [Match] {
        let needle = units(of: query, exact: exact).units
        guard !needle.isEmpty, !query.allSatisfy(\.isWhitespace) else { return [] }
        var matches: [Match] = []
        for segment in segments {
            matches += find(needle: needle, in: segment, exact: exact)
        }
        return matches
    }

    /// Matches inside one string (convenience for snippets and tests).
    public static func ranges(of query: String, in text: String, exact: Bool = false) -> [Match] {
        find(query, in: [Segment(id: .block(0), text: text)], exact: exact)
    }

    /// A one-line context snippet around the first match ("… text **match** text …"), with the
    /// match's range inside the snippet so the UI can highlight it.
    public static func snippet(for query: String, in text: String, radius: Int = 70) -> (text: String, match: Range<String.Index>)? {
        guard let match = ranges(of: query, in: text).first else { return nil }
        var start = match.range.lowerBound
        var steps = 0
        while start > text.startIndex, steps < radius {
            start = text.index(before: start)
            steps += 1
        }
        // Begin on a word boundary when the cut is mid-text.
        if start > text.startIndex, let space = text[start..<match.range.lowerBound].firstIndex(where: \.isWhitespace) {
            start = text.index(after: space)
        }
        var end = match.range.upperBound
        steps = 0
        while end < text.endIndex, steps < radius {
            end = text.index(after: end)
            steps += 1
        }
        if end < text.endIndex, let space = text[match.range.upperBound..<end].lastIndex(where: \.isWhitespace) {
            end = space
        }
        let prefix = start > text.startIndex ? "… " : ""
        let suffix = end < text.endIndex ? " …" : ""
        let body = String(text[start..<end]).replacingOccurrences(of: "\n", with: " ")
        let snippet = prefix + body + suffix
        // Locate the match inside the snippet by character offset (newline replacement keeps counts).
        let offset = prefix.count + text.distance(from: start, to: match.range.lowerBound)
        let length = text.distance(from: match.range.lowerBound, to: match.range.upperBound)
        let lower = snippet.index(snippet.startIndex, offsetBy: offset)
        let upper = snippet.index(lower, offsetBy: length)
        return (snippet, lower..<upper)
    }

    // MARK: Folding

    /// Folded units of `text` and, for each unit, the index of the original `Character`.
    static func units(of text: String, exact: Bool) -> (units: [Character], owners: [String.Index]) {
        var units: [Character] = []
        var owners: [String.Index] = []
        units.reserveCapacity(text.count)
        owners.reserveCapacity(text.count)
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if exact {
                units.append(character)
                owners.append(index)
            } else {
                for unit in fold(character) {
                    units.append(unit)
                    owners.append(index)
                }
            }
            index = text.index(after: index)
        }
        return (units, owners)
    }

    /// Lowercased, diacritic-free form of one character (usually one letter, never empty).
    static func fold(_ character: Character) -> String {
        switch character {
        case "ă", "â", "Ă", "Â": return "a"
        case "î", "Î": return "i"
        case "ș", "ş", "Ș", "Ş": return "s"
        case "ț", "ţ", "Ț", "Ţ": return "t"
        default: break
        }
        if character.isASCII { return character.lowercased() }
        let folded = String(character).lowercased()
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
        // Drop any combining mark left over (e.g. a lone U+0326).
        let stripped = String(String.UnicodeScalarView(folded.unicodeScalars.filter {
            !(0x0300...0x036F).contains($0.value)
        }))
        return stripped.isEmpty ? (folded.isEmpty ? String(character) : folded) : stripped
    }

    private static func find(needle: [Character], in segment: Segment, exact: Bool) -> [Match] {
        let text = segment.text
        let (haystack, owners) = units(of: text, exact: exact)
        guard haystack.count >= needle.count else { return [] }
        var matches: [Match] = []
        var i = 0
        let last = haystack.count - needle.count
        while i <= last {
            var j = 0
            while j < needle.count, haystack[i + j] == needle[j] { j += 1 }
            if j == needle.count {
                let lower = owners[i]
                // A match must start and end on whole characters: if the first folded unit is
                // not the first unit of its character (e.g. the second "s" of "ß"), skip it.
                let startsCleanly = i == 0 || owners[i - 1] != lower
                let endOwner = owners[i + needle.count - 1]
                let endsCleanly = i + needle.count == owners.count || owners[i + needle.count] != endOwner
                if startsCleanly && endsCleanly {
                    let upper = text.index(after: endOwner)
                    let utf16Offset = text.utf16.distance(from: text.startIndex, to: lower)
                    let utf16Length = text.utf16.distance(from: lower, to: upper)
                    matches.append(Match(segment: segment.id, range: lower..<upper,
                                         utf16Offset: utf16Offset, utf16Length: utf16Length))
                    i += needle.count
                    continue
                }
            }
            i += 1
        }
        return matches
    }
}
