import Foundation

/// The one place that turns whatever an outlet prints (feed fields, `og:image`, lazy-load attributes,
/// `srcset`) into a usable thumbnail URL, or nil when it is a badge, a placeholder or a pixel.
public enum ThumbnailExtractor {
    /// Card thumbnails are drawn at 600–1200 px; larger files only cost time and memory.
    static let idealWidths = 600...1200

    // MARK: Pages

    /// `og:image`, `twitter:image`, the picture its JSON-LD names, then the first real picture of the
    /// article itself.
    ///
    /// Știrile ProTV shares its logo for many old stories whose picture is only in the JSON-LD, and
    /// what follows the text there belongs to other stories: no picture is better than one of those.
    public static func pageImage(html: String, baseURL: URL) -> URL? {
        let head = String(html.prefix(250_000))
        return pageImage(head: head, tags: MetaTags(head), baseURL: baseURL)
    }

    static func pageImage(head: String, tags: MetaTags, baseURL: URL) -> URL? {
        for name in ["og:image:secure_url", "og:image", "og:image:url", "twitter:image", "twitter:image:src"] {
            if let value = tags.value(name), let url = resolve(value, base: baseURL) { return url }
        }
        if let url = structuredImage(head: head, baseURL: baseURL) { return url }
        guard !ProTVEcosystemRegistry.isAllowed(host: baseURL.host()) else { return nil }
        if let start = MarkupScan.starts(of: "<article", in: head, limit: 1).first {
            let end = head.range(of: "</article", options: .caseInsensitive, range: start..<head.endIndex)?.lowerBound ?? head.endIndex
            return firstImage(in: ownMarkup(head[start..<end])[...], base: baseURL)
        }
        guard let start = MarkupScan.starts(of: "<h1", in: head, limit: 1).first else { return nil }
        return firstImage(in: ownMarkup(head[start...])[...], base: baseURL)
    }

    /// Without sidebars, related stories, promos, banners and the footer.
    private static func ownMarkup(_ fragment: Substring) -> String {
        var text = ListingRegion.mainContent(String(fragment))
        for name in ["div", "section", "ul", "figure", "a"] {
            text = ListingRegion.removeElements(named: name, in: text) { tag in
                guard let names = ListingRegion.classAndID(tag.lowercased()) else { return false }
                // Whole names: "elementor-widget-image" is how some sites wrap their own photo.
                return names.split(whereSeparator: \.isWhitespace).contains { name in
                    ["promo", "banner", "widget", "advert", "ads"].contains(String(name.prefix { $0.isLetter }))
                }
            }
        }
        return text
    }

