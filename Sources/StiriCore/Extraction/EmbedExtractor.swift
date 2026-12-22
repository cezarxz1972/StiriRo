import Foundation
import SwiftSoup

/// Turns social embeds (YouTube, Facebook, X, Instagram, TikTok) into `.embedCard` blocks.
///
/// Embeds are swapped for a small placeholder element before the junk pass, which would
/// otherwise strip the iframe or the surrounding "social" box; the block walker then emits the
/// card where the post stood in the text. Nothing is ever loaded from the platform.
enum EmbedExtractor {
    static let tag = "stiri-embed"

    struct Card: Equatable {
        var platform: EmbedPlatform
        var title: String
        var excerpt = ""
        var url: URL
    }

    /// Replaces every embed in the document. `mainVideo` is already playable at the top of the
    /// reader, so its own embed is dropped instead of repeated.
    static func markEmbeds(in document: Document, baseURL: URL, mainVideo: ArticleVideo?) {
        let videoTargets = [mainVideo?.url, mainVideo?.embedURL].compactMap { $0 }.compactMap { target($0)?.url }
        var seen: Set<URL> = Set(videoTargets)
        let selector = "blockquote, iframe, .fb-post[data-href], .fb-video[data-href]"
        for element in (try? document.select(selector).array()) ?? [] {
            guard let card = card(for: element, baseURL: baseURL) else { continue }
            guard seen.insert(card.url).inserted else {
                try? element.remove()
                continue
            }
            let placeholder = Element(Tag(tag), "")
            _ = try? placeholder.attr("platform", card.platform.rawValue)
            _ = try? placeholder.attr("title", card.title)
            _ = try? placeholder.attr("excerpt", card.excerpt)
            _ = try? placeholder.attr("url", card.url.absoluteString)
            try? element.replaceWith(placeholder)
        }
    }

    static func block(from placeholder: Element) -> ArticleBlock? {
        guard let platform = (try? placeholder.attr("platform")).flatMap(EmbedPlatform.init(rawValue:)),
              let url = (try? placeholder.attr("url")).flatMap({ URL(string: $0) }) else { return nil }
        return .embedCard(platform: platform, title: (try? placeholder.attr("title")) ?? platform.displayName,
                          excerpt: (try? placeholder.attr("excerpt")) ?? "", url: url)
    }

    // MARK: Recognition

    static func card(for element: Element, baseURL: URL) -> Card? {
        switch element.tagName().lowercased() {
        case "blockquote": return quoteCard(element)
        case "iframe":
            let sources = ["src", "data-src", "data-lazy-src", "data-cfsrc"].compactMap { try? element.attr($0) }
            guard let raw = sources.first(where: { !$0.isEmpty && !$0.hasPrefix("about:") }),
                  let url = URL(string: raw, relativeTo: baseURL)?.absoluteURL, let found = target(url) else { return nil }
            let label = HTMLText.collapseWhitespace((try? element.attr("title")) ?? "")
            let isGeneric = label.isEmpty || ["youtube", "facebook", "video player", "embed", "iframe"].contains { label.lowercased().contains($0) }
            return Card(platform: found.platform, title: isGeneric ? found.title : label, url: found.url)
        default:
            guard let href = try? element.attr("data-href"), let url = URL(string: href), let found = target(url) else { return nil }
            return Card(platform: found.platform, title: found.title, excerpt: text(element, "p"), url: found.url)
        }
    }

