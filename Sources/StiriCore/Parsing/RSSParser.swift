import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Streaming RSS 2.0 parser built on Foundation's `XMLParser`.
///
/// Images are taken from `media:content` (the rendition closest to a card), `media:thumbnail`, then
/// `<enclosure>`; badges, placeholders and tracking pixels are skipped (`ThumbnailExtractor`).
public enum RSSParser {
    public enum ParseError: Error, Sendable {
        case malformed(String)
    }

    public static func parse(_ data: Data) throws -> [RSSItem] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        guard parser.parse() else {
            // Keep items parsed before the error, if any; a truncated feed is still useful.
            if delegate.items.isEmpty {
                throw ParseError.malformed(parser.parserError?.localizedDescription ?? "unknown")
            }
            return delegate.items
        }
        return delegate.items
    }

    /// RSS 2.0 `<author>` is "email (Name)"; keep the name, or nothing if it is only an e-mail.
    static func authorName(fromRSSAuthor value: String) -> String {
        if let open = value.firstIndex(of: "("), let close = value.lastIndex(of: ")"), open < close {
            return String(value[value.index(after: open)..<close])
        }
        return value.contains("@") ? "" : value
    }

    /// One image an item offers (`kind`: 0 media:content, 1 media:thumbnail, 2 enclosure).
    struct FeedImage {
        var kind: Int
        var url: String
        var width: Int?
        var height: Int?

        static func best(_ images: [FeedImage]) -> String? {
            let ideal = ThumbnailExtractor.idealWidths
            func distance(_ image: FeedImage) -> Int {
                guard let width = image.width, !ideal.contains(width) else { return 0 }
                return width < ideal.lowerBound ? ideal.lowerBound - width : width - ideal.upperBound
            }
            return images.enumerated()
                .filter { ($0.element.width ?? 100) > 2 && ($0.element.height ?? 100) > 2 }
                .sorted { a, b in
                    (a.element.kind, distance(a.element), a.offset) < (b.element.kind, distance(b.element), b.offset)
                }
                .map(\.element.url)
                .first { ThumbnailExtractor.resolve($0, base: URL(string: "https://feed.invalid/")) != nil }
        }
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var items: [RSSItem] = []
        private var current: RSSItem?
        private var text = ""
        private var images: [FeedImage] = []

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let name = elementName.lowercased()
            if name == "item" {
                current = RSSItem()
                images = []
                return
            }
            guard current != nil else { return }
            text = ""
            switch name {
            case "source":
                current?.sourceURL = attributeDict["url"] ?? ""
            case "enclosure":
                let type = attributeDict["type"]?.lowercased() ?? "image/"
                if type.hasPrefix("image"), let url = attributeDict["url"] { images.append(FeedImage(kind: 2, url: url)) }
            case "media:content", "media:thumbnail":
                let isVideo = attributeDict["medium"]?.lowercased() == "video" || attributeDict["type"]?.lowercased().hasPrefix("video") == true
                if !isVideo, let url = attributeDict["url"] {
                    images.append(FeedImage(kind: name == "media:content" ? 0 : 1, url: url,
                                            width: attributeDict["width"].flatMap(Int.init), height: attributeDict["height"].flatMap(Int.init)))
                }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if current != nil { text += string }
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if current != nil, let string = String(data: CDATABlock, encoding: .utf8) {
                text += string
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let name = elementName.lowercased()
            guard var item = current else { return }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "item":
                item.imageURL = FeedImage.best(images)
                items.append(item)
                current = nil
                return
            case "title": item.title = value
            case "link": item.link = value
            case "guid": item.guid = value
            case "description": item.description = value
            case "content:encoded": item.contentEncoded = value
            case "pubdate", "dc:date": if item.pubDate.isEmpty { item.pubDate = value }
            case "category": if item.category.isEmpty { item.category = value }
            case "dc:creator": item.author = value
            case "source": item.sourceName = value
            case "author": if item.author.isEmpty { item.author = RSSParser.authorName(fromRSSAuthor: value) }
            default: break
            }
            current = item
            text = ""
        }
    }
}
