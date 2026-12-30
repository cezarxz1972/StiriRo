import Foundation

/// Which article each picture of a listing page belongs to.
///
/// One pass over the tags, keeping the open elements. When an element closes, the pictures in it that
/// have no owner yet go to the one article linked inside it; with two or more articles inside, nobody
/// can tell whose they are and they are dropped; with none, they wait for the element around it. A
/// picture never leaves a card of its own (`<article>`, `<li>`), a titled block or a link to
/// something else (a promo, a section, an author), so it cannot pass for the neighbour's.
enum CardPictures {
    struct Picture {
        var slug: String
        var url: URL
        var alt: String?
    }

    private struct Candidate {
        var url: URL
        var alt: String?
    }

    private enum Owner {
        case nobody
        case article(String)
        case several

        mutating func add(_ other: Owner) {
            switch (self, other) {
            case (_, .nobody), (.several, _): break
            case (.nobody, _): self = other
            case (.article(let own), .article(let new)) where own == new: break
            default: self = .several
            }
        }
    }

    private struct Element {
        var name: String
        var owner = Owner.nobody
        var pictures: [Candidate] = []
        /// A link that goes elsewhere than to a listed article.
        var isOtherLink = false
        var isArticleLink = false
        var hasHeading = false
    }

    private static let void: Set<String> = [
        "img", "source", "br", "hr", "input", "meta", "link", "area", "base", "col", "embed", "param", "track", "wbr",
    ]
    /// Their content is not markup, or is never shown.
    private static let raw: Set<String> = ["script", "style", "template", "svg", "textarea", "title", "iframe"]
    private static let cards: Set<String> = ["article", "li", "aside", "nav", "footer"]
    /// The page itself: what is left there belongs to no card.
    private static let pageLevel: Set<String> = ["", "html", "body", "main"]
    private static let headings: Set<String> = ["h1", "h2", "h3", "h4"]

    /// Pictures with their article, in document order for each article.
    static func pictures(html: String, slugs: Set<String>, base: URL) -> [Picture] {
        guard !slugs.isEmpty else { return [] }
        let bytes = Array(html.utf8)
        var result: [Picture] = []
        var open = [Element(name: "")]

        func closeLast() {
            guard let element = open.popLast() else { return }
            var left: [Candidate] = []
            switch element.owner {
            case .article(let slug):
                if !pageLevel.contains(element.name) {
                    result += element.pictures.map { Picture(slug: slug, url: $0.url, alt: $0.alt) }
                }
            case .several:
                break
            case .nobody:
                // Inside a link that wraps the whole card, everything is that article's.
                if open.contains(where: { $0.name == "a" && $0.isArticleLink }) {
                    left = element.pictures
                } else if !element.isOtherLink, !element.hasHeading, !cards.contains(element.name) { left = element.pictures }
            }
            guard !open.isEmpty else { return }
            let parent = open.count - 1
            open[parent].pictures += left
            open[parent].owner.add(element.owner)
            // A heading titles what is around it, until an article link says whose it is.
            if case .nobody = element.owner, element.hasHeading || headings.contains(element.name) { open[parent].hasHeading = true }
        }

        /// Closes everything down to the last open `name`; a stray closing tag closes nothing.
        func close(_ name: String, within limits: Set<String> = []) {
            for index in open.indices.dropFirst().reversed() {
                if open[index].name == name {
                    while open.count > index { closeLast() }
                    return
                }
                if limits.contains(open[index].name) { return }
            }
        }

        var position = 0
        while let start = bytes[position...].firstIndex(of: UInt8(ascii: "<")) {
            guard start + 1 < bytes.count else { break }
            if bytes[start...].starts(with: "<!--".utf8) {
                position = end(of: "-->", in: bytes, from: start + 4)
                continue
            }
            let isClosing = bytes[start + 1] == UInt8(ascii: "/")
            let nameStart = isClosing ? start + 2 : start + 1
            let nameEnd = bytes[nameStart...].firstIndex { !isNameByte($0) } ?? bytes.count
            guard nameEnd > nameStart else {
                position = start + 1
                continue
            }
            let name = String(decoding: bytes[nameStart..<nameEnd], as: UTF8.self).lowercased()
            let tagEnd = self.tagEnd(in: bytes, from: nameEnd)
            position = tagEnd
            if isClosing {
                close(name)
                continue
            }
            let isEmpty = void.contains(name) || (tagEnd >= 2 && bytes[tagEnd - 2] == UInt8(ascii: "/") && name != "a")
            if raw.contains(name) {
                if !isEmpty { position = end(of: "</\(name)", in: bytes, from: tagEnd) }
                continue
            }
            if name == "img" || name == "source" {
                let tag = String(decoding: bytes[start..<tagEnd], as: UTF8.self)
                if let url = ThumbnailExtractor.firstImage(in: tag[...], base: base) {
                    open[open.count - 1].pictures.append(Candidate(url: url, alt: ThumbnailExtractor.attribute("alt", in: tag[...])))
                }
                continue
            }
            guard !isEmpty else { continue }
            // Items of a list whose closing tags were left out.
            if name == "li" { close("li", within: ["ul", "ol"]) }
            var element = Element(name: name)
            let hasStyle = contains("background-image", in: bytes[nameEnd..<tagEnd])
            if name == "a" || hasStyle {
                let tag = String(decoding: bytes[start..<tagEnd], as: UTF8.self)
                if name == "a", let href = ThumbnailExtractor.attribute("href", in: tag[...]), !href.isEmpty, !href.hasPrefix("#") {
                    let slug = URL(string: href.replacing("&amp;", with: "&"), relativeTo: base).map { URLCanonicalizer.slug(of: $0.absoluteURL) }
                    if let slug, slugs.contains(slug) {
                        element.owner = .article(slug)
                        element.isArticleLink = true
                    } else { element.isOtherLink = true }
                }
                if hasStyle, let url = backgroundImage(in: tag).flatMap({ ThumbnailExtractor.resolve($0, base: base) }) {
                    element.pictures.append(Candidate(url: url))
                }
            }
            open.append(element)
        }
        while !open.isEmpty { closeLast() }
        return result
    }

