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
    /// The embeddable player, kept as a fallback when a direct stream refuses to play.
    public var embedURL: URL?
    public var posterURL: URL?
    public var title: String?

    public init(kind: Kind, url: URL, embedURL: URL? = nil, posterURL: URL? = nil, title: String? = nil) {
        self.kind = kind
        self.url = url
        self.embedURL = embedURL
        self.posterURL = posterURL
        self.title = title
    }

    public var isHLS: Bool { url.pathExtension.lowercased() == "m3u8" }
}
