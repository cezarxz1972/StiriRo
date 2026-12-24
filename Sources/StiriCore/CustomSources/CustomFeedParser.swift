import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Channel-level metadata of a feed (used by discovery: name, homepage, logo, WordPress).
public struct FeedChannel: Sendable, Equatable {
    public var title = ""
    public var link = ""
    public var subtitle = ""
    public var generator = ""
    /// RSS `<channel><image><url>`, Atom `<logo>`, iTunes image.
    public var imageURL: String?
    /// Atom `<icon>` (usually a favicon).
    public var iconURL: String?

    public init() {}
}

public enum FeedFormat: String, Sendable, Equatable {
    case rss2, atom, rdf
}

public struct ParsedFeed: Sendable {
    public var format: FeedFormat
    public var channel: FeedChannel
    public var items: [RSSItem]
}

/// Universal RSS 2.0 / RSS 1.0 (RDF) / Atom 1.0 parser for custom sources.
///
/// - Dates: `pubDate` (RFC 822 / 2822, also named zones and no weekday), `dc:date`, Atom
///   `published` (preferred) or `updated` (ISO 8601 / RFC 3339), and Romanian dates
///   ("14 decembrie 2026, 15:20"). An item without any date keeps an empty date, so it is
///   stored as unknown (never "chiar acum") and the page itself is read for the real one.
/// - Authors: `dc:creator`, Atom `<author><name>`, RSS `<author>` ("redactia@site.ro (Ion
///   Popescu)" → "Ion Popescu"); the mapper then normalizes and drops desk names / dashes.
/// - Images: `media:content` / `media:thumbnail` / image `enclosure`, else the first editorial
///   `<img>` of `content:encoded` / `description` (tracking pixels, avatars, emoji and app-store
///   badges rejected).
/// - Categories: every `<category>` (text or Atom `term`); the most telling one is kept for
///   the classifier (health / education first, then any mapped section).
public enum CustomFeedParser {
    public enum ParseError: Error, Sendable {
        case notAFeed
        case malformed(String)
    }

    public static func parse(_ data: Data) throws -> ParsedFeed {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        let ok = parser.parse()
        guard let format = delegate.format else { throw ParseError.notAFeed }
        if !ok, delegate.items.isEmpty, delegate.channel.title.isEmpty {
            throw ParseError.malformed(parser.parserError?.localizedDescription ?? "XML invalid")
        }
        let items = delegate.items.map(finish)
        return ParsedFeed(format: format, channel: delegate.channel, items: items)
    }

    /// Clean articles of one custom source (empty when the data is not a feed).
    public static func articles(from data: Data, source: NewsSource, now: Date = .now) -> [Article] {
        guard let feed = try? parse(data) else { return [] }
        return articles(from: feed.items, source: source, now: now)
    }

    public static func articles(from items: [RSSItem], source: NewsSource, now: Date = .now) -> [Article] {
        // A feed item with an empty headline still links to a real article: it gets a slug
        // placeholder, which hydration replaces with the page's own headline.
        let filled = items.map { item -> RSSItem in
            guard HTMLText.plainText(item.title).isEmpty else { return item }
            let link = item.link.isEmpty ? item.guid : item.link
            guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme?.hasPrefix("http") == true
            else { return item }
            var copy = item
            copy.title = SitemapParser.title(fromSlug: url)
            return copy
        }
        return FeedItemMapper.articles(from: filled, source: source, now: now)
    }

