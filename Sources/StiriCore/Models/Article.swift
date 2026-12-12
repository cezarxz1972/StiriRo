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
        isNoise: Bool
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
