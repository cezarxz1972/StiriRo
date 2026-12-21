import Foundation

/// Validation and normalization of links typed or pasted into „Deschide link în Reader" (⇧⌘O).
public enum ExternalURL {
    /// Query parameters that only track the click; dropped so the same article keeps one identity.
    static let trackingParameters: Set<String> = [
        "fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "igshid", "mc_cid", "mc_eid",
        "_ga", "_gl", "ref_src", "ref_url", "cmpid", "ocid", "spm", "share", "s_cid", "at_medium", "at_campaign",
    ]

    /// A clean `https://` / `http://` URL from user input, or nil when it is not a web link.
    ///
    /// Accepts surrounding spaces, quotes and angle brackets (`<https://…>` from Mail), adds
    /// `https://` to a bare `site.ro/path`, lowercases the host, removes the fragment, tracking
    /// parameters (`utm_*`, `fbclid`, …) and a lone trailing `?`. Other schemes (`file:`,
    /// `javascript:`, `mailto:`), credentials in the URL, hosts without a dot and whitespace
    /// inside the link are refused.
    public static func normalize(_ input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let wrappers: [(Character, Character)] = [("<", ">"), ("\"", "\""), ("'", "'"), ("„", "”"), ("(", ")")]
        for (open, close) in wrappers where text.first == open && text.last == close && text.count > 2 {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }

        let lower = text.lowercased()
        if lower.hasPrefix("//") {
            text = "https:" + text
        } else if !lower.hasPrefix("http://") && !lower.hasPrefix("https://") {
            // Any other explicit scheme is refused ("javascript:", "file:", "mailto:" …); a
            // colon after a dotted host is a port ("site.ro:8080/…").
            if let colon = lower.firstIndex(of: ":") {
                let candidate = lower[..<colon]
                let isScheme = !candidate.isEmpty && !candidate.contains(".")
                    && candidate.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-") }
                if isScheme { return nil }
            }
            if lower.hasPrefix("www.") || lower.contains(".") {
                text = "https://" + text
            } else {
                return nil
            }
        }

        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              components.user == nil, components.password == nil,
              let rawHost = components.host, !rawHost.isEmpty else { return nil }
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard host.contains("."), host.split(separator: ".").allSatisfy({ !$0.isEmpty }),
              host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else { return nil }
        components.scheme = scheme
        components.host = host
        components.fragment = nil
        if let items = components.queryItems {
            let kept = items.filter { item in
                let name = item.name.lowercased()
                return !name.hasPrefix("utm_") && !trackingParameters.contains(name)
            }
            components.queryItems = kept.isEmpty ? nil : kept
        }
        if components.path.isEmpty { components.path = "/" }
        return components.url
    }

    /// The link to pre-fill from the clipboard: only text that is exactly one explicit
    /// `http(s)://` link (never a sentence that happens to contain a domain).
    public static func pasteboardLink(_ text: String?) -> URL? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("<http") else { return nil }
        return normalize(trimmed)
    }

    /// `nytimes.com` from `https://www.nytimes.com/…` (no `www.`, lowercased).
    public static func domain(of url: URL) -> String {
        cleanDomain(url.host() ?? "")
    }

    static func cleanDomain(_ host: String) -> String {
        var host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return String(host.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }.prefix(100))
    }

    /// Stable identity of an external article: the normalized URL with `www.` removed and no
    /// trailing slash. The query is kept (many sites identify articles by `?id=`), except
    /// tracking parameters. A link to one of the aggregated outlets uses the outlets' own
    /// canonical form, so it matches the same article in the feed, history and saved list.
    public static func articleID(for url: URL) -> String {
        if NewsSource(articleURL: url) != nil { return URLCanonicalizer.canonical(url) }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        components.scheme = "https"
        components.host = domain(of: url)
        components.fragment = nil
        var path = components.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        components.path = path
        return components.string ?? url.absoluteString
    }
}

/// Turns an arbitrary page read through `ArticleExtractor` into an `Article` the Reader,
/// Salvate and the FTS5 index understand.
public enum ExternalArticle {
    /// The article for `url` and its extraction. An outlet NewsRo aggregates keeps its own
    /// source; any other site gets the `Extern / Web` source named after its domain.
    public static func make(url: URL, extracted: ExtractedArticle, now: Date = .now) -> Article {
        let source = NewsSource(articleURL: url) ?? .external(domain: ExternalURL.domain(of: url))
        let title = extracted.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let lead = extracted.blocks.lazy.compactMap { block -> String? in
            if case .paragraph(let text) = block, text.count >= 40 { return text }
            return nil
        }.first ?? ""
        return Article(
            id: ExternalURL.articleID(for: url),
            source: source,
            title: title.isEmpty ? ExternalURL.domain(of: url) : title,
            summary: summary(lead),
            url: url,
            imageURL: extracted.leadImageURL,
            publishedAt: extracted.publishedAt ?? now,
            category: .divers,
            rawCategory: nil,
            isNoise: false,
            author: extracted.author,
            // A page that prints no date is never shown as "chiar acum".
            datePrecision: extracted.publishedAt == nil ? .unknown : .second
        )
    }

    /// The lead trimmed to about 300 characters on a word boundary.
    static func summary(_ lead: String, limit: Int = 300) -> String {
        guard lead.count > limit else { return lead }
        let cut = lead.prefix(limit)
        let end = cut.lastIndex(of: " ") ?? cut.endIndex
        return String(cut[..<end]).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Whether the page yielded something worth reading (a real body, not just a title).
    public static func isReadable(_ extracted: ExtractedArticle) -> Bool {
        extracted.method != .feedSummary && !extracted.blocks.isEmpty
    }
}