    /// True when the bytes look like XML (feeds) rather than HTML.
    public static func looksLikeFeed(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(2048), as: UTF8.self).lowercased()
        if head.contains("<html") || head.contains("<!doctype html") { return false }
        return head.contains("<rss") || head.contains("<feed") || head.contains("<rdf:rdf") || head.contains("<channel")
    }

    // MARK: Item post-processing

    static func finish(_ raw: RSSItem) -> RSSItem {
        var item = raw
        item.pubDate = normalizedDate(item.pubDate)
        item.category = primaryCategory(item.categories) ?? ""
        if item.imageURL == nil {
            item.imageURL = firstEditorialImage(in: item.contentEncoded) ?? firstEditorialImage(in: item.description)
        }
        item.author = item.author.trimmingCharacters(in: .whitespacesAndNewlines)
        return item
    }

    /// The category the classifier should see: a health / education tag beats a mapped section,
    /// which beats the first tag (SpotMedia lists "Eveniment" then many keyword tags).
    static func primaryCategory(_ categories: [String]) -> String? {
        let cleaned = categories.map { HTMLText.plainText($0) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return nil }
        if let topic = cleaned.first(where: { CategoryClassifier.explicitHealthOrEducation(raw: RomanianText.normalize($0), path: "") != nil }) {
            return topic
        }
        let sample = URL(string: "https://example.invalid/")!
        if let mapped = cleaned.first(where: {
            CategoryClassifier.classify(source: .digi24, rawCategory: $0, url: sample) != .divers
        }) {
            return mapped
        }
        return cleaned.first
    }

    // MARK: Dates

    private static let formats = [
        "EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, d MMM yyyy HH:mm:ss zzz",
        "dd MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss", "yyyy-MM-dd HH:mm:ss Z", "yyyy-MM-dd HH:mm:ss",
    ]

    /// The feed's date as RFC 822 / ISO 8601 text the mapper understands, or "" when the feed
    /// gave none (or nothing parseable): unknown, never "now".
    static func normalizedDate(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        if RSSDateParser().date(from: text) != nil { return text }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Europe/Bucharest")
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return iso(date) }
        }
        if let date = RomanianDateParser.date(from: text) { return iso(date) }
        return ""
    }

    private static func iso(_ date: Date) -> String {
        date.formatted(.iso8601)
    }

    // MARK: Images

    /// First `<img>` in an HTML fragment that looks editorial (not a pixel, avatar or badge).
    static func firstEditorialImage(in html: String) -> String? {
        guard html.contains("<img") else { return nil }
        for match in html.matches(of: /<img\b[^>]*>/.ignoresCase()) {
            let tag = String(match.output)
            let src = attribute("data-src", in: tag) ?? attribute("data-lazy-src", in: tag) ?? attribute("src", in: tag)
            guard let src, src.hasPrefix("http") || src.hasPrefix("//") else { continue }
            if let width = attribute("width", in: tag).flatMap({ Int($0) }), width < 120 { continue }
            if let height = attribute("height", in: tag).flatMap({ Int($0) }), height < 80 { continue }
            guard isEditorialImageURL(src) else { continue }
            return src.hasPrefix("//") ? "https:" + src : src.replacing("&amp;", with: "&")
        }
        return nil
    }

    static func isEditorialImageURL(_ url: String) -> Bool {
        let lower = url.lowercased()
        let junk = ["pixel", "tracking", "track.", "/beacon", "1x1", "spacer", "blank.", "feedburner", "doubleclick", "stats.wp.com",
                    "gravatar", "avatar", "emoji", "smilies", "/wp-includes/", "app-store", "appstore", "google-play", "googleplay",
                    "badge", "/logos/", "logo.png", "logo.svg", "favicon", "/icons/", "facebook.com/tr", "data:image", ".svg"]
        return !junk.contains { lower.contains($0) }
    }

    static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = "\\s" + NSRegularExpression.escapedPattern(for: name) + "\\s*=\\s*([\"'])(.*?)\\1"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)),
              let range = Range(match.range(at: 2), in: tag) else { return nil }
        let value = String(tag[range]).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    // MARK: XML delegate

    private final class Delegate: NSObject, XMLParserDelegate {
        var format: FeedFormat?
        var channel = FeedChannel()
        var items: [RSSItem] = []
        private var current: RSSItem?
        private var stack: [String] = []
        private var text = ""
        private var atomPublished = ""
        private var atomUpdated = ""

        private var inItem: Bool { current != nil }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes: [String: String] = [:]) {
            let name = elementName.lowercased()
            if stack.isEmpty {
                switch name {
                case "rss": format = .rss2
                case "feed": format = .atom
                case "rdf:rdf": format = .rdf
                default: break
                }
            }
            stack.append(name)
            text = ""
            if name == "item" || name == "entry" {
                current = RSSItem()
                atomPublished = ""
                atomUpdated = ""
                return
            }
            if inItem {
                startItemElement(name, attributes: attributes)
            } else {
                startChannelElement(name, attributes: attributes)
            }
        }

        private func startItemElement(_ name: String, attributes: [String: String]) {
            guard !stack.contains("source") else { return }
            switch name {
            case "link":
                // Atom: <link rel="alternate" href="…"/> (no rel = alternate); enclosures are images.
                if let href = attributes["href"] {
                    let rel = attributes["rel"]?.lowercased() ?? "alternate"
                    if rel == "alternate", current?.link.isEmpty == true { current?.link = href }
                    if rel == "enclosure", attributes["type"]?.lowercased().hasPrefix("image") == true, current?.imageURL == nil {
                        current?.imageURL = href
                    }
                }
            case "enclosure":
                let type = attributes["type"]?.lowercased() ?? ""
                let url = attributes["url"] ?? ""
                let isImage = type.hasPrefix("image") || (type.isEmpty && url.range(of: #"\.(jpe?g|png|webp)(\?|$)"#, options: [.regularExpression, .caseInsensitive]) != nil)
                if isImage, !url.isEmpty, current?.imageURL == nil { current?.imageURL = url }
            case "media:content", "media:thumbnail":
                guard current?.imageURL == nil, let url = attributes["url"] else { return }
                let medium = attributes["medium"]?.lowercased()
                let type = attributes["type"]?.lowercased()
                if medium == nil || medium == "image", type == nil || type?.hasPrefix("image") == true {
                    current?.imageURL = url
                }
            case "category":
                if let term = attributes["term"], !term.isEmpty { current?.categories.append(attributes["label"] ?? term) }
            default:
                break
            }
        }

        private func startChannelElement(_ name: String, attributes: [String: String]) {
            switch name {
            case "link":
                if let href = attributes["href"], (attributes["rel"]?.lowercased() ?? "alternate") == "alternate", channel.link.isEmpty {
                    channel.link = href
                }
            case "itunes:image":
                if channel.imageURL == nil, let href = attributes["href"] { channel.imageURL = href }
            case "generator":
                if let uri = attributes["uri"] { channel.generator = uri }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            text += String(decoding: CDATABlock, as: UTF8.self)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = elementName.lowercased()
            defer {
                if !stack.isEmpty { stack.removeLast() }
                text = ""
            }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let parent = stack.dropLast().last ?? ""
            if name == "item" || name == "entry" {
                if var item = current {
                    if item.pubDate.isEmpty { item.pubDate = atomPublished.isEmpty ? atomUpdated : atomPublished }
                    item.updated = atomUpdated
                    items.append(item)
                }
                current = nil
                return
            }
            if inItem {
                endItemElement(name, parent: parent, value: value)
            } else {
                endChannelElement(name, parent: parent, value: value)
            }
        }

        private func endItemElement(_ name: String, parent: String, value: String) {
            guard var item = current, !stack.contains("source") else { return }
            switch name {
            case "title": if parent == "item" || parent == "entry" { item.title = value }
            case "link": if item.link.isEmpty, !value.isEmpty { item.link = value }
            case "guid", "id": if item.guid.isEmpty { item.guid = value }
            case "description", "summary": if item.description.isEmpty { item.description = value }
            case "content:encoded": item.contentEncoded = value
            case "content": if item.contentEncoded.isEmpty { item.contentEncoded = value }
            case "pubdate", "dc:date": if item.pubDate.isEmpty { item.pubDate = value }
            case "published", "issued": atomPublished = value
            case "updated", "modified": atomUpdated = value
            case "category", "dc:subject": if !value.isEmpty { item.categories.append(value) }
            case "dc:creator": if item.author.isEmpty || item.author == "-" { item.author = value }
            case "name": if parent == "author", item.author.isEmpty { item.author = value }
            case "author": if item.author.isEmpty, !value.isEmpty { item.author = RSSParser.authorName(fromRSSAuthor: value) }
            default: break
            }
            current = item
        }

        private func endChannelElement(_ name: String, parent: String, value: String) {
            switch (name, parent) {
            case ("title", "channel"), ("title", "feed"): if channel.title.isEmpty { channel.title = value }
            case ("link", "channel"): if channel.link.isEmpty, !value.isEmpty { channel.link = value }
            case ("description", "channel"), ("subtitle", "feed"): channel.subtitle = value
            case ("generator", _): if channel.generator.isEmpty { channel.generator = value }
            case ("url", "image"): if channel.imageURL == nil, !value.isEmpty { channel.imageURL = value }
            case ("logo", "feed"): if !value.isEmpty { channel.imageURL = value }
            case ("icon", "feed"): if !value.isEmpty { channel.iconURL = value }
            default: break
            }
        }
    }
}
