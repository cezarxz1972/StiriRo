import Foundation

/// A piece of cleaned article content, rendered natively by the reader.
public enum ArticleBlock: Hashable, Codable, Sendable {
    case paragraph(String)
    case heading(String)
    case quote(String)
    case listItem(String)
    case image(URL, caption: String?)

    public var wordCount: Int {
        switch self {
        case .paragraph(let text), .heading(let text), .quote(let text), .listItem(let text):
            text.split(whereSeparator: \.isWhitespace).count
        case .image:
            0
        }
    }
}
