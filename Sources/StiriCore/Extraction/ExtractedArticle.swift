import Foundation

/// Full, ad-free article content extracted from the outlet's page.
public struct ExtractedArticle: Hashable, Codable, Sendable {
    public var title: String
    public var author: String?
    public var publishedAt: Date?
    /// How much of `publishedAt` is known; nil (older caches) reads as exact.
    public var publishedPrecision: DatePrecision?
    public var leadImageURL: URL?
    public var blocks: [ArticleBlock]
    public var gallery: [URL]
    /// Main video, if the page has one (decoded as nil from caches written before video support).
    public var video: ArticleVideo?
    /// The saved copy the text was read from, when the site no longer has the page.
    public var archivedCopyURL: URL?
    /// Which strategy produced the body (useful for diagnostics and tests).
    public var method: ExtractionMethod
    /// Extractor version that produced this value; nil in caches written before versioning.
    /// Cached articles from an older extractor are extracted again (e.g. to pick up Digi24's
    /// 720p stream instead of the original upload, to drop Observator's „Videoclipul zilei", or to
    /// tell a page that names only the day from one published at midnight).
    public var formatVersion: Int?

    /// Bump when extraction output changes in a way cached articles should pick up.
    public static let currentFormatVersion = 6

    /// The page's own date, with how much of it is known.
    public var verifiedDate: VerifiedDate? { publishedAt.map { VerifiedDate(date: $0, precision: publishedPrecision ?? .second) } }

    public var isCurrentFormat: Bool { (formatVersion ?? 1) >= Self.currentFormatVersion }

    public init(
        title: String,
        author: String? = nil,
        publishedAt: Date? = nil,
        publishedPrecision: DatePrecision? = nil,
        leadImageURL: URL? = nil,
        blocks: [ArticleBlock],
        gallery: [URL] = [],
        video: ArticleVideo? = nil,
        method: ExtractionMethod
    ) {
        self.title = title
        self.author = author
        self.publishedAt = publishedAt
        self.publishedPrecision = publishedPrecision
        self.leadImageURL = leadImageURL
        self.blocks = blocks
        self.gallery = gallery
        self.video = video
        self.method = method
        formatVersion = Self.currentFormatVersion
    }

    /// Gallery pictures not already shown inline, so no photo appears twice.
    public var photosOutsideText: [URL] {
        let inline = Set(blocks.compactMap { if case .image(let url, _) = $0 { url } else { nil } })
        return gallery.filter { !inline.contains($0) }
    }

    public var wordCount: Int { blocks.reduce(0) { $0 + $1.wordCount } }

    /// Reading time at ~200 words per minute, at least one minute.
    public var readingMinutes: Int { max(1, Int((Double(wordCount) / 200).rounded())) }
}

public enum ExtractionMethod: String, Codable, Sendable {
    case sourceRules
    case structuredData
    case readability
    case feedSummary
}
