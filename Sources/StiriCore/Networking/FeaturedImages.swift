import Foundation

/// HotNews's feed prints no pictures. Its WordPress API names the featured image of each story by the
/// id at the end of its address, so one small request gives the real picture of every feed item; the
/// homepage's cards only fill in when the API does not answer.
public enum FeaturedImages {
    /// Budget of that request, which every refresh of the feed waits for.
    static let timeout: Duration = .seconds(6)

    public static func url(for articles: [Article]) -> URL? {
        let ids = articles.filter { $0.source == .hotnews && $0.imageURL == nil }.compactMap(postID)
        guard !ids.isEmpty else { return nil }
        return URL(string: "https://hotnews.ro/wp-json/wp/v2/posts?include=\(ids.prefix(100).joined(separator: ","))&per_page=100&_fields=id,jetpack_featured_media_url")
    }

    /// Post id → picture, at card size.
    public static func parse(_ data: Data) -> [String: URL] {
        guard let posts = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [:] }
        var result: [String: URL] = [:]
        for post in posts {
            guard let id = post["id"] as? Int, let raw = post["jetpack_featured_media_url"] as? String,
                  let url = ThumbnailExtractor.resolve(raw, base: nil) else { continue }
            result[String(id)] = cardSize(url)
        }
        return result
    }

    public static func filling(_ articles: [Article], with images: [String: URL]) -> [Article] {
        guard !images.isEmpty else { return articles }
        return articles.map { article in
            guard article.imageURL == nil, let image = postID(article).flatMap({ images[$0] }) else { return article }
            var copy = article
            copy.imageURL = image
            return copy
        }
    }

    private static func postID(_ article: Article) -> String? {
        guard let last = article.slug.split(separator: "-").last, last.count >= 5, last.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        return String(last)
    }

    /// The upload itself can weigh several megabytes.
    private static func cardSize(_ url: URL) -> URL {
        guard url.host() == "hotnews.ro", url.path().contains("/wp-content/uploads/"), url.query() == nil else { return url }
        return url.appending(queryItems: [URLQueryItem(name: "w", value: "1024")])
    }
}
