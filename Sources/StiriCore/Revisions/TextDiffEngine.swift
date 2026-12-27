import Foundation

/// Deterministic paragraph + word diff for the "ACTUALIZAT" body comparison.
///
/// Paragraphs are aligned first (Myers O(ND) shortest edit script over normalized paragraph
/// keys, so whitespace, quotes, punctuation, casing and diacritics never count as an edit).
/// Runs of removed and added paragraphs that sit at the same place are then paired and diffed
/// word by word, so a one-word correction shows as one struck word and one new word instead of a
/// whole replaced paragraph. Pure Swift, no Foundation diffing, the same input always gives the
/// same output.
public enum TextDiffEngine {
    public enum Operation: String, Sendable, Hashable {
        case unchanged, removed, added
    }

    /// A run of text with one operation. Word segments keep their original spacing.
    public struct Segment: Sendable, Hashable {
        public var operation: Operation
        public var text: String

        public init(_ operation: Operation, _ text: String) {
            self.operation = operation
            self.text = text
        }
    }

    public struct Paragraph: Sendable, Hashable {
        public enum Kind: String, Sendable, Hashable {
            case unchanged, removed, added
            /// Present in both versions with word-level edits.
            case modified
        }

        public var kind: Kind
        /// Word segments; unchanged words carry the new version's spelling and punctuation.
        public var segments: [Segment]
        /// The paragraph in the old version (nil when added).
        public var oldText: String?
        /// The paragraph in the new version (nil when removed).
        public var newText: String?

        public init(kind: Kind, segments: [Segment], oldText: String?, newText: String?) {
            self.kind = kind
            self.segments = segments
            self.oldText = oldText
            self.newText = newText
        }
    }

    public struct Stats: Sendable, Hashable {
        public var addedParagraphs = 0
        public var removedParagraphs = 0
        public var modifiedParagraphs = 0
        public var addedWords = 0
        public var removedWords = 0

        public init() {}

        /// Words that differ between the versions (added + removed).
        public var changedWords: Int { addedWords + removedWords }
        public var hasChanges: Bool { addedParagraphs + removedParagraphs + modifiedParagraphs > 0 }
    }

    public struct Result: Sendable, Hashable {
        public var paragraphs: [Paragraph]
        public var stats: Stats

        /// "+2 paragrafe · −1 paragraf · 14 cuvinte modificate", or "Fără modificări în text".
        public var summary: String { TextDiffEngine.summary(stats) }
    }

    /// Paragraphs with more different words than this are shown as replaced, which keeps the
    /// cost bounded (at most about 20 MB for a moment).
    static let maxEditDistance = 1500

    // MARK: Entry points

    /// Diff of two plain-text bodies; paragraphs are separated by newlines.
    public static func diff(old: String, new: String) -> Result {
        diff(oldParagraphs: paragraphs(of: old), newParagraphs: paragraphs(of: new))
    }

    public static func diff(oldParagraphs: [String], newParagraphs: [String]) -> Result {
        let oldKeys = oldParagraphs.map(paragraphKey)
        let newKeys = newParagraphs.map(paragraphKey)
        let script = editScript(oldKeys, newKeys)

        var output: [Paragraph] = []
        var stats = Stats()
        var pendingRemoved: [String] = []
        var pendingAdded: [String] = []

        func flush() {
            // Pair removed/added paragraphs at the same position; leftovers stay whole.
            let pairs = min(pendingRemoved.count, pendingAdded.count)
            for index in 0..<pairs {
                let old = pendingRemoved[index], new = pendingAdded[index]
                let segments = wordDiff(old: old, new: new)
                let removed = wordCount(segments, .removed), added = wordCount(segments, .added)
                let unchanged = wordCount(segments, .unchanged)
                if unchanged == 0 {
                    // Nothing in common: a replaced paragraph reads better as − then +.
                    output.append(Paragraph(kind: .removed, segments: [Segment(.removed, old)], oldText: old, newText: nil))
                    output.append(Paragraph(kind: .added, segments: [Segment(.added, new)], oldText: nil, newText: new))
                    stats.removedParagraphs += 1
                    stats.addedParagraphs += 1
                } else {
                    output.append(Paragraph(kind: .modified, segments: segments, oldText: old, newText: new))
                    stats.modifiedParagraphs += 1
                }
                stats.removedWords += removed
                stats.addedWords += added
            }
            for old in pendingRemoved.dropFirst(pairs) {
                output.append(Paragraph(kind: .removed, segments: [Segment(.removed, old)], oldText: old, newText: nil))
                stats.removedParagraphs += 1
                stats.removedWords += words(in: old)
            }
            for new in pendingAdded.dropFirst(pairs) {
                output.append(Paragraph(kind: .added, segments: [Segment(.added, new)], oldText: nil, newText: new))
                stats.addedParagraphs += 1
                stats.addedWords += words(in: new)
            }
            pendingRemoved.removeAll()
            pendingAdded.removeAll()
        }

        for edit in script {
            switch edit {
            case .equal(let oldIndex, let newIndex):
                flush()
                output.append(Paragraph(kind: .unchanged, segments: [Segment(.unchanged, newParagraphs[newIndex])],
                                        oldText: oldParagraphs[oldIndex], newText: newParagraphs[newIndex]))
            case .delete(let oldIndex):
                pendingRemoved.append(oldParagraphs[oldIndex])
            case .insert(let newIndex):
                pendingAdded.append(newParagraphs[newIndex])
            }
        }
        flush()
        return Result(paragraphs: output, stats: stats)
    }

