import Foundation

/// How much of an article's publication time is actually known.
///
/// `.unknown` means no source (feed, listing card, page) printed a date: `publishedAt` is then
/// only a sort key (when the item was found) and must never be shown as a real time
/// ("chiar acum"). `.day` means the calendar day is known but the time is an estimate.
public enum DatePrecision: String, Codable, Sendable, Comparable, CaseIterable {
    case unknown, day, minute, second

    private var rank: Int {
        switch self {
        case .unknown: 0
        case .day: 1
        case .minute: 2
        case .second: 3
        }
    }

    public static func < (a: DatePrecision, b: DatePrecision) -> Bool { a.rank < b.rank }

    public init(_ parsed: RomanianDateParser.Precision) {
        switch parsed {
        case .day: self = .day
        case .minute: self = .minute
        case .second: self = .second
        }
    }
}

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
    /// `imageURL` was read from the article's own page (`withPageImage`): what a feed or a homepage
    /// shows later never replaces it. Optional so older caches decode.
    public var hasPageImage: Bool?
    /// Publication time; only trustworthy when `hasVerifiedDate` (see `datePrecision`).
    public var publishedAt: Date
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
    /// How exact `publishedAt` is. Optional so rows cached before date certainty existed still
    /// decode; nil (legacy) is read as a real date (see `ArticleStore` v5 cleanup for the rows
    /// that were not).
    public var datePrecision: DatePrecision?
    /// When a meaningful edit of the article's body text was detected locally (the previous body
    /// is kept in the store, see `ArticleStore.revisionSnapshot`). Optional so older caches decode.
    public var bodyUpdatedAt: Date?
    /// When the outlet itself says it last edited the article (`modified_time`, WordPress
    /// `modified`, Digi24's feed date). Never the publication time: `publishedAt` stays the
    /// moment the story first appeared. Optional so older caches decode.
    public var outletUpdatedAt: Date?
    /// Whether the article's own page carries a video: nil until the page (or a video sitemap) was
    /// read. Optional so older caches decode.
    public var hasVideo: Bool?
    /// Length of that video in seconds, when the page gives it.
    public var videoDuration: TimeInterval?
    /// Direct stream or embeddable player of that video.
    public var videoURL: URL?
    /// The person whose topic page on the outlet's site lists this story. Not a byline: before
    /// November 2020 Știrile ProTV signed everything "Redacția" and filed a reporter's stories there.
    public var taggedPerson: String?
    /// The outlet no longer has the page: this is the copy the Wayback Machine kept, with the
    /// page's own date and text. Optional so older caches decode.
    public var archivedCopyURL: URL?
    /// Found by a journalist's name somewhere in its text: shown as theirs only once its own page says that
    /// they signed it. Never stored. Optional so older caches decode.
    public var pendingAuthorVerification: Bool?
    /// The headline was made from the address (a month file or a saved address gives nothing else):
    /// true until the story's page, a feed or a list gives the real one, false once its page confirmed
    /// that the headline reads just like its address. nil says nothing: most headlines come from the
    /// outlet, and rows cached before this flag are told apart by their look (`isPlaceholderTitle`).
    public var isSlugStub: Bool?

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
        contentUpdatedAt: Date? = nil,
        datePrecision: DatePrecision? = .second,
        bodyUpdatedAt: Date? = nil,
        outletUpdatedAt: Date? = nil,
        hasVideo: Bool? = nil,
        videoDuration: TimeInterval? = nil,
        videoURL: URL? = nil,
        archivedCopyURL: URL? = nil,
        isSlugStub: Bool? = nil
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
        self.datePrecision = datePrecision
        self.bodyUpdatedAt = bodyUpdatedAt
        self.outletUpdatedAt = outletUpdatedAt
        self.hasVideo = hasVideo
        self.videoDuration = videoDuration
        self.videoURL = videoURL
        self.archivedCopyURL = archivedCopyURL
        self.isSlugStub = isSlugStub
    }

    /// The article is known, or announces itself, to carry a video. What its page said wins over
    /// the headline ("VIDEO" is sometimes printed on stories without one).
    public var showsVideo: Bool { hasVideo ?? hasVideoHint }

    /// Copy carrying what the page (or a video sitemap) says about the video. nil changes nothing.
    public func withVideo(_ facts: VideoFacts?) -> Article {
        guard let facts else { return self }
        var copy = self
        copy.hasVideo = facts.hasVideo
        copy.videoDuration = facts.hasVideo ? facts.duration ?? videoDuration : nil
        copy.videoURL = facts.hasVideo ? facts.url ?? videoURL : nil
        return copy
    }

    /// Copy showing the picture its own page leads with. The same photo in another size changes nothing,
    /// so a card never loads twice; a logo or a badge is not a picture.
    public func withPageImage(_ url: URL?) -> Article {
        guard let url, !PromoImageFilter.isPromo(url) else { return self }
        if let imageURL, ImageIdentity.same(imageURL, url) { return self }
        var copy = self
        copy.imageURL = url
        copy.hasPageImage = true
        return copy
    }

    /// Copy with the picture of one read earlier, when that came from the article's page or this one has none.
    public func keepingPicture(of known: Article) -> Article {
        guard let picture = known.imageURL, !PromoImageFilter.isPromo(picture),
              imageURL == nil || (known.hasPageImage == true && hasPageImage != true) else { return self }
        var copy = self
        copy.imageURL = picture
        copy.hasPageImage = known.hasPageImage
        return copy
    }

    /// Outlets touch a story in the first minutes (a photo, a typo): that is still publishing it.
    public static let editGrace: TimeInterval = 5 * 60

    /// The outlet's own last edit, when it came clearly after publication.
    public var outletEdit: Date? {
        guard hasVerifiedDate, let outletUpdatedAt, outletUpdatedAt.timeIntervalSince(publishedAt) >= Self.editGrace else { return nil }
        return outletUpdatedAt
    }

    /// When the story was last revised, for "Actualizat": the outlet's own time, else the moment
    /// a changed headline, summary or text was noticed here.
    public var lastRevisedAt: Date? { outletEdit ?? contentUpdatedAt }

    /// Copy that remembers the latest edit time known.
    public func withOutletUpdate(_ date: Date?) -> Article {
        guard let date, date > (outletUpdatedAt ?? .distantPast) else { return self }
        var copy = self
        copy.outletUpdatedAt = date
        return copy
    }

    /// The precision to reason with (legacy rows count as exact).
    public var effectiveDatePrecision: DatePrecision { datePrecision ?? .second }

    /// The publication date with how much of it is known; nil when nothing printed one.
    public var verifiedDate: VerifiedDate? { hasVerifiedDate ? VerifiedDate(date: publishedAt, precision: effectiveDatePrecision) : nil }

    /// A real publication date is known (from the feed, the listing or the page itself).
    public var hasVerifiedDate: Bool { effectiveDatePrecision != .unknown }

    /// Copy carrying a date read from the article itself (page metadata, Reader extraction).
    /// A less precise date never replaces a more precise one of the same day.
    public func withVerifiedDate(_ date: Date?, precision: DatePrecision = .second) -> Article {
        guard let date, precision != .unknown else { return self }
        let current = effectiveDatePrecision
        if current != .unknown, precision < current, CalendarDay(containing: date) == CalendarDay(containing: publishedAt) {
            return self
        }
        if current == precision, publishedAt == date { return self }
        var copy = self
        copy.publishedAt = date
        copy.datePrecision = precision
        return copy
    }

    /// The outlet edited the headline, summary or body after we first saw it ("ACTUALIZAT").
    public var isUpdated: Bool { contentUpdatedAt != nil }

    /// The body text itself was edited (a full text diff is available).
    public var hasBodyRevision: Bool { bodyUpdatedAt != nil }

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
    public var isPlaceholderTitle: Bool { isSlugStub ?? looksLikeSlugStub }

    /// For rows cached without the flag: the headline is exactly what the address gives, or nothing
    /// is known besides the same words without a single diacritic, capital or punctuation mark.
    var looksLikeSlugStub: Bool {
        if title == SitemapParser.title(fromSlug: url) { return true }
        guard summary.isEmpty, imageURL == nil, author == nil else { return false }
        let letters = title.dropFirst().unicodeScalars
        guard letters.allSatisfy({ $0 == " " || ("a"..."z").contains($0) || ("0"..."9").contains($0) }) else { return false }
        let words = RomanianText.normalize(title)
        // An id left at the end of the address counts as well.
        return words == RomanianText.normalize(SitemapParser.title(fromSlug: url)) || words == ArticleStore.urlSlug(url)
    }

    /// The headline to show when the story's page could not be read: the words of the address, with
    /// the hyphens an address loses ("intr un" → "într-un").
    public var readableTitle: String { isPlaceholderTitle ? SlugHeadline.readable(title) : title }

    /// Copy with a headline and summary the outlet itself printed. What it had made from its address
    /// goes; category and "noise" follow the real words.
    func headlined(_ title: String, summary: String, isSlugStub: Bool?) -> Article {
        guard title != self.title || summary != self.summary || isSlugStub != self.isSlugStub else { return self }
        var result = Article(
            id: id, source: source, title: title, summary: summary, url: url, imageURL: imageURL, publishedAt: publishedAt,
            category: title == self.title ? category : CategoryClassifier.classify(source: source, rawCategory: rawCategory, url: url, title: title, summary: summary),
            rawCategory: rawCategory, isNoise: title == self.title ? isNoise : NoiseFilter.isNoise(title: title, rawCategory: rawCategory, url: url),
            author: author, previousTitle: previousTitle, previousSummary: previousSummary, contentUpdatedAt: contentUpdatedAt,
            datePrecision: datePrecision, bodyUpdatedAt: bodyUpdatedAt, outletUpdatedAt: outletUpdatedAt, hasVideo: hasVideo,
            videoDuration: videoDuration, videoURL: videoURL, archivedCopyURL: archivedCopyURL, isSlugStub: isSlugStub)
        result.taggedPerson = taggedPerson
        result.pendingAuthorVerification = pendingAuthorVerification
        result.hasPageImage = hasPageImage
        return result
    }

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
            contentUpdatedAt: primary.contentUpdatedAt, datePrecision: primary.datePrecision,
            bodyUpdatedAt: primary.bodyUpdatedAt,
            outletUpdatedAt: [primary.outletUpdatedAt, secondary.outletUpdatedAt].compactMap { $0 }.max(),
            isSlugStub: primary.isSlugStub ?? (primary.title == secondary.title ? secondary.isSlugStub : nil))
        result.hasPageImage = primary.imageURL == nil ? secondary.hasPageImage : primary.hasPageImage
        result = result.keepingPicture(of: secondary)
        // The copy that knows about the video wins; "has one" beats "none seen".
        let withVideo = [primary, secondary].first { $0.hasVideo == true } ?? [primary, secondary].first { $0.hasVideo != nil }
        result.hasVideo = withVideo?.hasVideo
        result.videoDuration = primary.videoDuration ?? secondary.videoDuration
        result.videoURL = primary.videoURL ?? secondary.videoURL
        result.taggedPerson = primary.taggedPerson ?? secondary.taggedPerson
        // Seen on the journalist's own list as well, or read since.
        result.pendingAuthorVerification = primary.pendingAuthorVerification == true && secondary.pendingAuthorVerification == true ? true : nil
        // Found on the outlet's own lists: the page is there after all.
        result.archivedCopyURL = primary.archivedCopyURL == nil || secondary.archivedCopyURL == nil ? nil : primary.archivedCopyURL
        // A verified date beats an unknown one; a more exact time of the same day beats an estimate.
        // What a month file says (its last edit) never moves a story whose page was read.
        let isFromAddress = secondary.isPlaceholderTitle && !primary.isPlaceholderTitle && primary.effectiveDatePrecision > .day
        if !isFromAddress, !result.hasVerifiedDate || secondary.effectiveDatePrecision > result.effectiveDatePrecision {
            if secondary.hasVerifiedDate {
                result.publishedAt = secondary.publishedAt
                result.datePrecision = secondary.datePrecision
            }
        }
        if let author = secondary.author { result = result.withAuthor(author) }
        if result.author == nil { result.author = secondary.author }
        return result
    }

    /// This copy with what it lacks taken from one read earlier. What it says itself stays.
    func completed(from known: Article) -> Article {
        var result = self
        let takesTitle = isPlaceholderTitle && !known.isPlaceholderTitle
        if takesTitle || (summary.isEmpty && !known.summary.isEmpty) {
            // Read before: category and "noise" were settled by the real headline.
            result = Article(id: id, source: source, title: takesTitle ? known.title : title, summary: summary.isEmpty ? known.summary : summary, url: url, imageURL: imageURL,
                             publishedAt: publishedAt, category: takesTitle ? known.category : category, rawCategory: rawCategory ?? known.rawCategory,
                             isNoise: takesTitle ? known.isNoise : isNoise, author: author, previousTitle: previousTitle, previousSummary: previousSummary,
                             contentUpdatedAt: contentUpdatedAt, datePrecision: datePrecision, bodyUpdatedAt: bodyUpdatedAt, outletUpdatedAt: outletUpdatedAt,
                             hasVideo: hasVideo, videoDuration: videoDuration, videoURL: videoURL, archivedCopyURL: archivedCopyURL,
                             isSlugStub: takesTitle ? known.isSlugStub : isSlugStub)
            result.taggedPerson = taggedPerson
            result.pendingAuthorVerification = pendingAuthorVerification
            result.hasPageImage = hasPageImage
        }
        result = result.keepingPicture(of: known)
        if hasVideo == nil {
            result.hasVideo = known.hasVideo
            result.videoDuration = known.videoDuration
            result.videoURL = known.videoURL
        }
        result.taggedPerson = result.taggedPerson ?? known.taggedPerson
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
