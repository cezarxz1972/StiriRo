import Foundation
import SwiftSoup

/// Walks a cleaned DOM subtree and emits reader blocks in document order.
enum BlockWalker {
    static func blocks(from root: Element, baseURL: URL) -> [ArticleBlock] {
        var output: [ArticleBlock] = []
        walk(root, baseURL: baseURL, into: &output)
        // Everything after a "recommended / read also" heading is cross-promotion.
        if let cut = output.firstIndex(where: isSectionBreak) {
            output.removeSubrange(cut...)
        }
        return output
    }

    private static func isSectionBreak(_ block: ArticleBlock) -> Bool {
        guard case .heading(let text) = block else { return false }
        let normalized = RomanianText.normalize(text)
        let breaks = [
            "video recomandate", "recomandari", "recomandate", "citeste si", "citeste mai mult", "articole similare",
            "te-ar putea interesa", "te ar putea interesa", "mai multe stiri", "cele mai citite", "stiri similare", "vezi si",
        ]
        return breaks.contains { normalized.hasPrefix($0) }
    }

    private static func walk(_ element: Element, baseURL: URL, into output: inout [ArticleBlock]) {
        for child in element.children() {
            switch child.tagName().lowercased() {
            case "p":
                appendImages(in: child, baseURL: baseURL, into: &output)
                append(text(of: child), as: ArticleBlock.paragraph, into: &output)
            case "h2", "h3", "h4":
                append(text(of: child), as: ArticleBlock.heading, into: &output)
            case "blockquote":
                // Social embeds (tweets, Instagram) are blockquotes with links only.
                let quote = text(of: child)
                if !quote.lowercased().contains("pic.twitter.com"), !quote.lowercased().contains("instagram") {
                    append(quote, as: ArticleBlock.quote, into: &output)
                }
            case "ul", "ol":
                for item in child.children() where item.tagName() == "li" {
                    append(text(of: item), as: ArticleBlock.listItem, into: &output)
                }
            case "img":
                if let image = imageBlock(child, caption: nil, baseURL: baseURL) { output.append(image) }
            case "figure":
                let caption = (try? child.select("figcaption").first()?.text()).flatMap { $0.isEmpty ? nil : $0 }
                if let img = try? child.select("img").first(), let image = imageBlock(img, caption: caption, baseURL: baseURL) {
                    output.append(image)
                }
            case "table", "h1":
                continue
            default:
                walk(child, baseURL: baseURL, into: &output)
            }
        }
    }

    private static func text(of element: Element) -> String {
        HTMLText.collapseWhitespace((try? element.text()) ?? "")
    }

    private static func append(_ text: String, as make: (String) -> ArticleBlock, into output: inout [ArticleBlock]) {
        guard text.count > 1, !isBoilerplate(text) else { return }
        output.append(make(text))
    }

    private static func appendImages(in element: Element, baseURL: URL, into output: inout [ArticleBlock]) {
        guard let images = try? element.select("img") else { return }
        for img in images {
            if let block = imageBlock(img, caption: nil, baseURL: baseURL) { output.append(block) }
        }
    }

    private static func imageBlock(_ img: Element, caption: String?, baseURL: URL) -> ArticleBlock? {
        let candidates = ["data-src", "data-lazy-src", "data-original", "src"]
        guard let raw = candidates.lazy.compactMap({ try? img.attr($0) }).first(where: { !$0.isEmpty && !$0.hasPrefix("data:") }),
              let url = URL(string: raw, relativeTo: baseURL)?.absoluteURL else { return nil }
        let lower = url.absoluteString.lowercased()
        if lower.hasSuffix(".svg") || lower.hasSuffix(".gif") || lower.contains("logo") || lower.contains("icon") {
            return nil
        }
        if let width = Int((try? img.attr("width")) ?? ""), width < 200 { return nil }
        return .image(url, caption: caption)
    }

    /// Calls to action and cross-promo lines that survive the selector-based cleanup.
    private static func isBoilerplate(_ text: String) -> Bool {
        let normalized = RomanianText.normalize(text)
        let phrases = [
            "citeste si", "citeste mai mult", "urmareste", "abonea", "descarca aplicatia", "aboneaza",
            "editor", "sursa foto", "foto: shutterstock", "foto shutterstock", "google news", "whatsapp",
            "te-ar putea interesa", "vezi si", "click aici", "loading", "publicitate", "foto ", "video ",
        ]
        return normalized.count < 140 && phrases.contains { normalized.hasPrefix($0) || normalized == $0 }
    }
}
