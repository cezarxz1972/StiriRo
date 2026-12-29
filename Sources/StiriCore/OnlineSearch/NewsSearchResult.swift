import Foundation

/// One result of the online search.
public struct NewsSearchResult: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    /// "Stirile ProTV", as Google News names the outlet.
    public let sourceName: String
    /// "stirileprotv.ro"
    public let domain: String
    /// The outlet in NewsRo, or its site as an external source.
    public let source: NewsSource
    /// Exact, or only the day for most older stories.
    public let published: VerifiedDate?
    public let summary: String?
    public let imageURL: URL?
    /// Google News' own link; it leads to the outlet's page only inside a browser.
    public let link: URL

    public init(id: String, title: String, sourceName: String, domain: String, source: NewsSource, published: VerifiedDate?,
                summary: String? = nil, imageURL: URL? = nil, link: URL) {
        self.id = id
        self.title = title
        self.sourceName = sourceName
        self.domain = domain
        self.source = source
        self.published = published
        self.summary = summary
        self.imageURL = imageURL
        self.link = link
    }
}

/// Reads the search feed with the app's own `RSSParser`.
enum NewsSearchParser {
    static func results(from data: Data) throws -> [NewsSearchResult] { try read(data).results }

    /// The stories, and how many entries the feed itself had.
    static func read(_ data: Data) throws -> (results: [NewsSearchResult], count: Int) {
        let dates = RSSDateParser(), items = try RSSParser.parse(data)
        var known = KnownStories()
        return (known.new(in: items.compactMap { result($0, dates: dates) }), items.count)
    }

    private static func result(_ item: RSSItem, dates: RSSDateParser) -> NewsSearchResult? {
        guard let link = URL(string: item.link), link.scheme?.lowercased().hasPrefix("http") == true else { return nil }
        let site = URL(string: item.sourceURL)
        let domain = site.map { ExternalURL.domain(of: $0) } ?? ExternalURL.domain(of: link)
        let name = HTMLText.plainText(item.sourceName)
        // "Titlu - Stirile ProTV": the outlet is shown on its own.
        var title = HTMLText.plainText(item.title)
        if !name.isEmpty, title.hasSuffix(" - \(name)") { title.removeLast(name.count + 3) }
        guard !title.isEmpty else { return nil }
        return NewsSearchResult(
            id: item.guid.isEmpty ? item.link : item.guid,
            title: title,
            sourceName: name.isEmpty ? domain : name,
            domain: domain,
            source: site.flatMap { NewsSource(articleURL: $0) } ?? .external(domain: domain),
            published: dates.date(from: item.pubDate).map(verified),
            summary: summary(item.description, title: title, sourceName: name),
            imageURL: item.imageURL.flatMap(URL.init(string:)),
            link: link
        )
    }

    /// Where Google News knows only the day it gives midnight in California (10:00 in Bucharest),
    /// which must not be shown as an hour.
    private static func verified(_ date: Date) -> VerifiedDate {
        let time = california.dateComponents([.hour, .minute, .second], from: date)
        return VerifiedDate(date: date, precision: time.hour == 0 && time.minute == 0 && time.second == 0 ? .day : .second)
    }

    private static let california: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
        return calendar
    }()

    /// Google News mostly repeats the headline and the outlet (or lists related headlines) where the
    /// summary would be: that says nothing new and is left out.
    private static func summary(_ html: String, title: String, sourceName: String) -> String? {
        guard !html.contains("news.google.com/") else { return nil }
        let text = HTMLText.plainText(html)
        let key = NewsTitleKey.key(text)
        guard !key.isEmpty, key != NewsTitleKey.key(title), key != NewsTitleKey.key(title + " " + sourceName) else { return nil }
        return text
    }

    /// Online results that are not already in the local ones, by address or by headline and outlet.
    static func excluding(_ local: [Article], from online: [NewsSearchResult]) -> [NewsSearchResult] {
        var known = KnownStories(local: local)
        return known.new(in: online)
    }
}

/// The stories a page already lists, so each new answer is only compared with them, not read again
/// together with everything found before.
struct KnownStories: Sendable {
    private var titles: Set<String> = []
    private var addresses: Set<String> = []

    init(local: [Article] = []) {
        titles = Set(local.map { NewsTitleKey.key($0.title, domain: ExternalURL.domain(of: $0.url)) })
        addresses = Set(local.map { ExternalURL.articleID(for: $0.url) })
    }

    /// Keeps, and remembers, what is not listed yet: the same headline of the same outlet is listed once.
    mutating func new(in results: [NewsSearchResult]) -> [NewsSearchResult] {
        results.filter {
            !addresses.contains(ExternalURL.articleID(for: $0.link)) && titles.insert(NewsTitleKey.key($0.title, domain: $0.domain)).inserted
        }
    }
}

/// Headlines compared without diacritics, case, punctuation and a leading "VIDEO" or "FOTO" label.
enum NewsTitleKey {
    static func key(_ title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        var words = folded.split { !$0.isLetter && !$0.isNumber }
        while words.count > 1, let first = words.first, first == "video" || first == "foto" { words.removeFirst() }
        return words.joined(separator: " ")
    }

    static func key(_ title: String, domain: String) -> String { domain + "|" + key(title) }
}
