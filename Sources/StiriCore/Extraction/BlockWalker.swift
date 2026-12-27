import Foundation
import SwiftSoup

/// Walks a cleaned DOM subtree and emits reader blocks in document order.
enum BlockWalker {
    static func blocks(from root: Element, baseURL: URL) -> [ArticleBlock] {
        var output: [ArticleBlock] = []
        walk(root, baseURL: baseURL, into: &output)
        output = droppingRelatedLists(output)
        // Everything after a "recommended / read also" heading is cross-promotion.
        if let cut = output.firstIndex(where: isSectionBreak) {
            output.removeSubrange(cut...)
        }
        return output
    }

    /// Marks a paragraph that is only a link, until it is known what stands above it.
    private static let linkMark = "\u{2060}"

    /// "Citiţi şi:" on its own line and the headlines right under it, listed or each in a paragraph
    /// of its own (Agerpres, HotNews). Only those go away: on other sites the article continues below.
    /// Without that line a paragraph that is only a link belongs to the text, as many do.
    private static func droppingRelatedLists(_ blocks: [ArticleBlock]) -> [ArticleBlock] {
        var output: [ArticleBlock] = []
        var inList = false
        for block in blocks {
            if case .paragraph(let text) = block, isRelatedLabel(text) {
                inList = true
                continue
            }
            if inList, case .listItem = block { continue }
            if case .paragraph(let text) = block, text.hasPrefix(linkMark) {
                if !inList { output.append(.paragraph(String(text.dropFirst()))) }
                continue
            }
            inList = false
            output.append(block)
        }
        return output
    }

    private static func isRelatedLabel(_ text: String) -> Bool {
        text.count < 40 && text.hasSuffix(":") && ReaderCleanup.isBoilerplate(text)
    }

    private static func isSectionBreak(_ block: ArticleBlock) -> Bool {
        guard case .heading(let text) = block else { return false }
        let normalized = RomanianText.normalize(text)
        let breaks = [
            "video recomandate", "recomandari", "recomandate", "citeste si", "cititi si", "citeste mai mult", "articole similare",
            "te-ar putea interesa", "te ar putea interesa", "mai multe stiri", "cele mai citite", "stiri similare", "vezi si",
            "alte stiri", "nu rata", "articole recomandate", "comentarii", "lasa un comentariu", "pe aceeasi tema",
        ]
        return breaks.contains { normalized.hasPrefix($0) }
    }

    private static let inlineTags: Set<String> = [
        "a", "abbr", "b", "bdi", "cite", "code", "del", "em", "font", "i", "mark", "q", "s", "small", "span", "strong",
        "sub", "sup", "time", "u", "br", "wbr",
    ]

    private static func walk(_ element: Element, baseURL: URL, into output: inout [ArticleBlock]) {
        // Text written straight into a container, without a `<p>` around it.
        var loose: [Node] = []
        for node in element.getChildNodes() {
            guard let child = node as? Element else {
                if node is TextNode { loose.append(node) }
                continue
            }
            let tag = child.tagName().lowercased()
            if inlineTags.contains(tag), !holdsBlocks(child) {
                loose.append(child)
                continue
            }
            flush(&loose, into: &output)
            emit(child, tag: tag, baseURL: baseURL, into: &output)
        }
        flush(&loose, into: &output)
    }