    /// `"image"` (an address, an ImageObject or a list of either) or `"thumbnailUrl"` of the page's
    /// NewsArticle, else of its VideoObject.
    static func structuredImage(head: String, baseURL: URL) -> URL? {
        for script in MarkupScan.matches(of: /<script\b[^>]*application\/ld\+json[^>]*>(.*?)<\/script>/.dotMatchesNewlines().ignoresCase(),
                                         startingWith: "<script", in: head, limit: 40) {
            let text = script.output.1
            guard let type = text.firstMatch(of: /"@type"\s*:\s*\[?\s*"(?:[A-Za-z]*Article|LiveBlogPosting|VideoObject)"/) else { continue }
            let node = text[type.range.upperBound...]
            for match in node.matches(of: /"(?:image|thumbnailUrl)"\s*:\s*\[?\s*(?:\{[^{}]*?"url"\s*:\s*)?"([^"]+)"/) {
                let value = String(match.output.1)
                if value.contains("/"), let url = resolve(value, base: baseURL) { return url }
            }
        }
        return nil
    }

    // MARK: Markup

    /// The first usable image of a fragment, in document order: `<picture><source srcset>` before the
    /// `<img>` it wraps, and on an `<img>` its own `srcset`, `data-src`, `data-lazy-src`,
    /// `data-original` and `src`.
    static func firstImage(in text: Substring, base: URL?) -> URL? {
        for match in text.matches(of: /<(img|source)\b[^>]*>/.ignoresCase()) {
            let tag = match.output.0
            if PromoImageFilter.isPromoTag(tag) || isTrackingPixel(tag) { continue }
            let isSource = match.output.1.lowercased() == "source"
            // `<source src>` is audio or video; only its srcset is a picture.
            let attributes = isSource ? ["srcset", "data-srcset"]
                : ["srcset", "data-srcset", "data-src", "data-lazy-src", "data-original", "src"]
            for name in attributes {
                guard let raw = attribute(name, in: tag) else { continue }
                let candidate = name.hasSuffix("srcset") ? bestCandidate(srcset: raw) : raw
                if let candidate, let url = resolve(candidate, base: base) { return url }
            }
        }
        return nil
    }

    static func attribute(_ name: String, in tag: Substring) -> String? {
        var search = tag.startIndex..<tag.endIndex
        while let found = tag.range(of: name, options: .caseInsensitive, range: search) {
            search = found.upperBound..<tag.endIndex
            guard found.lowerBound > tag.startIndex, tag[tag.index(before: found.lowerBound)].isWhitespace else { continue }
            let rest = tag[found.upperBound...].drop(while: \.isWhitespace)
            guard rest.first == "=" else { continue }
            let value = rest.dropFirst().drop(while: \.isWhitespace)
            guard let quote = value.first else { return nil }
            if quote == "\"" || quote == "'" {
                let inner = value.dropFirst()
                guard let end = inner.firstIndex(of: quote) else { return nil }
                return String(inner[..<end])
            }
            return String(value.prefix { !$0.isWhitespace && $0 != ">" })
        }
        return nil
    }

    /// 1×1 and other invisible images declared as such.
    static func isTrackingPixel(_ tag: Substring) -> Bool {
        ["width", "height"].contains { name in
            attribute(name, in: tag).flatMap { Int($0.prefix(while: \.isNumber)) }.map { $0 <= 2 } ?? false
        }
    }

    /// The `srcset` candidate closest to a card: the smallest inside `idealWidths`, else the smallest
    /// larger one, else the largest. Commas inside URLs are not separators (as in the HTML spec).
    static func bestCandidate(srcset raw: String) -> String? {
        var candidates: [(url: String, width: Double)] = []
        var rest = HTMLText.collapseWhitespace(raw)[...]
        while true {
            rest = rest.drop { $0 == "," || $0.isWhitespace }
            guard !rest.isEmpty else { break }
            var url = rest.prefix { !$0.isWhitespace }
            rest = rest[url.endIndex...]
            var descriptor: Substring = ""
            if url.last == "," {
                while url.last == "," { url = url.dropLast() }
            } else {
                descriptor = rest.prefix { $0 != "," }
                rest = rest[descriptor.endIndex...]
            }
            let words = descriptor.split(separator: " ")
            var width = 0.0
            if let value = words.first(where: { $0.hasSuffix("w") }) {
                width = Double(value.dropLast()) ?? 0
            } else if let density = words.first(where: { $0.hasSuffix("x") }) {
                // A density says nothing about pixels: treated as multiples of a small card.
                width = (Double(density.dropLast()) ?? 1) * 400
            }
            if !url.isEmpty { candidates.append((String(url), width)) }
        }
        let sorted = candidates.sorted { $0.width < $1.width }
        return (sorted.first { idealWidths.contains(Int($0.width)) } ?? sorted.first { Int($0.width) > idealWidths.upperBound }
            ?? sorted.last)?.url
    }

    // MARK: URLs

    /// A clean absolute https URL: entities decoded, protocol-relative and relative forms resolved,
    /// unsafe characters encoded. nil for anything that is not a real photo.
    public static func resolve(_ raw: String, base: URL?) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing("&amp;", with: "&").replacing("&#038;", with: "&").replacing("&#38;", with: "&").replacing("\\/", with: "/")
        guard !text.isEmpty, !text.lowercased().hasPrefix("data:"), !text.lowercased().hasPrefix("blob:") else { return nil }
        // Template text left in the page ("linkul pozei") is not an address.
        guard text.contains("/") || text.contains(".") else { return nil }
        if text.hasPrefix("//") { text = "https:" + text }
        // Plain http images are refused by App Transport Security; every outlet serves https.
        if text.lowercased().hasPrefix("http://") { text = "https://" + text.dropFirst(7) }
        let encoded = encodeUnsafe(text)
        guard let url = URL(string: encoded, relativeTo: base)?.absoluteURL, url.scheme == "https",
              let host = url.host(), host.contains("."), url.path().count > 1 || url.query() != nil else { return nil }
        guard !PromoImageFilter.isPromo(url), !isPlaceholder(url) else { return nil }
        return url
    }

    private static let safe: Set<Unicode.Scalar> = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#@!$&'()*+,;=%".unicodeScalars)

    /// Percent-encodes spaces, diacritics and other characters a URL may not contain; escapes already
    /// present stay as they are (a stray `%` is encoded).
    static func encodeUnsafe(_ text: String) -> String {
        var result = ""
        let scalars = Array(text.unicodeScalars)
        for (index, scalar) in scalars.enumerated() {
            let isEscape = scalar == "%" && index + 2 < scalars.count
                && scalars[index + 1].properties.isASCIIHexDigit && scalars[index + 2].properties.isASCIIHexDigit
            if scalar == "%" ? isEscape : safe.contains(scalar) {
                result.unicodeScalars.append(scalar)
            } else {
                for byte in String(scalar).utf8 { result += "%" + String(format: "%02X", byte) }
            }
        }
        return result
    }

    static func isPlaceholder(_ url: URL) -> Bool {
        let path = url.path().lowercased()
        let file = path.split(separator: "/").last.map(String.init) ?? ""
        if path.hasSuffix(".svg") { return true }
        let stem = file.split(separator: ".").first.map(String.init) ?? file
        return ["1x1", "pixel", "blank", "transparent", "spacer", "default", "no-image", "noimage", "no-photo", "nophoto"].contains(stem)
            || path.contains("/pixel/") || path.contains("1x1.")
    }
}
