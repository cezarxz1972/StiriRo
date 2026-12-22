import Foundation
import SwiftSoup

/// Removes ad / promo / widget elements by selector without taking journalism with them.
///
/// The selectors match fragments of class names, and two kinds of element match by accident:
/// - containers: HotNews writes the article slug into `<body class>`, so a story about a
///   "sondaj" or a "comment" lost its whole page;
/// - inline links: Kanal D tags ordinary links in a sentence `content-related`, which cut the
///   names out of the text.
enum JunkFilter {
    static func strip(_ document: Document, selectors: [String], protecting bodies: [Element]) {
        var protected: [Element] = bodies.filter { !((try? $0.className()) ?? "").lowercased().contains("paywall") }
        protected += protected.flatMap { $0.parents().array() }
        let keep = Set(protected.map(ObjectIdentifier.init))
        for selector in selectors {
            for element in (try? document.select(selector).array()) ?? [] {
                let tag = element.tagName().lowercased()
                if tag == "html" || tag == "body" || keep.contains(ObjectIdentifier(element)) { continue }
                if isInlineProse(element, tag: tag) { continue }
                // A "social" wrapper around a recognised post is the post itself.
                if wrapsEmbed(element) { continue }
                try? element.remove()
            }
        }
    }

    /// A link or span inside a sentence: the parent still has text of its own without it.
    private static func isInlineProse(_ element: Element, tag: String) -> Bool {
        let inline: Set<String> = ["a", "span", "strong", "em", "b", "i"]
        guard inline.contains(tag), var block = element.parent() else { return false }
        while inline.contains(block.tagName().lowercased()) {
            guard let next = block.parent() else { return false }
            block = next
        }
        let linked = (try? element.text().count) ?? 0
        guard linked > 0 else { return false }
        if ["p", "li", "td"].contains(block.tagName().lowercased()) {
            return ((try? block.text().count) ?? 0) - linked >= 20
        }
        // Kanal D cuts paragraphs in two with an ad `<div>`, leaving the rest of the sentence
        // (links included) straight in the article container: prose directly before or after.
        let around = [element.previousSibling(), element.nextSibling()].compactMap { ($0 as? TextNode)?.text() }
        return around.contains { HTMLText.collapseWhitespace($0).count >= 10 }
    }

    private static func wrapsEmbed(_ element: Element) -> Bool {
        guard (try? element.select(EmbedExtractor.tag).isEmpty()) == false else { return false }
        return ((try? element.text().count) ?? 0) < 80
    }
}
