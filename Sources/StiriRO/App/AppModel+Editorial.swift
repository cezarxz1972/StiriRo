import AppKit
import StiriCore
import SwiftUI
import UniformTypeIdentifiers

/// Sheets presented over the main window.
enum EditorialSheet: Identifiable {
    /// "ACTUALIZAT": headline and full body diff of one article.
    case revision(Article)
    /// "Evoluția subiectului": the multi-day timeline of an article's topic.
    case timeline(Article)
    /// „Dosar: [Nume]".
    case dossier(NamedEntity)
    /// „Statistici redacții".
    case pressroomStats
    /// „Deschide link în Reader…" (⇧⌘O), or ⌘T with `newTab`.
    case openLink(newTab: Bool)
    /// The outlet asks for a check in a browser: its page, for the person to pass it.
    case siteCheck(NewsSource)
    /// A Google News result on its way to the outlet's page.
    case onlineResult(NewsSearchResult)

    var id: String {
        switch self {
        case .revision(let article): "revision:\(article.id)"
        case .timeline(let article): "timeline:\(article.id)"
        case .dossier(let entity): "dossier:\(entity.norm)"
        case .pressroomStats: "stats"
        case .openLink: "openLink"
        case .siteCheck(let source): "siteCheck:\(source.id)"
        case .onlineResult(let result): "online:\(result.id)"
        }
    }
}

extension AppModel {
    // MARK: Sheets

    func showRevision(_ article: Article) { editorialSheet = .revision(article) }
    func showTimeline(for article: Article) { editorialSheet = .timeline(article) }
    func showSiteCheck(_ source: NewsSource) { editorialSheet = .siteCheck(source) }
    func showPressroomStats() { editorialSheet = .pressroomStats }

    /// One article's edits, read on demand from SQLite.
    func revisionSnapshot(for article: Article) async -> RevisionSnapshot? {
        await store?.revisionSnapshot(id: article.id)
    }

    // MARK: Quotes

    func copyQuote(_ quote: ExtractedQuote, from article: Article, content: ExtractedArticle?) {
        let author = AuthorNormalizer.best([content?.author, author(for: article)])
        let date = content?.verifiedDate ?? publishedDate(for: article)
        writeToPasteboard(QuoteExtractor.citation(quote, article: article, author: author, date: date))
        showPill("Citatul a fost copiat")
    }

    func copyAllQuotes(_ quotes: [ExtractedQuote], from article: Article, content: ExtractedArticle?) {
        let author = AuthorNormalizer.best([content?.author, author(for: article)])
        let date = content?.verifiedDate ?? publishedDate(for: article)
        writeToPasteboard(QuoteExtractor.markdown(quotes, article: article, author: author, title: content?.title, date: date))
        showPill(quotes.count == 1 ? "Citatul a fost copiat (Markdown)" : RomanianCount.format(quotes.count, one: "citat copiat", many: "citate copiate") + " (Markdown)")
    }

    // MARK: Revista presei

    /// Native save panel for the given articles: `NewsRO-Revista-Presei-YYYY-MM-DD.<ext>`, or the
    /// name of the page they come from.
    func exportPressReview(_ format: PressReviewExporter.Format, articles: [Article], title: String = "Revista presei", name: String? = nil) {
        guard !articles.isEmpty else { return }
        // Bylines and dates found since the cards were built travel into the export.
        let entries = articles.map { article -> ExportEntry in
            let dated = publishedDate(for: article).map { article.withVerifiedDate($0.date, precision: $0.precision) } ?? article
            return ExportEntry(article: dated, author: author(for: article))
        }
        let panel = NSSavePanel()
        let type: UTType = switch format {
        case .csv: .commaSeparatedText
        case .html: .html
        case .markdown: UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText
        }
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name.map { "\($0).\(format.fileExtension)" } ?? PressReviewExporter.fileName(format, entries: entries)
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.title = "Exportă: \(title)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try PressReviewExporter.data(format, entries: entries, title: title).write(to: url, options: .atomic)
            showPill(RomanianCount.format(entries.count, one: "articol exportat", many: "articole exportate"))
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
