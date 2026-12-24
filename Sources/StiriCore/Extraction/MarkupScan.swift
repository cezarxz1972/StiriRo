import Foundation

/// Finds where a tag or key can start by comparing bytes, and runs the regex only there.
///
/// A Swift regex walks a page character by character: reading one article's facts meant some fifteen
/// walks over 250 KB. The regexes here all begin with a fixed ASCII text, so the result is the same.
enum MarkupScan {
    /// Where `literal` (ASCII) occurs, in order.
    static func starts(of literal: StaticString, in text: String, ignoringCase: Bool = true, limit: Int = .max) -> [String.Index] {
        var text = text
        text.makeContiguousUTF8()
        let utf8 = text.utf8
        let offsets: [Int] = literal.withUTF8Buffer { wanted in
            let needle = ignoringCase ? wanted.map(lowered) : Array(wanted)
            guard let first = needle.first else { return [] }
            return utf8.withContiguousStorageIfAvailable { bytes in
                var found: [Int] = []
                guard bytes.count >= needle.count else { return found }
                var at = 0
                let last = bytes.count - needle.count
                while at <= last, found.count < limit {
                    if (ignoringCase ? lowered(bytes[at]) : bytes[at]) == first {
                        var matched = 1
                        while matched < needle.count,
                              (ignoringCase ? lowered(bytes[at + matched]) : bytes[at + matched]) == needle[matched] { matched += 1 }
                        if matched == needle.count { found.append(at) }
                    }
                    at += 1
                }
                return found
            } ?? []
        }
        return offsets.map { utf8.index(utf8.startIndex, offsetBy: $0) }
    }

    static func contains(_ literal: StaticString, in text: String, ignoringCase: Bool = true) -> Bool {
        !starts(of: literal, in: text, ignoringCase: ignoringCase, limit: 1).isEmpty
    }

    /// The non-overlapping matches of a regex that always begins with `literal`.
    static func matches<Output>(of regex: Regex<Output>, startingWith literal: StaticString, in text: String,
                                ignoringCase: Bool = true, limit: Int = .max) -> [Regex<Output>.Match] {
        var found: [Regex<Output>.Match] = []
        var free = text.startIndex
        for start in starts(of: literal, in: text, ignoringCase: ignoringCase) where start >= free {
            guard found.count < limit else { break }
            guard let match = text[start...].prefixMatch(of: regex) else { continue }
            found.append(match)
            free = match.range.upperBound
        }
        return found
    }

    @inline(__always)
    private static func lowered(_ byte: UInt8) -> UInt8 { byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte }
}

/// The `<meta>` tags of a page, read once and then asked for several names.
struct MetaTags {
    private let tags: [(tag: String, lower: String)]

    init(_ html: String) {
        tags = MarkupScan.matches(of: /<meta\b[^>]*>/.ignoresCase(), startingWith: "<meta", in: html).map {
            let tag = String($0.output)
            return (tag, tag.lowercased())
        }
    }

    /// The first non-empty `content` of a tag whose `property` or `name` is `name`.
    func value(_ name: String) -> String? {
        let wanted = ["property=\"\(name)\"", "name=\"\(name)\"", "property='\(name)'", "name='\(name)'"]
        for (tag, lower) in tags where wanted.contains(where: { lower.contains($0) }) {
            if let content = tag.firstMatch(of: /content\s*=\s*"([^"]*)"/.ignoresCase())
                ?? tag.firstMatch(of: /content\s*=\s*'([^']*)'/.ignoresCase()) {
                let value = HTMLText.plainText(String(content.output.1))
                if !value.isEmpty { return value }
            }
        }
        return nil
    }
}
