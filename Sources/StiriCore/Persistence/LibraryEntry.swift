import Foundation

/// A saved or read article with the moment it was saved/read.
public struct LibraryEntry: Identifiable, Hashable, Sendable {
    public let article: Article
    public let date: Date

    public init(article: Article, date: Date) {
        self.article = article
        self.date = date
    }

    public var id: String { article.id }
}
