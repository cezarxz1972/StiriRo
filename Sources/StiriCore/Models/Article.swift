import Foundation

/// A single news item parsed from an RSS feed.
public struct Article: Identifiable, Hashable, Codable, Sendable {
    /// Canonical URL string; stable identity across refreshes.
    public let id: String
    public let source: NewsSource
    public let title: String
    public let summary: String
    public let url: URL
    /// Thumbnail; may be filled in later from the outlet's homepage.
    public var imageURL: URL?
    public let publishedAt: Date
    public let category: NewsCategory
    public let rawCategory: String?
    /// Advertorials, horoscopes and promo pieces.
    public let isNoise: Bool
    /// Journalist (or desk) byline: RSS `dc:creator`, then JSON-LD / meta / HTML enrichment.
    /// Optional so articles cached before author support still decode.
    public var author: String?
    /// Headline shown before the outlet edited it on the same URL (most recent prior version).
    /// Revision fields are optional so articles cached before revision tracking still decode.
    public var previousTitle: String?
    /// Summary before a substantial rewrite, when the summary itself changed.
    public var previousSummary: String?
    /// When a meaningful edit of the headline or summary was detected locally.
    public var contentUpdatedAt: Date?

    public init(
        id: String,
        source: NewsSource,
        title: String,
        summary: String,
        url: URL,
        imageURL: URL?,
        publishedAt: Date,
        category: NewsCategory,
        rawCategory: String?,
        isNoise: Bool,
        author: String? = nil,
        previousTitle: String? = nil,
        previousSummary: String? = nil,
        contentUpdatedAt: Date? = nil
    ) {
        self.id = id
        self.source = source
        self.title = title
        self.summary = summary
        self.url = url
        self.imageURL = imageURL
        self.publishedAt = publishedAt
        self.category = category
        self.rawCategory = rawCategory
        self.isNoise = isNoise
        self.author = author
        self.previousTitle = previousTitle
        self.previousSummary = previousSummary
        self.contentUpdatedAt = contentUpdatedAt
    }

    /// The outlet edited the headline or summary after we first saw it ("ACTUALIZAT").
    public var isUpdated: Bool { contentUpdatedAt != nil }

    /// Copy with a byline filled in (enrichment); keeps an existing journalist over a desk name.
    public func withAuthor(_ name: String?) -> Article {
        guard let name = AuthorNormalizer.normalize(name) else { return self }
        if let author, !AuthorNormalizer.isDesk(author), AuthorNormalizer.isDesk(name) { return self }
        var copy = self
        copy.author = name
        return copy
    }

    /// The headline was derived from the URL slug (sitemap without titles) and still needs the
    /// real one from the page ("hydration").
    public var isPlaceholderTitle: Bool { title == SitemapParser.title(fromSlug: url) }

    /// Combines two copies of the same URL: a real headline (and its exact time) beats a slug
    /// one, a journalist beats a desk, and missing summary / image / author are filled in.
    public func merged(with other: Article) -> Article {
        let takeOther = isPlaceholderTitle && !other.isPlaceholderTitle
        let primary = takeOther ? other : self, secondary = takeOther ? self : other
        var result = Article(
            id: primary.id, source: primary.source, title: primary.title,
            summary: primary.summary.count >= secondary.summary.count ? primary.summary : secondary.summary,
            url: primary.url, imageURL: primary.imageURL ?? secondary.imageURL, publishedAt: primary.publishedAt,
            category: primary.category, rawCategory: primary.rawCategory ?? secondary.rawCategory, isNoise: primary.isNoise,
            author: primary.author, previousTitle: primary.previousTitle, previousSummary: primary.previousSummary,
            contentUpdatedAt: primary.contentUpdatedAt)
        if let author = secondary.author { result = result.withAuthor(author) }
        if result.author == nil { result.author = secondary.author }
        return result
    }

    /// The last path component without extension, used to match homepage links to feed items.
    public var slug: String { URLCanonicalizer.slug(of: url) }

    /// Cheap signal that the article carries a video, from its title and URL only (feeds rarely
    /// say so). Used for the card badge so no page or player is loaded while browsing.
    public var hasVideoHint: Bool {
        let path = url.path().lowercased()
        if path.hasPrefix("/video/") || path.contains("/video/") { return true }
        let tokens = slug.lowercased().split(separator: "-")
        if tokens.first == "video" || tokens.last == "video" { return true }
        // Romanian outlets mark video stories with an uppercase "VIDEO" in the headline.
        return title.split(whereSeparator: { !$0.isLetter }).contains("VIDEO")
    }
}
