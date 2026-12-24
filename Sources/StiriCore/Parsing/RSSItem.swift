import Foundation

/// Raw fields of an RSS `<item>`, before mapping to `Article`.
public struct RSSItem: Hashable, Sendable {
    public var title = ""
    public var link = ""
    public var guid = ""
    public var description = ""
    public var contentEncoded = ""
    public var pubDate = ""
    /// Last edit, where the format has one (Atom `<updated>`).
    public var updated = ""
    public var category = ""
    /// Every `<category>` (custom feeds pick the most telling one into `category`).
    public var categories: [String] = []
    public var imageURL: String?
    /// `<dc:creator>` or `<author>` (RSS 2.0 puts an e-mail there; normalized later).
    public var author = ""

    public init() {}
}
