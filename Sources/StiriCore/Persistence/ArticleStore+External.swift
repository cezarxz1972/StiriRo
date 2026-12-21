import Foundation

extension ArticleStore {
    /// „Salvează offline" for a page opened from any link (⇧⌘O): the clean body is cached for
    /// offline reading, the article joins Salvate and its title, byline and full text become
    /// searchable in the FTS5 index (under its `Extern / Web` source), all kept permanently like
    /// any saved story.
    public func saveExternal(_ article: Article, content: ExtractedArticle, at date: Date = .now) {
        storeExtracted(content, for: article, now: date)
        save(article, at: date)
    }

    /// Saved articles opened from arbitrary links, newest first.
    public func savedExternalEntries() -> [LibraryEntry] {
        savedEntries().filter { $0.article.source.isExternal }
    }
}
