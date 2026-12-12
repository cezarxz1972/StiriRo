import Foundation

/// Raw fields of an RSS `<item>`, before mapping to `Article`.
public struct RSSItem: Hashable, Sendable {
    public var title = ""
    public var link = ""
    public var guid = ""
    public var description = ""
    public var contentEncoded = ""
    public var pubDate = ""
    public var category = ""
    public var imageURL: String?

    public init() {}
}
