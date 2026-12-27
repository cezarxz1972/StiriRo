import Foundation

/// One `<url>` (or `<sitemap>`) entry of an XML sitemap.
public struct SitemapEntry: Sendable, Hashable {
    public var url: URL
    /// `news:publication_date` when present, otherwise `lastmod`.
    public var date: Date?
    /// `news:title`, else `image:title` / `image:caption`; nil when the sitemap has none.
    public var title: String?
    public var imageURL: URL?
}

/// Fast, tolerant byte scanner for sitemaps (multi-megabyte monthly files): no XML DOM, no
/// regex over the whole file, and truncated input (an HTTP Range probe) yields every complete
/// entry before the cut.
public enum SitemapParser {
    /// The entries of one of an outlet's files, without the dates that are known not to be theirs.
    static func entries(_ data: Data, of url: URL) -> [SitemapEntry] {
        KanalDDates.isListed(url) ? KanalDDates.settled(entries(data)) : entries(data)
    }

    public static func entries(_ data: Data) -> [SitemapEntry] {
        let bytes = [UInt8](data)
        var result: [SitemapEntry] = []
        var cursor = 0
        while let open = find(bytes, Self.locOpen, from: cursor) {
            // An entry runs from one <loc> to the next (images have their own <image:loc>).
            let next = find(bytes, Self.locOpen, from: open + locOpen.count) ?? bytes.count
            let block = open..<next
            cursor = next
            guard let loc = text(bytes, open: locOpen, close: locClose, in: block),
                  let url = URL(string: decode(loc)), url.scheme?.hasPrefix("http") == true else { continue }
            let published = text(bytes, open: pubOpen, close: pubClose, in: block)
            let lastmod = text(bytes, open: modOpen, close: modClose, in: block)
            let date = (published ?? lastmod).flatMap(RomanianDateParser.date(from:))
            let title = [text(bytes, open: newsTitleOpen, close: newsTitleClose, in: block),
                         text(bytes, open: imageTitleOpen, close: imageTitleClose, in: block),
                         text(bytes, open: captionOpen, close: captionClose, in: block)]
                .compactMap { $0.map(decode) }
                .first { $0.count >= 12 }
            let image = text(bytes, open: imageLocOpen, close: imageLocClose, in: block).flatMap { URL(string: decode($0)) }
            result.append(SitemapEntry(url: url, date: date, title: title, imageURL: image))
        }
        return result
    }

    /// Headline from a URL slug when the sitemap carries no title:
    /// `.../ministerul-sanatatii-a-declarat-epidemie-29524` → "Ministerul sanatatii a declarat epidemie".
    public static func title(fromSlug url: URL) -> String {
        var slug = url.deletingPathExtension().lastPathComponent
        // Trailing numeric ids ("-29524", "--1621439") are not words; a trailing year ("-2023") is.
        // By hand: the archives of all years come through here, and a regex for each is felt.
        let digits = slug.utf8.reversed().prefix { (0x30...0x39).contains($0) }.count
        if digits >= 5, slug.utf8.dropLast(digits).last == UInt8(ascii: "-") {
            slug = String(slug.dropLast(digits))
            while slug.hasSuffix("-") { slug.removeLast() }
        }
        let words = slug.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init).filter { !$0.isEmpty }
        guard let first = words.first else { return url.absoluteString }
        let sentence = ([first.prefix(1).uppercased() + first.dropFirst()] + words.dropFirst()).joined(separator: " ")
        return sentence
    }

    // MARK: Scanning

    private static let locOpen = Array("<loc>".utf8), locClose = Array("</loc>".utf8)
    private static let modOpen = Array("<lastmod>".utf8), modClose = Array("</lastmod>".utf8)
    private static let pubOpen = Array("<news:publication_date>".utf8), pubClose = Array("</news:publication_date>".utf8)
    private static let newsTitleOpen = Array("<news:title>".utf8), newsTitleClose = Array("</news:title>".utf8)
    private static let imageLocOpen = Array("<image:loc>".utf8), imageLocClose = Array("</image:loc>".utf8)
    private static let imageTitleOpen = Array("<image:title>".utf8), imageTitleClose = Array("</image:title>".utf8)
    private static let captionOpen = Array("<image:caption>".utf8), captionClose = Array("</image:caption>".utf8)

    private static func find(_ bytes: [UInt8], _ pattern: [UInt8], from start: Int, before end: Int? = nil) -> Int? {
        let limit = (end ?? bytes.count) - pattern.count
        guard start <= limit, let first = pattern.first else { return nil }
        var i = start
        while i <= limit {
            if bytes[i] == first {
                var j = 1
                while j < pattern.count && bytes[i + j] == pattern[j] { j += 1 }
                if j == pattern.count { return i }
            }
            i += 1
        }
        return nil
    }

    private static func text(_ bytes: [UInt8], open: [UInt8], close: [UInt8], in block: Range<Int>) -> String? {
        guard let start = find(bytes, open, from: block.lowerBound, before: block.upperBound) else { return nil }
        let contentStart = start + open.count
        guard let end = find(bytes, close, from: contentStart, before: block.upperBound) else { return nil }
        let value = String(decoding: bytes[contentStart..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// Strips CDATA and decodes XML/HTML entities.
    private static func decode(_ value: String) -> String {
        var text = value
        if text.hasPrefix("<![CDATA["), text.hasSuffix("]]>") {
            text = String(text.dropFirst(9).dropLast(3))
        }
        guard text.contains("&") else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return HTMLText.plainText(text)
    }
}
