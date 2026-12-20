import Foundation
import SwiftSoup

/// Keeps official data / info boxes ("Ce trebuie să știi", emergency numbers, key figures) that
/// the junk pass would drop together with promotional asides.
enum CalloutExtractor {
    static let tag = "stiri-callout"

    private static let selector = [
        "info-box", "infobox", "info_box", "box-info", "callout", "fact-box", "factbox", "key-facts", "highlight-box",
        "caseta", "data-box", "ai_info",
    ].map { "[class*=\($0)]" }.joined(separator: ", ") + ", .wp-block-group.has-background, aside[role=note]"

    /// Marks boxes inside `root` only, so a sidebar never becomes a callout.
    static func markCallouts(in root: Element) {
        for box in (try? root.select(selector).array()) ?? [] where box !== root {
            let text = HTMLText.collapseWhitespace((try? box.text()) ?? "")
            let linked = HTMLText.collapseWhitespace((try? box.select("a").text()) ?? "")
            guard (20...1_500).contains(text.count), linked.count * 2 < text.count,
                  (try? box.select("form, input, button, table, \(EmbedExtractor.tag)").isEmpty()) == true,
                  !ReaderCleanup.isBoilerplate(text) else { continue }
            _ = try? box.tagName(tag)
            // Its class must not match a junk selector any more.
            _ = try? box.removeAttr("class")
            _ = try? box.removeAttr("id")
        }
    }

    static func block(from box: Element) -> ArticleBlock? {
        var title: String?
        var lines: [String] = []
        if let heading = try? box.select("h2, h3, h4, h5, strong:first-child").first() {
            let text = HTMLText.collapseWhitespace((try? heading.text()) ?? "")
            if (2...120).contains(text.count) { title = text }
        }
        let parts = (try? box.select("p, li, h2, h3, h4, h5").array()) ?? []
        let texts = parts.isEmpty ? BlockWalker.lines(of: box.getChildNodes())
            : parts.flatMap { BlockWalker.lines(of: $0.getChildNodes()) }
        for text in texts where text.count > 1 && text != title && !lines.contains(text) {
            // "**Titlu:** restul frazei" in one paragraph: do not repeat the title.
            let rest = title.map { text.hasPrefix($0) ? String(text.dropFirst($0.count)) : text } ?? text
            if let kept = ReaderCleanup.cleanText(rest) { lines.append(kept) }
        }
        guard !lines.isEmpty else { return nil }
        return .callout(title: title, lines: lines)
    }
}
