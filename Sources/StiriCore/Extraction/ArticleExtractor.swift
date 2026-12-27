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
        ]).map { ProTVArchiveService.headline($0, of: url) } ?? fallbackTitle

        let shared = meta(document, "og:image")
        // The first real picture; the outlet's own card or logo only when it is not that.
        var leadImage = [shared, meta(document, "twitter:image"), structured.image].lazy.compactMap { $0 }
            .compactMap { ThumbnailExtractor.resolve($0, base: url) }.first
            ?? shared.flatMap { URL(string: $0, relativeTo: url)?.absoluteURL }.flatMap { PromoImageFilter.isOutletCard($0) ? nil : $0 }
        // JSON-LD → meta → HTML byline; a named journalist beats a desk byline.
        let author = AuthorExtractor.author(document: document, url: url, structuredAuthor: structured.author)
        let published = (meta(document, "article:published_time") ?? structured.datePublished).flatMap { stamp in
            PageMetadataParser.parseDate(stamp).flatMap { ProTVArchiveService.settled(VerifiedDate(date: $0, precision: PageMetadataParser.precision(of: stamp)), of: url) }
        }

        // Lead paragraph lives outside the body container on some sites.
        let leadText = firstNonEmpty(rules.lead.map { try? document.select($0).first()?.text() })

        // Videos first: junk removal below strips iframes and <video> tags.
        let video = VideoDetector.detect(in: document, baseURL: url).flatMap { VideoURLNormalizer.sanitized($0, base: url) }

        if leadImage == nil { leadImage = video?.posterURL.flatMap { PromoImageFilter.isOutletCard($0) ? nil : $0 } }

        // Social posts and info boxes become placeholders the junk pass does not touch.
        EmbedExtractor.markEmbeds(in: document, baseURL: url, mainVideo: video)
        let bodies = rules.body.compactMap { try? document.select($0).first() }
        if let root = bodies.first { CalloutExtractor.markCallouts(in: root) }

        // Strip junk once, globally, before walking the body.
        JunkFilter.strip(document, selectors: ExtractionRules.globalRemove + rules.remove, protecting: bodies)

        var blocks: [ArticleBlock] = []
        var method = ExtractionMethod.sourceRules
        var found = false
        var short: [ArticleBlock] = []
        for selector in rules.body {
            if let element = try? document.select(selector).first() {
                let candidate = BlockWalker.blocks(from: element, baseURL: url)
                // An outlet's own container is trusted with a short story; `article` / `main` are guesses.
                let isGeneric = ["article", "main"].contains(selector)
                if isSubstantial(candidate) || (!isGeneric && isShortStory(candidate, lead: leadText, hasVideo: video != nil)) {
                    blocks = candidate
                    found = true
                    break
                }
                if !isGeneric, short.isEmpty { short = candidate }
            }
        }
        if !found, let body = structured.articleBody, body.count > 200 {
            blocks = body
                .split(whereSeparator: \.isNewline)
                .map { HTMLText.plainText(String($0)) }
                .filter { !$0.isEmpty }
                .map(ArticleBlock.paragraph)
            method = .structuredData
            found = isSubstantial(blocks)
        }
        if !found, let element = densestBlock(document) {
            blocks = BlockWalker.blocks(from: element, baseURL: url)
            method = .readability
            found = isSubstantial(blocks)
        }
        // A sentence or two is all the outlet wrote: still more than the summary, which is cut short.
        if !found, words(short) >= max(8, fallbackSummary.split(whereSeparator: \.isWhitespace).count) {
            blocks = short
            method = .sourceRules
            found = true
        }
        if !found {
            var summary = summaryOnly(title: title, summary: fallbackSummary, image: leadImage, author: author, date: published)
            summary.video = video
            return summary
        }

        if let leadText, !leadText.isEmpty, !blocks.contains(.paragraph(leadText)) {
            blocks.insert(.paragraph(leadText), at: 0)
        }

        // Text pass: cross-promo, audience prompts, polls, tags, footers and orphan filler.
        blocks = ReaderCleanup.clean(blocks)
        if source == .agerpres { blocks = ReaderCleanup.droppingAgencyCredit(blocks) }

        // The lead image is shown in the header; drop it from the body and collect a gallery.
        var gallery: [URL] = []
        blocks.removeAll { block in
            guard case .image(let imageURL, _) = block else { return false }
            if let leadImage, ImageIdentity.same(imageURL, leadImage) { return true }
            if !gallery.contains(where: { ImageIdentity.same($0, imageURL) }) { gallery.append(imageURL) }
            return false
        }

        // A long run of bare photos is a gallery: shown once, as a grid under the text.
        let runs = galleryRuns(blocks)
        for run in runs.reversed() { blocks.removeSubrange(run) }

        return ExtractedArticle(
            title: title,
            author: author,
            publishedAt: published?.date,
            publishedPrecision: published?.precision,
            leadImageURL: leadImage,
            blocks: blocks,
            gallery: gallery,
            video: video,
            method: method
        )
    }

    // MARK: - Helpers

    private static func summaryOnly(
        title: String, summary: String, image: URL? = nil, author: String? = nil, date: VerifiedDate? = nil
    ) -> ExtractedArticle {
        ExtractedArticle(
            title: title,
            author: author,
            publishedAt: date?.date,
            publishedPrecision: date?.precision,
            leadImageURL: image,
            blocks: summary.isEmpty ? [] : [.paragraph(summary)],
            method: .feedSummary
        )
    }

    private static func words(_ blocks: [ArticleBlock]) -> Int {
        blocks.reduce(0) { total, block in if case .paragraph = block { total + block.wordCount } else { total } }
    }

    private static func isSubstantial(_ blocks: [ArticleBlock]) -> Bool {
        let paragraphs = blocks.filter { if case .paragraph = $0 { true } else { false } }
        return paragraphs.count >= 2 && blocks.reduce(0) { $0 + $1.wordCount } >= 60
    }

    /// Runs of four or more consecutive photos without captions.
    static func galleryRuns(_ blocks: [ArticleBlock]) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        var start: Int?
        for index in 0...blocks.count {
            if index < blocks.count, case .image(_, nil) = blocks[index] {
                if start == nil { start = index }
            } else if let first = start {
                if index - first >= 4 { runs.append(first..<index) }
                start = nil
            }
        }
        return runs
    }

    /// A few sentences, the lead included; beside a video even one ("Aflați din video…") is the
    /// whole story, as in many reports of 2009–2014.
    private static func isShortStory(_ blocks: [ArticleBlock], lead: String?, hasVideo: Bool) -> Bool {
        let leadWords = lead?.split(whereSeparator: \.isWhitespace).count ?? 0
        guard blocks.contains(where: { if case .paragraph = $0 { true } else { false } }) || (hasVideo && leadWords > 0) else { return false }
        return blocks.reduce(leadWords) { $0 + $1.wordCount } >= (hasVideo ? 8 : 35)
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
}