    private static func quoteCard(_ quote: Element) -> Card? {
        let name = ((try? quote.className()) ?? "").lowercased()
        let links = ((try? quote.select("a[href]").array()) ?? []).compactMap { try? $0.attr("href") }
        if name.contains("instagram-media") {
            let raw = (try? quote.attr("data-instgrm-permalink")).flatMap { $0.isEmpty ? nil : $0 } ?? links.first
            guard let found = raw.flatMap({ URL(string: $0) }).flatMap(target) else { return nil }
            let credit = HTMLText.collapseWhitespace((try? quote.text()) ?? "")
            let author = credit.firstMatch(of: /(?i)(?:shared by|distribuit[ăa] de)\s+(.+?\))/).map { String($0.output.1) }
            return Card(platform: .instagram, title: author ?? found.title, url: found.url)
        }
        if name.contains("tiktok-embed") {
            guard let found = (try? quote.attr("cite")).flatMap({ URL(string: $0) }).flatMap(target) else { return nil }
            return Card(platform: .tiktok, title: found.title, excerpt: text(quote, "p"), url: found.url)
        }
        // X / Twitter: the permalink is the dated link that closes the quote.
        guard name.contains("twitter-") || links.last?.contains("/status/") == true,
              let found = links.last(where: { $0.contains("/status/") }).flatMap({ URL(string: $0) }).flatMap(target),
              found.platform == .x else { return nil }
        let full = HTMLText.collapseWhitespace((try? quote.text()) ?? "")
        let author = full.matches(of: /[—–-]\s*([^—]{1,80}?\(@\w+\))/).last.map { String($0.output.1) }
        return Card(platform: .x, title: author ?? found.title, excerpt: text(quote, "p"), url: found.url)
    }

    /// First text paragraph of a post without its t.co / pic.twitter.com tail.
    private static func text(_ element: Element, _ selector: String) -> String {
        let paragraph = ((try? element.select(selector).array()) ?? []).lazy.compactMap { try? $0.text() }
            .map { HTMLText.plainText($0.replacing(/(?:https?:\/\/)?(?:t\.co|pic\.twitter\.com)\/\w+/, with: "")) }
            .first { $0.count > 1 } ?? ""
        // "— Name (@handle) March 10, 2024": the credit line alone is not an excerpt.
        return paragraph.hasPrefix("—") ? "" : paragraph
    }

    /// The public page behind a player, plugin or post URL; nil for anything else (ads, maps,
    /// "follow our page" boxes).
    static func target(_ url: URL) -> (platform: EmbedPlatform, title: String, url: URL)? {
        let host = (url.host()?.lowercased() ?? "").replacing(/^(?:www|m|mobile|web)\./, with: "")
        let path = url.path()
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        func segment(after marker: String) -> String? {
            guard let range = path.range(of: marker) else { return nil }
            return path[range.upperBound...].split(separator: "/").first.map(String.init)
        }
        func handle(_ segment: Substring?) -> String? {
            segment.map(String.init).flatMap { $0.contains(/^@?[\w.]{2,}$/) ? "@" + $0.replacing("@", with: "") : nil }
        }

        switch host {
        case "youtube.com", "youtube-nocookie.com", "youtu.be":
            let id = host == "youtu.be" ? path.split(separator: "/").first.map(String.init)
                : segment(after: "/embed/") ?? segment(after: "/shorts/") ?? value("v")
            guard let id, id.contains(/^[\w-]{11}$/), let page = URL(string: "https://www.youtube.com/watch?v=\(id)") else { return nil }
            return (.youtube, "Clip pe YouTube", page)
        case "facebook.com":
            if path.contains("/plugins/") {
                guard path.contains("post.php") || path.contains("video.php"),
                      let href = value("href").flatMap({ URL(string: $0) }), href.path() != "/" else { return nil }
                return target(href)
            }
            let markers = ["/videos/", "/reel/", "/posts/", "/photo", "permalink.php", "/watch", "/share/", "story.php"]
            guard markers.contains(where: path.contains) else { return nil }
            let isClip = ["/videos/", "/reel/", "/watch"].contains(where: path.contains)
            let owner = path.split(separator: "/").first.map(String.init) ?? ""
            let named = owner.contains(/^[A-Za-z][\w.]{3,}$/) && !["reel", "watch", "photo", "photo.php", "share", "permalink.php", "story.php"].contains(owner)
            let kind = isClip ? "Clip pe Facebook" : "Postare pe Facebook"
            return clean(url, keeping: ["story_fbid", "id", "fbid", "v"]).map { (.facebook, named ? "\(kind) · \(owner)" : kind, $0) }
        case "twitter.com", "x.com":
            guard path.contains("/status/") else { return nil }
            return clean(url, keeping: []).map { (.x, handle(path.split(separator: "/").first) ?? "Postare pe X", $0) }
        case "platform.twitter.com", "platform.x.com":
            guard let id = value("id"), id.allSatisfy(\.isNumber), let page = URL(string: "https://x.com/i/status/\(id)") else { return nil }
            return (.x, "Postare pe X", page)
        case "instagram.com":
            let parts = path.split(separator: "/").map(String.init)
            guard let index = parts.firstIndex(where: { ["p", "reel", "tv"].contains($0) }), parts.indices.contains(index + 1),
                  let page = URL(string: "https://www.instagram.com/\(parts[index])/\(parts[index + 1])/") else { return nil }
            return (.instagram, "Postare pe Instagram", page)
        case "tiktok.com":
            if let id = segment(after: "/embed/v2/") ?? segment(after: "/player/v1/"), id.allSatisfy(\.isNumber),
               let page = URL(string: "https://www.tiktok.com/@/video/\(id)") { return (.tiktok, "Clip pe TikTok", page) }
            guard path.contains("/video/") || path.contains("/photo/") else { return nil }
            return clean(url, keeping: []).map { (.tiktok, handle(path.split(separator: "/").first) ?? "Clip pe TikTok", $0) }
        default:
            return nil
        }
    }

    /// https, no tracking query (only the parameters that identify the post).
    private static func clean(_ url: URL, keeping names: Set<String>) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        parts.scheme = "https"
        parts.fragment = nil
        let kept = (parts.queryItems ?? []).filter { names.contains($0.name) }
        parts.queryItems = kept.isEmpty ? nil : kept
        return parts.url
    }
}
