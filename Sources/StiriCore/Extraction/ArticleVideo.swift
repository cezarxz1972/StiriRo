import Foundation

/// A video found in an article page.
public struct ArticleVideo: Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Direct `.mp4` / `.m3u8` stream, played with AVPlayer.
        case stream
        /// The outlet's (or a platform's) embeddable player page, shown in a web view.
        case embed
    }

    public var kind: Kind
    public var url: URL
    /// Other direct streams of the same video, best first (e.g. Digi24's untranscoded original
    /// after its 720p rendition). Tried in order when `url` fails or stalls.
    public var alternateURLs: [URL]
    /// The embeddable player, kept as a fallback when a direct stream refuses to play.
    public var embedURL: URL?
    public var posterURL: URL?
    public var title: String?

    public init(
        kind: Kind,
        url: URL,
        alternateURLs: [URL] = [],
        embedURL: URL? = nil,
        posterURL: URL? = nil,
        title: String? = nil
    ) {
        self.kind = kind
        self.url = url
        self.alternateURLs = alternateURLs
        self.embedURL = embedURL
        self.posterURL = posterURL
        self.title = title
    }

    public var isHLS: Bool { url.pathExtension.lowercased() == "m3u8" }

    /// Every direct stream to try, main first, without duplicates.
    public var streamCandidates: [URL] {
        guard kind == .stream else { return [] }
        var seen = Set<String>()
        return ([url] + alternateURLs).filter { seen.insert($0.absoluteString).inserted }
    }

    private enum CodingKeys: String, CodingKey {
        case kind, url, alternateURLs, embedURL, posterURL, title
    }

    /// Caches written before `alternateURLs` existed decode with no alternates.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(Kind.self, forKey: .kind)
        url = try container.decode(URL.self, forKey: .url)
        alternateURLs = try container.decodeIfPresent([URL].self, forKey: .alternateURLs) ?? []
        embedURL = try container.decodeIfPresent(URL.self, forKey: .embedURL)
        posterURL = try container.decodeIfPresent(URL.self, forKey: .posterURL)
        title = try container.decodeIfPresent(String.self, forKey: .title)
    }
}
