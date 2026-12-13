import Foundation
import SwiftSoup

/// Extracts a clean article from raw HTML: per-outlet rules first, then JSON-LD
/// `articleBody`, then a Readability-style "densest paragraph block" fallback.
public enum ArticleExtractor {
    public static func extract(html: String, url: URL, fallbackTitle: String = "", fallbackSummary: String = "") -> ExtractedArticle {
        guard let document = try? SwiftSoup.parse(html, url.absoluteString) else {
            return summaryOnly(title: fallbackTitle, summary: fallbackSummary)
        }
        let source = NewsSource(articleURL: url)
        let rules = ExtractionRules.rules(for: source)
        let structured = StructuredData(document: document)

        let title = firstNonEmpty([
            meta(document, "og:title").map(cleanTitle),
            structured.headline,
            try? document.select("h1").first()?.text(),
        ]) ?? fallbackTitle

        let leadImage = (meta(document, "og:image") ?? structured.image).flatMap { URL(string: $0, relativeTo: url)?.absoluteURL }
        // JSON-LD → meta → HTML byline; a named journalist beats a desk byline.
        let author = AuthorExtractor.author(document: document, url: url, structuredAuthor: structured.author)
        let published = (meta(document, "article:published_time") ?? structured.datePublished).flatMap(parseDate)

        // Lead paragraph lives outside the body container on some sites.
        let leadText = firstNonEmpty(rules.lead.map { try? document.select($0).first()?.text() })

        // Videos first: junk removal below strips iframes and <video> tags.
        let video = VideoDetector.detect(in: document, baseURL: url).flatMap { VideoURLNormalizer.sanitized($0, base: url) }

        // Strip junk once, globally, before walking the body.
        for selector in ExtractionRules.globalRemove + rules.remove {
            _ = try? document.select(selector).remove()
        }

        var blocks: [ArticleBlock] = []
        var method = ExtractionMethod.sourceRules
        for selector in rules.body {
            if let element = try? document.select(selector).first() {
                let candidate = BlockWalker.blocks(from: element, baseURL: url)
                if isSubstantial(candidate) {
                    blocks = candidate
                    break
                }
            }
        }
        if !isSubstantial(blocks), let body = structured.articleBody, body.count > 200 {
            blocks = body
                .split(whereSeparator: \.isNewline)
                .map { HTMLText.plainText(String($0)) }
                .filter { !$0.isEmpty }
                .map(ArticleBlock.paragraph)
            method = .structuredData
        }
        if !isSubstantial(blocks), let element = densestBlock(document) {
            blocks = BlockWalker.blocks(from: element, baseURL: url)
            method = .readability
        }
        if !isSubstantial(blocks) {
            var summary = summaryOnly(title: title, summary: fallbackSummary, image: leadImage, author: author, date: published)
            summary.video = video
            return summary
        }

        if let leadText, !leadText.isEmpty, !blocks.contains(.paragraph(leadText)) {
            blocks.insert(.paragraph(leadText), at: 0)
        }

        // Text pass: cross-promo, audience prompts, polls, tags, footers and orphan filler.
        blocks = ReaderCleanup.clean(blocks)

        // The lead image is shown in the header; drop it from the body and collect a gallery.
        var gallery: [URL] = []
        blocks.removeAll { block in
            guard case .image(let imageURL, _) = block else { return false }
            if let leadImage, sameImage(imageURL, leadImage) { return true }
            if !gallery.contains(where: { sameImage($0, imageURL) }) { gallery.append(imageURL) }
            return false
        }

        return ExtractedArticle(
            title: title,
            author: author,
            publishedAt: published,
            leadImageURL: leadImage,
            blocks: blocks,
            gallery: gallery,
            video: video,
            method: method
        )
    }

    // MARK: - Helpers

    private static func summaryOnly(
        title: String, summary: String, image: URL? = nil, author: String? = nil, date: Date? = nil
    ) -> ExtractedArticle {
        ExtractedArticle(
            title: title,
            author: author,
            publishedAt: date,
            leadImageURL: image,
            blocks: summary.isEmpty ? [] : [.paragraph(summary)],
            method: .feedSummary
        )
    }

    private static func isSubstantial(_ blocks: [ArticleBlock]) -> Bool {
        let paragraphs = blocks.filter { if case .paragraph = $0 { true } else { false } }
        return paragraphs.count >= 2 && blocks.reduce(0) { $0 + $1.wordCount } >= 60
    }

    /// Readability-lite: the element whose direct `<p>` children hold the most text.
    private static func densestBlock(_ document: Document) -> Element? {
        guard let candidates = try? document.select("div, article, section, main") else { return nil }
        var best: (Element, Int)?
        for element in candidates {
            let length = element.children()
                .filter { $0.tagName() == "p" }
                .reduce(0) { $0 + ((try? $1.text().count) ?? 0) }
            if length > (best?.1 ?? 300) { best = (element, length) }
        }
        return best?.0
    }

    private static func meta(_ document: Document, _ name: String) -> String? {
        let selector = "meta[property=\(name)], meta[name=\(name)]"
        guard let value = try? document.select(selector).first()?.attr("content") else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func firstNonEmpty(_ values: [String??]) -> String? {
        for case let value?? in values {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    /// Removes " - Știrile ProTV" style suffixes from `og:title`.
    private static func cleanTitle(_ title: String) -> String {
        for suffix in [" - Știrile ProTV", " | Digi24", " - Digi24", " | Observator", " - Observator", " - HotNews.ro", " | HotNews.ro", " - AGERPRES", " | Kanal D", " - Kanal D"] where title.hasSuffix(suffix) {
            return String(title.dropLast(suffix.count))
        }
        return title
    }

    private static func parseDate(_ string: String) -> Date? {
        if let date = try? Date(string, strategy: .iso8601) { return date }
        // Observator uses "+0200" without a colon.
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: string) { return date }
        let fixed = string.replacing(/([+-]\d{2})(\d{2})$/) { "\($0.output.1):\($0.output.2)" }
        return formatter.date(from: fixed)
    }

    private static func sameImage(_ a: URL, _ b: URL) -> Bool {
        a.deletingPathExtension().lastPathComponent == b.deletingPathExtension().lastPathComponent
            || a.absoluteString == b.absoluteString
    }
}