    private static func backgroundImage(in tag: String) -> String? {
        let tag = tag.replacing("&quot;", with: "\"").replacing("&#039;", with: "'")
        return tag.firstMatch(of: /background-image:\s*url\(\s*['"]?([^'")]+)['"]?\s*\)/).map { String($0.output.1) }
    }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
            || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "-")
    }

    /// Just after the tag's `>`; one inside a quoted attribute does not count. As in browsers, only a quote
    /// after `=` opens a value: a stray one (`alt="Filmul "Titlu""`) must not swallow the cards after it.
    private static func tagEnd(in bytes: [UInt8], from start: Int) -> Int {
        var quote: UInt8?
        var previous = UInt8(ascii: " ")
        var index = start
        while index < bytes.count {
            let byte = bytes[index]
            if let open = quote {
                if byte == open { quote = nil }
            } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'"), previous == UInt8(ascii: "=") {
                quote = byte
            } else if byte == UInt8(ascii: ">") {
                return index + 1
            }
            if byte > UInt8(ascii: " ") { previous = byte }
            index += 1
        }
        return bytes.count
    }

    /// Where `text` (lowercase ASCII) next begins, or the end. The closing tag itself is read as a stray one.
    private static func end(of text: String, in bytes: [UInt8], from start: Int) -> Int {
        let wanted = Array(text.utf8)
        var index = start
        while index + wanted.count <= bytes.count {
            if matches(wanted, in: bytes, at: index) { return index }
            index += 1
        }
        return bytes.count
    }

    private static func contains(_ text: StaticString, in bytes: ArraySlice<UInt8>) -> Bool {
        let wanted = Array("\(text)".utf8)
        guard bytes.count >= wanted.count else { return false }
        return (bytes.startIndex...(bytes.endIndex - wanted.count)).contains { index in
            bytes[index] == wanted[0] && bytes[index..<(index + wanted.count)].elementsEqual(wanted)
        }
    }

    private static func matches(_ wanted: [UInt8], in bytes: [UInt8], at index: Int) -> Bool {
        for (offset, byte) in wanted.enumerated() where bytes[index + offset] | 0x20 != byte | 0x20 { return false }
        return true
    }
}
