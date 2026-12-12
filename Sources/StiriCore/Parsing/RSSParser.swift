import Foundation

/// Streaming RSS 2.0 parser built on Foundation's `XMLParser`.
///
/// Images are taken from `<enclosure>` (used by all three outlets), falling back to
/// `media:content` / `media:thumbnail`.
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

    private final class Delegate: NSObject, XMLParserDelegate {
        var items: [RSSItem] = []
        private var current: RSSItem?
        private var text = ""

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
                return
            }
            guard current != nil else { return }
            text = ""
            switch name {
            case "enclosure":
                let type = attributeDict["type"]?.lowercased() ?? "image/"
                if type.hasPrefix("image"), let url = attributeDict["url"], current?.imageURL == nil {
                    current?.imageURL = url
                }
            case "media:content", "media:thumbnail":
                if current?.imageURL == nil, let url = attributeDict["url"] {
                    current?.imageURL = url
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
            default: break
            }
            current = item
            text = ""
        }
    }
}
