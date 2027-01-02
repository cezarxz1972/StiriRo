import Foundation

extension ArticleContentService {
    /// The story's page, or the copy the Wayback Machine kept near its publication day when the page is
    /// gone, refused or no longer a story. Called only when the person opens a result.
    public func openPressArchive(_ story: Article) async throws -> ExternalPage {
        if let cached = await cachedText(of: story) { return ExternalPage(article: Self.article(story, with: cached), content: cached) }
        let content: ExtractedArticle
        do {
            content = try await livePage(of: story)
        } catch {
            try Task.checkCancellation()
            guard let copy = try await savedPage(of: story) else { throw error }
            content = copy
        }
        try Task.checkCancellation()
        let article = Self.article(story, with: content)
        await store?.storeExtracted(content, for: article)
        return ExternalPage(article: article, content: content)
    }

    private func cachedText(of story: Article) async -> ExtractedArticle? {
        guard let cached = await store?.extracted(id: story.id), cached.isCurrentFormat, ExternalArticle.isReadable(cached) else { return nil }
        return cached
    }

    private func livePage(of story: Article) async throws -> ExtractedArticle {
        let data = try await Self.withTimeout(ExternalPage.timeout) { [externalClient] in try await externalClient.data(from: story.url) }
        let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let content = ArticleExtractor.extract(html: html, url: story.url)
        guard Self.isStory(content, titled: story.title) else { throw ExternalPage.Failure.notReadable }
        return content
    }

    private func savedPage(of story: Article) async throws -> ExtractedArticle? {
        do {
            guard let snapshot = try await wayback.closestSnapshot(for: story.url, near: CalendarDay(containing: story.publishedAt)) else { return nil }
            var content = try await wayback.archivedContent(of: snapshot, article: story)
            content.archivedCopyURL = snapshot.rawURL
            return content
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    /// The archive knows the story's day; an old page often gives the day it was moved to a new site.
    private static func article(_ story: Article, with content: ExtractedArticle) -> Article {
        var article = ExternalArticle.make(url: story.url, extracted: content)
        article = article.headlined(story.title, summary: article.summary.isEmpty ? story.summary : article.summary, isSlugStub: nil)
        article.publishedAt = story.publishedAt
        article.datePrecision = story.datePrecision
        article.author = AuthorNormalizer.best([story.author, content.author])
        article.imageURL = content.leadImageURL ?? story.imageURL
        return article
    }

    /// A page that answers without the story: an error page sent as an ordinary one, a front page.
    static func isStory(_ content: ExtractedArticle, titled title: String) -> Bool {
        guard ExternalArticle.isReadable(content) else { return false }
        let length = content.blocks.reduce(0) { $0 + (ArticleTextFinder.text(of: $1)?.count ?? 0) }
        guard length >= 120 else { return false }
        let heading = PressArchiveQuery.fold(content.title)
        if length < 400, heading.contains(/\b(?:40[34]|410|50[0-3])\b|nu a fost gasita|nu exista|not found|access denied/) { return false }
        let words = Set(PressArchiveQuery.fold(title).split(separator: " ").filter { $0.count >= 4 })
        return words.isEmpty || heading.isEmpty || !words.isDisjoint(with: heading.split(separator: " "))
    }
}
