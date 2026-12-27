import Foundation
import SwiftSoup

/// Multi-layer byline extraction from an article page:
/// 1. JSON-LD `NewsArticle` / `Article` / `@graph` → `author` (string, object, array, `@id` ref).
/// 2. Meta tags: `author`, `article:author`, `parsely-author`, `cXenseParse:author`,
///    `sailthru.author`, `dc.creator` (names only; numeric / hex ids and profile URLs rejected).
/// 3. Author-archive links (`/autor/…`, `/autori/…`, `/author/…`): the link `title`, its text,
///    or, when the text is only initials ("M.I."), the name in the link's slug.
/// 4. Agerpres credit line "AGERPRES/(AS - autor: Ion Pop, editor: Maria Nica, editor online: …)", and
///    Digi24's until 2020 (`StaffLine`).
/// 5. Source-specific HTML selectors, then generic ones (`[rel=author]`, `.author`).
/// 6. When all of that names only the desk: the journalist named in the story (`SignOff`).
///
/// A named journalist always wins over initials, and both over a desk byline ("Redacția
/// Digi24", "agerpres.ro"), which is kept only as the last fallback.
///
/// Live bylines verified December 2026:
/// - Digi24: "Editor : <a href="/autor/maria-isopescu">M.I.</a>"; cXenseParse:author is a number.
/// - Știrile ProTV: JSON-LD `author: [{"@type":"Person","name":…}]` + "autor <a href="/autor/…/">Nume</a>".
/// - Observator: "Editor <a href="/autori/iulia-iancu-id133.html" title="Iulia Iancu">I.I.</a>".
/// - Agerpres: meta author "agerpres.ro" (desk) + credit line at the end of the text.
/// - Kanal D: `article:author` / `cXenseParse:author` "Cristina Mocanu", "Autor: <a>…</a>".
/// - HotNews: `parsely-author` (REST: `parsely.meta.author`).
public enum AuthorExtractor {
    /// Fast path for enrichment: regex over the raw HTML; the DOM is parsed only when none of the
    /// regex layers names a journalist.
    public static func author(html: String, url: URL) -> String? {
        let fast = jsonLDAuthors(html: html) + metaAuthors(html: html) + linkAuthors(html: html) + [agerpresCredit(html: html), StaffLine.byline(html: html)]
        if let named = AuthorNormalizer.best(fast), !AuthorNormalizer.isDesk(named), !AuthorNormalizer.isInitials(named) { return named }
        let selectors = (try? SwiftSoup.parse(html, url.absoluteString)).map { selectorAuthors(document: $0, url: url) } ?? []
        return best(fast + selectors, html: html, url: url)
    }

    /// Same layers on an already parsed document (used by `ArticleExtractor`).
    static func author(document: Document, url: URL, structuredAuthor: String?) -> String? {
        let metas = metaNames.compactMap { name in
            (try? document.select("meta[name=\(name)], meta[property=\(name)]").first()?.attr("content")).flatMap(nonURL)
        }
        let html = (try? document.outerHtml()) ?? ""
        let links = linkAuthors(html: html)
        return best([structuredAuthor] + metas + links + [agerpresCredit(html: html), StaffLine.byline(html: html)] + selectorAuthors(document: document, url: url),
                    html: html, url: url)
    }

    /// The byline; when it is only the desk, the journalist the story itself names (`SignOff`).
    private static func best(_ candidates: [String?], html: String, url: URL) -> String? {
        let byline = AuthorNormalizer.best(agreeing(candidates))
        if let byline, !AuthorNormalizer.isDesk(byline), !AuthorNormalizer.isInitials(byline) { return byline }
        return SignOff.journalist(html: html, url: url) ?? byline
    }

    /// A story signed "R.V." is by nobody whose initials are others: that name stands on the page
    /// for another story.
    static func agreeing(_ candidates: [String?]) -> [String?] {
        let names = candidates.map { $0.flatMap(AuthorNormalizer.normalize) }
        func letters(_ text: some StringProtocol) -> [Character] { Array(RomanianText.normalize(String(text)).filter(\.isLetter)) }
        guard let initials = names.lazy.compactMap({ $0 }).first(where: { $0.contains(".") && AuthorNormalizer.isInitials($0) }).map(letters) else { return candidates }
        return names.map { name in
            guard let name, !AuthorNormalizer.isDesk(name), !AuthorNormalizer.isInitials(name) else { return name }
            var rest = initials[...]
            for word in name.split(whereSeparator: { !$0.isLetter }) where rest.first == letters(word).first { rest.removeFirst() }
            return rest.isEmpty ? name : nil
        }
    }

    static let metaNames = ["author", "article:author", "dc.creator", "parsely-author", "sailthru.author", "cXenseParse:author"]

    static func selectorAuthors(document: Document, url: URL) -> [String?] {
        let rules = ExtractionRules.rules(for: NewsSource(articleURL: url))
        let generic = ["[rel=author]", "[itemprop=author] [itemprop=name]", "[itemprop=author]", ".byline", ".author-name", ".author", authorBox, "a[href*=/autor/]", "a[href*=/author/]"]
        return (rules.author + generic).map { selector in
            guard selector == authorBox else { return try? document.select(selector).first()?.text() }
            // HotNews puts "autori-userid-4" on the box of the whole story, whose first link is a section.
            let box = try? document.select(selector).first { ((try? $0.text().count) ?? 0) <= 200 }
            return try? box?.select("a").first()?.text()
        }
    }