    private static func emit(_ child: Element, tag: String, baseURL: URL, into output: inout [ArticleBlock]) {
        switch tag {
        case "p":
            appendImages(in: child, baseURL: baseURL, into: &output)
            var text = textBlocks(lines(of: child.getChildNodes()))
            if text.count == 1, case .paragraph(let line) = text[0], isHeadlineLink(child, baseURL: baseURL) { text = [.paragraph(linkMark + line)] }
            output += text
            appendEmbeds(in: child, into: &output)
        case "h2", "h3", "h4":
            guard !isHeadlineLink(child, baseURL: baseURL) else { return }
            append(text(of: child), as: ArticleBlock.heading, into: &output)
        case "blockquote":
            append(text(of: child), as: ArticleBlock.quote, into: &output)
            appendEmbeds(in: child, into: &output)
        case "ul", "ol":
            for item in child.children() where item.tagName() == "li" {
                append(text(of: item), as: ArticleBlock.listItem, into: &output)
                appendEmbeds(in: item, into: &output)
            }
        case "img":
            if let image = imageBlock(child, caption: nil, baseURL: baseURL) { output.append(image) }
        case "figure":
            figure(child, baseURL: baseURL, into: &output)
        case "table":
            if let caption = try? child.select("caption").first()?.text() {
                append(HTMLText.collapseWhitespace(caption), as: ArticleBlock.paragraph, into: &output)
            }
            if let table = TableExtractor.table(from: child) {
                output.append(table)
            } else {
                for cell in (try? child.select("td, th").array()) ?? [] where (try? cell.select("table").isEmpty()) == true {
                    walk(cell, baseURL: baseURL, into: &output)
                }
            }
        case EmbedExtractor.tag:
            if let card = EmbedExtractor.block(from: child) { output.append(card) }
        case CalloutExtractor.tag:
            if let callout = CalloutExtractor.block(from: child) { output.append(callout) }
        case "h1", "caption":
            return
        default:
            if child.hasClass("wp-caption") {
                figure(child, baseURL: baseURL, into: &output)
            } else {
                walk(child, baseURL: baseURL, into: &output)
            }
        }
    }

    private static func figure(_ figure: Element, baseURL: URL, into output: inout [ArticleBlock]) {
        let captions = try? figure.select("figcaption, .wp-caption-text")
        let caption = (try? captions?.first()?.text()).flatMap { $0.isEmpty ? nil : $0 }
        if let img = try? figure.select("img").first(), (try? figure.select("table").isEmpty()) == true {
            if let image = imageBlock(img, caption: caption, baseURL: baseURL) { output.append(image) }
            appendEmbeds(in: figure, into: &output)
            return
        }
        // A table, quote or embed wrapped in `<figure>`. Without one, a caption alone says nothing.
        _ = try? captions?.remove()
        let before = output.count
        walk(figure, baseURL: baseURL, into: &output)
        if output.count > before, let caption { append(caption, as: ArticleBlock.paragraph, into: &output) }
    }

    /// Inline wrapper (`<span><p>…`) that actually contains block content.
    private static func holdsBlocks(_ element: Element) -> Bool {
        !element.children().isEmpty()
            && ((try? element.select("p, div, ul, ol, table, figure, img, blockquote, h2, h3, h4, \(EmbedExtractor.tag), \(CalloutExtractor.tag)").isEmpty()) == false)
    }

    // MARK: Text

    /// Text of sibling nodes split at `<br>`; an empty string marks a blank line (`<br><br>`).
    static func lines(of nodes: [Node]) -> [String] {
        var lines = [""]
        func visit(_ node: Node) {
            if let text = node as? TextNode {
                lines[lines.count - 1] += text.getWholeText()
            } else if let element = node as? Element {
                switch element.tagName().lowercased() {
                case "br": lines.append("")
                case EmbedExtractor.tag, CalloutExtractor.tag: break
                default: element.getChildNodes().forEach(visit)
                }
            }
        }
        nodes.forEach(visit)
        return lines.map(HTMLText.collapseWhitespace)
    }

