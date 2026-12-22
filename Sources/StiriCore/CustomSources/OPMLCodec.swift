import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// One feed of an OPML subscription list.
public struct OPMLFeed: Sendable, Equatable {
    public var title: String
    public var feedURL: URL
    public var siteURL: URL?
    /// Enclosing folder outlines ("Știri / România"), outermost first.
    public var folders: [String]

    public init(title: String, feedURL: URL, siteURL: URL? = nil, folders: [String] = []) {
        self.title = title
        self.feedURL = feedURL
        self.siteURL = siteURL
        self.folders = folders
    }
}

/// OPML 1.0 / 2.0 import and export for custom sources (and, on export, the built-in feeds).
public enum OPMLCodec {
    public enum ParseError: Error, Sendable, LocalizedError {
        case notOPML

        public var errorDescription: String? { "Fișierul nu este un document OPML valid." }
    }

    /// Every `<outline xmlUrl>` at any depth, in document order, de-duplicated by canonical
    /// feed URL. Outlines without a valid http(s) `xmlUrl` are skipped (folders, links).
    public static func parse(_ data: Data) throws -> [OPMLFeed] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        let ok = parser.parse()
        guard delegate.sawOPML, ok || !delegate.feeds.isEmpty else { throw ParseError.notOPML }
        var seen = Set<String>()
        return delegate.feeds.filter { seen.insert(FeedDiscovery.canonicalKey($0.feedURL)).inserted }
    }

    /// Valid UTF-8 OPML 2.0.
    public static func export(_ feeds: [OPMLFeed], title: String = "\(Brand.name) — Surse RSS", now: Date = .now) -> Data {
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <opml version="2.0">
          <head>
            <title>\(escape(title))</title>
            <dateCreated>\(rfc822(now))</dateCreated>
            <docs>https://opml.org/spec2.opml</docs>
          </head>
          <body>

        """
        for feed in feeds {
            var attributes = "type=\"rss\" text=\"\(escape(feed.title))\" title=\"\(escape(feed.title))\" xmlUrl=\"\(escape(feed.feedURL.absoluteString))\""
            if let site = feed.siteURL { attributes += " htmlUrl=\"\(escape(site.absoluteString))\"" }
            xml += "    <outline \(attributes)/>\n"
        }
        xml += "  </body>\n</opml>\n"
        return Data(xml.utf8)
    }

    /// Splits parsed feeds into new ones and duplicates of feeds already present (custom
    /// sources or built-in outlets), by canonical feed URL.
    public static func plan(_ feeds: [OPMLFeed], existingKeys: Set<String>) -> (new: [OPMLFeed], duplicates: Int) {
        var known = existingKeys
        for source in NewsSource.builtIn { if case .rss(let url) = source.feedKind { known.insert(FeedDiscovery.canonicalKey(url)) } }
        var fresh: [OPMLFeed] = []
        var duplicates = 0
        for feed in feeds {
            if known.insert(FeedDiscovery.canonicalKey(feed.feedURL)).inserted { fresh.append(feed) } else { duplicates += 1 }
        }
        return (fresh, duplicates)
    }

    /// Outlines for export: the custom sources, optionally preceded by the enabled built-in
    /// outlets that publish RSS.
    public static func feeds(custom: [CustomSource], includeBuiltIn: Bool, enabled: Set<NewsSource>) -> [OPMLFeed] {
        var result: [OPMLFeed] = []
        if includeBuiltIn {
            for source in NewsSource.builtIn where enabled.contains(source) {
                if case .rss(let url) = source.feedKind {
                    result.append(OPMLFeed(title: source.displayName, feedURL: url, siteURL: source.homepageURL))
                }
            }
        }
        result += custom.map { OPMLFeed(title: $0.name, feedURL: $0.feedURL, siteURL: $0.siteURL) }
        return result
    }

    /// XML attribute / text escaping (&, <, >, quotes; control characters dropped).
    public static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&apos;"
            case "\n", "\t", "\r": result += " "
            default:
                if scalar.value < 0x20 { continue }
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    static func rfc822(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: date)
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var sawOPML = false
        var feeds: [OPMLFeed] = []
        /// Titles of open outlines (nil for feed outlines, which can also nest).
        private var stack: [String?] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes: [String: String] = [:]) {
            let name = elementName.lowercased()
            if name == "opml" { sawOPML = true }
            guard name == "outline" else { return }
            // Attribute names are case-sensitive in OPML, but exporters vary (xmlURL, XMLurl).
            let lowered = Dictionary(attributes.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
            let title = (lowered["title"].flatMap { $0.isEmpty ? nil : $0 } ?? lowered["text"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let raw = lowered["xmlurl"], let url = FeedDiscovery.normalizeInput(raw), url.scheme?.hasPrefix("http") == true {
                let site = lowered["htmlurl"].flatMap(FeedDiscovery.normalizeInput)
                let folders = stack.compactMap { $0 }.filter { !$0.isEmpty }
                feeds.append(OPMLFeed(title: title, feedURL: url, siteURL: site, folders: folders))
                stack.append(nil)
            } else {
                stack.append(title)
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if elementName.lowercased() == "outline", !stack.isEmpty { stack.removeLast() }
        }
    }
}