    /// Word-level diff of one paragraph; whitespace is kept attached so the segments read back
    /// as the original text. Words compare by their normalized key.
    public static func wordDiff(old: String, new: String) -> [Segment] {
        let oldTokens = tokens(old), newTokens = tokens(new)
        let script = editScript(oldTokens.map(\.key), newTokens.map(\.key), limit: maxEditDistance)
        guard let script else {
            return [Segment(.removed, old), Segment(.added, new)].filter { !$0.text.isEmpty }
        }
        var segments: [Segment] = []
        func append(_ operation: Operation, _ text: String) {
            if let last = segments.last, last.operation == operation {
                segments[segments.count - 1].text += text
            } else {
                segments.append(Segment(operation, text))
            }
        }
        for edit in script {
            switch edit {
            case .equal(_, let index): append(.unchanged, newTokens[index].text)
            case .delete(let index): append(.removed, oldTokens[index].text)
            case .insert(let index): append(.added, newTokens[index].text)
            }
        }
        return segments
    }

    // MARK: Summary

    /// "+2 paragrafe · −1 paragraf · ~3 paragrafe modificate · 14 cuvinte modificate".
    public static func summary(_ stats: Stats) -> String {
        guard stats.hasChanges else { return "Fără modificări în text" }
        var parts: [String] = []
        if stats.addedParagraphs > 0 { parts.append("+" + RomanianCount.format(stats.addedParagraphs, one: "paragraf", many: "paragrafe")) }
        if stats.removedParagraphs > 0 { parts.append("−" + RomanianCount.format(stats.removedParagraphs, one: "paragraf", many: "paragrafe")) }
        if stats.modifiedParagraphs > 0 {
            parts.append(RomanianCount.format(stats.modifiedParagraphs, one: "paragraf modificat", many: "paragrafe modificate"))
        }
        if stats.changedWords > 0 {
            parts.append(RomanianCount.format(stats.changedWords, one: "cuvânt modificat", many: "cuvinte modificate"))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Normalization

    /// Non-empty, trimmed paragraphs of a plain-text body.
    public static func paragraphs(of text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { HTMLText.collapseWhitespace(String($0)).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func paragraphKey(_ paragraph: String) -> String {
        let key = RevisionDetector.key(paragraph)
        return key.isEmpty ? paragraph : key
    }

    struct Token: Hashable {
        var text: String
        var key: String
        var isSpace: Bool
    }

    /// Alternating word and whitespace tokens. Whitespace compares equal to any whitespace;
    /// a word compares by letters and digits only (so "București," = "București.").
    static func tokens(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var currentIsSpace: Bool?
        func close() {
            guard let isSpace = currentIsSpace, !current.isEmpty else { return }
            if isSpace {
                tokens.append(Token(text: current, key: " ", isSpace: true))
            } else {
                let key = RevisionDetector.key(current)
                tokens.append(Token(text: current, key: key.isEmpty ? current : key, isSpace: false))
            }
            current = ""
        }
        for character in text {
            let isSpace = character.isWhitespace
            if currentIsSpace != isSpace { close(); currentIsSpace = isSpace }
            current.append(character)
        }
        close()
        return tokens
    }

    static func words(in text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    private static func wordCount(_ segments: [Segment], _ operation: Operation) -> Int {
        segments.filter { $0.operation == operation }.reduce(0) { $0 + words(in: $1.text) }
    }

    // MARK: Myers

    enum Edit: Hashable {
        case equal(Int, Int)
        case delete(Int)
        case insert(Int)
    }

    /// Shortest edit script (always succeeds for paragraphs: there are few of them).
    static func editScript<T: Hashable>(_ a: [T], _ b: [T]) -> [Edit] {
        editScript(a, b, limit: nil) ?? (a.indices.map(Edit.delete) + b.indices.map(Edit.insert))
    }

    /// Myers' greedy O((N+M)·D) algorithm with common prefix/suffix trimming. Returns nil when
    /// the edit distance exceeds `limit`. Deletions are preferred before insertions at equal
    /// cost, so output is deterministic.
    static func editScript<T: Hashable>(_ a: [T], _ b: [T], limit: Int?) -> [Edit]? {
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix,
              a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }

        let aMid = Array(a[prefix..<(a.count - suffix)])
        let bMid = Array(b[prefix..<(b.count - suffix)])
        var script: [Edit] = (0..<prefix).map { .equal($0, $0) }
        guard let middle = myers(aMid, bMid, limit: limit) else { return nil }
        for edit in middle {
            switch edit {
            case .equal(let i, let j): script.append(.equal(i + prefix, j + prefix))
            case .delete(let i): script.append(.delete(i + prefix))
            case .insert(let j): script.append(.insert(j + prefix))
            }
        }
        for offset in 0..<suffix {
            script.append(.equal(a.count - suffix + offset, b.count - suffix + offset))
        }
        return script
    }

    private static func myers<T: Hashable>(_ a: [T], _ b: [T], limit: Int?) -> [Edit]? {
        let n = a.count, m = b.count
        if n == 0 { return (0..<m).map(Edit.insert) }
        if m == 0 { return (0..<n).map(Edit.delete) }
        let maxD = min(n + m, limit ?? (n + m))
        let offset = maxD + 1
        var v = [Int](repeating: 0, count: 2 * maxD + 3)
        var trace: [[Int]] = []
        trace.reserveCapacity(min(maxD + 1, 1024))

        var found = false
        outer: for d in 0...maxD {
            // Only the diagonals this step can read: the memory grows with the distance, not with it times the text.
            trace.append(Array(v[(offset - d - 1)...(offset + d + 1)]))
            var k = -d
            while k <= d {
                var x: Int
                if k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) {
                    x = v[offset + k + 1] // down: insertion
                } else {
                    x = v[offset + k - 1] + 1 // right: deletion
                }
                var y = x - k
                while x < n, y < m, a[x] == b[y] { x += 1; y += 1 }
                v[offset + k] = x
                if x >= n, y >= m { found = true; break outer }
                k += 2
            }
        }
        guard found else { return nil }

        // Backtrack through the saved frontiers.
        var edits: [Edit] = []
        var x = n, y = m
        for d in stride(from: trace.count - 1, through: 0, by: -1) {
            let frontier = trace[d], middle = d + 1
            let k = x - y
            let previousK: Int
            if k == -d || (k != d && frontier[middle + k - 1] < frontier[middle + k + 1]) {
                previousK = k + 1
            } else {
                previousK = k - 1
            }
            let previousX = d == 0 ? 0 : frontier[middle + previousK]
            let previousY = previousX - previousK
            while x > previousX, y > previousY {
                x -= 1; y -= 1
                edits.append(.equal(x, y))
            }
            if d > 0 {
                if x == previousX { edits.append(.insert(previousY)) } else { edits.append(.delete(previousX)) }
            }
            x = previousX
            y = previousY
        }
        // d == 0 leftover snake from (0,0).
        while x > 0, y > 0 { x -= 1; y -= 1; edits.append(.equal(x, y)) }
        return Array(edits.reversed())
    }
}

/// Romanian count phrases: "1 paragraf", "2 paragrafe", "20 de paragrafe", "101 paragrafe".
public enum RomanianCount {
    public static func format(_ count: Int, one: String, many: String) -> String {
        if count == 1 { return "1 \(one)" }
        let rest = count % 100
        let needsDe = count != 0 && (rest == 0 || rest >= 20)
        return needsDe ? "\(count) de \(many)" : "\(count) \(many)"
    }
}