    /// Paragraphs are separated by blank lines; bulleted or numbered lines become list items and
    /// any other single `<br>` is a soft wrap.
    static func textBlocks(_ lines: [String]) -> [ArticleBlock] {
        var output: [ArticleBlock] = []
        var paragraph: [String] = []
        let dashed = lines.filter { $0.count <= 160 && $0.contains(/^[–-]\s+\S/) }.count >= 2
        let numbered = lines.filter { $0.contains(/^\d{1,2}[.)]\s+\S/) }.count >= 2
        func close() {
            let text = paragraph.joined(separator: " "), isStaff = paragraph.count > 1 && StaffLine.staff(lines: paragraph) != nil
            paragraph = []
            guard !isStaff else { return }
            if text.count > 1, isRelatedLabel(text) || !isBoilerplate(text) { output.append(.paragraph(text)) }
        }
        for line in lines {
            if line.isEmpty {
                close()
            } else if lines.count > 1, let bullet = line.prefixMatch(of: dashed ? /[*•●▪■➤–-]\s*(?=\S)/ : /[*•●▪■➤]\s*(?=\S)/) {
                close()
                let item = String(line[bullet.range.upperBound...])
                if item.count > 1, !isBoilerplate(item) { output.append(.listItem(item)) }
            } else if numbered, line.contains(/^\d{1,2}[.)]\s+\S/) {
                close()
                output.append(.listItem(line))
            } else {
                paragraph.append(line)
            }
        }
        close()
        return output
    }

    /// Loose text is kept only when it is prose of its own, not a stray label or a bare link.
    private static func flush(_ nodes: inout [Node], into output: inout [ArticleBlock]) {
        defer { nodes = [] }
        let own = nodes.reduce(0) { total, node in
            if let text = node as? TextNode { return total + HTMLText.collapseWhitespace(text.getWholeText()).count }
            guard let element = node as? Element, element.tagName() != "a" else { return total }
            return total + ((try? element.text().count) ?? 0)
        }
        guard own > 0 else { return }
        let blocks = textBlocks(lines(of: nodes))
        // An ad in the middle of a paragraph makes the parser close it early; the rest of the
        // sentence lands here and is joined back.
        if case .paragraph(let start)? = output.last, case .paragraph(let rest)? = blocks.first,
           let end = start.last, !".!?:…;”\"»)".contains(end),
           let next = rest.first, !next.isUppercase || ",–-".contains(end)
            || (end.isNumber && ["lei", "euro", "dolari"].contains { rest.lowercased().hasPrefix($0) }) {
            output[output.count - 1] = .paragraph(start + " " + rest)
            output += blocks.dropFirst()
        } else if own >= 60 {
            output += blocks
        }
    }

    /// A subheading that is only a link names another story (up to eleven in a row on Digi24, 2015).
    private static func isHeadlineLink(_ line: Element, baseURL: URL) -> Bool {
        guard let link = try? line.select("a[href]").first(), let whole = try? line.text(), let own = try? link.text(),
              own.split(separator: " ").count >= 4, own.count >= whole.count - 3,
              let target = URL(string: (try? link.attr("href")) ?? "", relativeTo: baseURL)?.absoluteURL else { return false }
        return target.host() != nil && target.path() != baseURL.path()
    }

    private static func text(of element: Element) -> String {
        HTMLText.collapseWhitespace((try? element.text()) ?? "")
    }

    private static func append(_ text: String, as make: (String) -> ArticleBlock, into output: inout [ArticleBlock]) {
        guard text.count > 1, !isBoilerplate(text) else { return }
        output.append(make(text))
    }

    private static func appendEmbeds(in element: Element, into output: inout [ArticleBlock]) {
        for placeholder in (try? element.select(EmbedExtractor.tag).array()) ?? [] {
            if let card = EmbedExtractor.block(from: placeholder) { output.append(card) }
        }
    }

    // MARK: Images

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
        // Avatars, share icons, pixels and banners are recognised by URL, declared size, and the
        // class / alt text of the image and its wrapper.
        var attributes = ["class", "id", "alt"].compactMap { try? img.attr($0) }
        if let parent = img.parent() {
            attributes += ["class", "id"].compactMap { try? parent.attr($0) }
        }
        let width = Int((try? img.attr("width")) ?? "")
        let height = Int((try? img.attr("height")) ?? "")
        guard ReaderImageFilter.isEditorial(url, width: width, height: height, attributes: attributes) else { return nil }
        return .image(url, caption: ReaderCleanup.cleanCaption(caption))
    }

    /// Calls to action, cross-promo lines and orphan filler that survive the selector cleanup.
    private static func isBoilerplate(_ text: String) -> Bool {
        ReaderCleanup.isBoilerplate(text) || ReaderCleanup.isOrphanFiller(text)
    }
}
