import Foundation

/// Converts raw RSS items from one outlet into clean `Article` values.
public enum FeedItemMapper {
    public static func articles(from items: [RSSItem], source: NewsSource, now: Date = .now) -> [Article] {
        let dates = RSSDateParser()
        var seen = Set<String>()
        var result: [Article] = []
        result.reserveCapacity(items.count)

        for item in items {
            let link = item.link.isEmpty ? item.guid : item.link
            guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
                  url.scheme?.hasPrefix("http") == true else { continue }
            let id = URLCanonicalizer.canonical(url)
            guard seen.insert(id).inserted else { continue }

            let title = HTMLText.plainText(item.title)
            guard !title.isEmpty else { continue }
            let rawSummary = item.description.isEmpty ? item.contentEncoded : item.description
            let summary = HTMLText.plainText(rawSummary)
            let raw = item.category.isEmpty ? nil : HTMLText.plainText(item.category)
            let imageURL = item.imageURL.flatMap { ThumbnailExtractor.resolve($0, base: source.homepageURL) }
                ?? ThumbnailExtractor.firstImage(in: (item.contentEncoded.isEmpty ? item.description : item.contentEncoded)[...], base: url)
            // Clamp future dates (timezone mistakes) to now. No date at all is kept as "unknown":
            // the time it was fetched is only a sort key, never shown as a publication time.
            // A bare "2026-12-20" (taken from the URL) is only a day.
            let dayOnly = item.pubDate.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil
            let parsed = dayOnly ? RomanianDateParser.date(from: item.pubDate) : dates.date(from: item.pubDate)
            let published = min(parsed ?? now, now)

            result.append(Article(
                id: id,
                source: source,
                title: title,
                summary: summary,
                url: url,
                imageURL: imageURL,
                publishedAt: published,
                category: CategoryClassifier.classify(source: source, rawCategory: raw, url: url, title: title, summary: summary),
                rawCategory: raw,
                isNoise: NoiseFilter.isNoise(title: title, rawCategory: raw, url: url),
                author: AuthorNormalizer.normalize(item.author),
                datePrecision: parsed == nil ? .unknown : (dayOnly ? .day : .second),
                outletUpdatedAt: item.updated.isEmpty ? nil : dates.date(from: item.updated).map { min($0, now) }
            ))
        }
        return result
    }
}
