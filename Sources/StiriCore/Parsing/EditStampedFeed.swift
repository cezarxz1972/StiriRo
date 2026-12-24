import Foundation

/// Feeds whose `pubDate` is the time of the last edit, not of publication.
///
/// Digi24 (verified 24 December 2026): the item date moves with every edit, so 78 of 208 stories
/// carried a time later than their page's `datePublished`, one by 21 hours. An old story touched
/// up again looked brand new. The outlet's news sitemap (last two days) keeps the real one.
public enum EditStampedFeed {
    /// Where the outlet lists real publication times, for the feeds that need it.
    public static func sitemap(for source: NewsSource) -> URL? {
        source == .digi24 ? DateArchiveProvider.digi24NewsSitemap : nil
    }

    /// Canonical URL → publication time.
    public static func publicationTimes(_ data: Data) -> [String: Date] {
        Dictionary(SitemapParser.entries(data).compactMap { entry in
            entry.date.map { (URLCanonicalizer.canonical(entry.url), $0) }
        }, uniquingKeysWith: min)
    }

    /// Feed items with the edit time where it belongs and the publication time from the sitemap.
    /// A story the sitemap does not list has an unknown date: its page is read, and until then
    /// the edit time only places it in the list and is never shown as a publication time.
    public static func corrected(_ articles: [Article], published: [String: Date], now: Date = .now) -> [Article] {
        articles.map { article in
            guard article.hasVerifiedDate else { return article }
            var copy = article.withOutletUpdate(article.publishedAt)
            if let date = published[article.id] {
                copy.publishedAt = min(date, now)
                copy.datePrecision = .second
            } else {
                copy.datePrecision = .unknown
            }
            return copy
        }
    }
}