    private static let authorBox = "[class*=autor]"

    static func jsonLDAuthors(html: String) -> [String?] {
        var names: [String?] = []
        for match in MarkupScan.matches(of: /<script[^>]*application\/ld\+json[^>]*>(.*?)<\/script>/.dotMatchesNewlines().ignoresCase(),
                                        startingWith: "<script", in: html) {
            guard let data = String(match.output.1).data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
                  let article = StructuredData.findArticle(in: json) else { continue }
            let author = article["author"]
            // `{"@id": "#/schema/person/…"}` points into the @graph: resolve it.
            if let reference = (author as? [String: Any])?["@id"] as? String, (author as? [String: Any])?["name"] == nil,
               let person = StructuredData.node(withID: reference, in: json) {
                names.append(StructuredData.name(from: person))
            } else if let list = author as? [Any] {
                // Several people: keep them all in one byline ("Ion Pop, Ana Ene").
                let people = list.compactMap { StructuredData.name(from: $0) }.compactMap(AuthorNormalizer.normalize)
                    .filter { !AuthorNormalizer.isDesk($0) }
                names.append(people.isEmpty ? StructuredData.name(from: author) : people.joined(separator: ", "))
            } else {
                names.append(StructuredData.name(from: author))
            }
        }
        return names
    }

    static func metaAuthors(html: String) -> [String?] {
        var names: [String?] = []
        let wanted = metaNames.map { "\"\($0.lowercased())\"" }
        for match in MarkupScan.matches(of: /<meta\b[^>]*>/.ignoresCase(), startingWith: "<meta", in: html) {
            let tag = match.output
            let lower = tag.lowercased()
            guard wanted.contains(where: lower.contains) else { continue }
            if let content = tag.firstMatch(of: /content\s*=\s*"([^"]*)"/.ignoresCase()) {
                names.append(nonURL(String(content.output.1)))
            }
        }
        return names
    }

    /// The name in the story's author link: `title` attribute, link text, or the slug when the text
    /// is only initials. The first link outside menus, side columns and the footer is the story's; the
    /// ones after it stand on the cards of other stories.
    static func linkAuthors(html: String) -> [String?] {
        guard MarkupScan.contains("/autor", in: html) || MarkupScan.contains("/author/", in: html) else { return [] }
        let pattern = /<a\b([^>]*?href="[^"]*\/(?:autor|autori|author)\/([^"?#]+)[^"]*"[^>]*)>(.*?)<\/a>/.dotMatchesNewlines().ignoresCase()
        let asides: [[(open: String.Index, close: String.Index)]] = [
            blocks(MarkupScan.starts(of: "<nav", in: html), MarkupScan.starts(of: "</nav", in: html)),
            blocks(MarkupScan.starts(of: "<aside", in: html), MarkupScan.starts(of: "</aside", in: html)),
            blocks(MarkupScan.starts(of: "<footer", in: html), MarkupScan.starts(of: "</footer", in: html)),
        ]
        for match in MarkupScan.matches(of: pattern, startingWith: "<a", in: html, limit: 6)
        where !asides.joined().contains(where: { $0.open < match.range.lowerBound && match.range.lowerBound < $0.close }) {
            let attributes = String(match.output.1)
            let slug = String(match.output.2)
            let text = HTMLText.plainText(String(match.output.3))
            if let title = attributes.firstMatch(of: /title="([^"]+)"/)?.output.1,
               let name = AuthorNormalizer.normalize(String(title)), !AuthorNormalizer.isInitials(name) {
                return [name]
            }
            if let name = AuthorNormalizer.normalize(text), !AuthorNormalizer.isInitials(name), text.count < 60 { return [name] }
            if let name = AuthorNormalizer.name(fromAuthorSlug: slug) ?? AuthorNormalizer.normalize(text) { return [name] }
        }
        return []
    }

    /// Each opening tag with the closing one that follows it; an unclosed one encloses nothing.
    private static func blocks(_ opens: [String.Index], _ closes: [String.Index]) -> [(open: String.Index, close: String.Index)] {
        opens.compactMap { open in closes.first { $0 > open }.map { (open, $0) } }
    }

    /// Agerpres credit line: the reporter ("autor:") first, else the editor.
    static func agerpresCredit(html: String) -> String? {
        guard let match = MarkupScan.matches(of: /AGERPRES\s*\/\s*\(([^)]{3,200})\)/, startingWith: "AGERPRES", in: html,
                                             ignoringCase: false, limit: 1).first else { return nil }
        let credit = HTMLText.plainText(String(match.output.1))
        let parts = credit.split(whereSeparator: { $0 == "," || $0 == ";" }).map { $0.trimmingCharacters(in: .whitespaces) }
        func value(_ label: String) -> String? {
            for part in parts {
                let folded = RomanianText.foldKeepingPunctuation(part)
                guard let range = folded.range(of: label + ":") else { continue }
                // "editor online:" is the web editor, not the "editor:" we look for.
                if label == "editor", folded.contains("editor online") { continue }
                let offset = folded.distance(from: folded.startIndex, to: range.upperBound)
                return String(part.dropFirst(offset)).trimmingCharacters(in: .whitespaces)
            }
            return nil
        }
        return value("autor") ?? value("redactor") ?? value("editor") ?? value("editor online")
    }

    private static func nonURL(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        return trimmed.lowercased().hasPrefix("http") ? nil : trimmed
    }
}
