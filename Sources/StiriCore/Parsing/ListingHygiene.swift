import Foundation

/// Restricts a search / author / topic listing page to its main results.
///
/// Outlet result pages also print site-wide widgets ("Ultimele știri", "Cele mai citite",
/// "Recomandări"), mega-menus and footers full of article links. The span-based listing parser
/// would read those as results (audited 13 Dec 2026: Observator `/articole-despre/marko+pavlovici/`
/// has one real result, then a `latest-trending` sidebar of 7 unrelated stories whose anchors
/// print their time, "21:37", and a footer `appstores` block with the Google Play badge).
/// Everything in `<aside>`, `<nav>`, `<footer>`, `<script>`, `<style>` and any element whose
/// class or id names a sidebar widget is cut out before links are extracted.
public enum ListingRegion {
    /// Class / id fragments of non-result blocks (case-insensitive substring match).
    static let widgetMarkers = [
        "latest-trending", "widget-tabcontent", "widget-top", "ultimele-stiri", "ultimelestiri", "ultimele_stiri",
        "cele-mai-citite", "celemaicitite", "most-read", "mostread", "most_read", "top-stiri", "topstiri",
        "recomandari", "recomandate", "recommended", "sidebar", "side-bar", "trending", "aside-", "related",
        "site-header", "site-footer", "mega-menu", "menu-app-box", "appstores", "app-stores", "store-btn",
        "newsletter",
        // Știrile ProTV's "VEZI LIVE" strip at the top of every page.
        "live-text",
    ]
    /// The drawing Știrile ProTV puts on the card of a story with its own video.
    static let videoIcon = "class=\"video-icon\""
    /// Elements removed whole, whatever their class.
    static let removedElements = ["script", "style", "noscript", "aside", "nav", "iframe", "svg"]
    static let blockElements = ["div", "section", "ul", "ol", "aside", "nav", "footer", "header", "article"]

    /// The page with sidebar, navigation and footer blocks removed.
    public static func mainContent(_ html: String) -> String {
        var text = html.replacing(/<!--.*?-->/.dotMatchesNewlines(), with: "")
        for name in removedElements {
            // Știrile ProTV's play icon says which cards have a video.
            text = removeElements(named: name, in: text) { !$0.contains(videoIcon) }
        }
        // The page footer, not the short `<footer>` of a result card (its date / byline).
        text = removeElements(named: "footer", in: text, tag: { _ in true }, inner: { $0.count > 600 })
        for name in blockElements {
            text = removeElements(named: name, in: text) { tag in
                let lower = tag.lowercased()
                guard let attributes = Self.classAndID(lower) else { return false }
                return widgetMarkers.contains(where: attributes.contains)
            }
        }
        return text
    }

    /// `class` and `id` values of an opening tag, joined (lowercased input).
    static func classAndID(_ tag: String) -> String? {
        var values: [String] = []
        for match in tag.matches(of: /\b(?:class|id)\s*=\s*["']([^"']*)["']/) { values.append(String(match.output.1)) }
        return values.isEmpty ? nil : values.joined(separator: " ")
    }

    /// Removes every `<name …>…</name>` whose opening tag satisfies `predicate`, balancing nested
    /// elements of the same name.
    ///
    /// An element that never closes loses only its opening tag. Știrile ProTV's December 2026 page
    /// opens two `<nav>` and closes one; cutting to the end of the page there threw away every
    /// result of every search, author page and topic.
    static func removeElements(named name: String, in html: String, tag predicate: (Substring) -> Bool,
                               inner innerPredicate: ((Substring) -> Bool)? = nil) -> String {
        guard let open = try? Regex("<\(name)\\b[^>]*>").ignoresCase(),
              let token = try? Regex("<(/?)\(name)\\b[^>]*>").ignoresCase() else { return html }
        var result = ""
        result.reserveCapacity(html.utf8.count)
        var cursor = html.startIndex
        while cursor < html.endIndex, let match = html[cursor...].firstMatch(of: open) {
            let tag = html[match.range]
            result += html[cursor..<match.range.lowerBound]
            guard predicate(tag) else {
                result += tag
                cursor = match.range.upperBound
                continue
            }
            if tag.hasSuffix("/>") {
                cursor = match.range.upperBound
                continue
            }
            // Walk to the matching close tag.
            var depth = 1
            var scan = match.range.upperBound
            var innerEnd = html.endIndex
            var end = html.endIndex
            while depth > 0, scan < html.endIndex, let next = html[scan...].firstMatch(of: token) {
                let closing = !(next.output[1].substring?.isEmpty ?? true)
                depth += closing ? -1 : 1
                scan = next.range.upperBound
                if depth == 0 {
                    innerEnd = next.range.lowerBound
                    end = next.range.upperBound
                }
            }
            guard depth == 0 else {
                cursor = match.range.upperBound
                continue
            }
            if let innerPredicate, !innerPredicate(html[match.range.upperBound..<innerEnd]) {
                result += tag
                cursor = match.range.upperBound
                continue
            }
            cursor = end
        }
        if cursor < html.endIndex { result += html[cursor...] }
        return result
    }
}

/// Cleans headlines read from listing anchors.
public enum ListingTitle {
    /// Words after which a clock belongs to the headline ("Meciul începe la 21:30").
    private static let timeIntroducers: Set<String> = ["la", "ora", "orele", "de", "pana", "până", "si", "și", "intre", "între", "din", "spre"]

    /// Strips clock stamps that widgets glue onto anchor text: "21:55 4 persoane, …" (leading)
    /// and "… facturile românilor 21:37" (trailing), with any separator next to them.
    public static func clean(_ raw: String) -> String {
        var title = HTMLText.collapseWhitespace(raw)
        // Leading clocks, possibly several ("21:55 · 21:55 Titlu").
        while let match = title.firstMatch(of: /^\d{1,2}:\d{2}(?::\d{2})?\s*[·|•\-–—]?\s+/) {
            let rest = String(title[match.range.upperBound...])
            guard rest.count >= 10 else { break }
            title = rest
        }
        // Trailing clock unless the headline itself names the time ("la 21:30").
        while let match = title.firstMatch(of: /\s*[·|•\-–—]?\s+(\d{1,2}):(\d{2})(?::\d{2})?$/) {
            let head = String(title[..<match.range.lowerBound])
            let previous = head.split(whereSeparator: { $0.isWhitespace }).last.map { $0.lowercased() } ?? ""
            guard let hour = Int(match.output.1), hour < 24, !timeIntroducers.contains(previous), head.count >= 10 else { break }
            title = head
        }
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Rejects app-store badges, logos, avatars, icons, sprites and placeholders as thumbnails.
public enum PromoImageFilter {
    static let fragments = [
        "google-play", "googleplay", "google_play", "play-store", "playstore", "play_store", "app-store", "app_store",
        "appstore", "apple-store", "applestore", "get-it-on", "getiton", "get_it_on", "appgallery", "app-gallery",
        "badge", "sprite", "favicon", "store-btn", "download-app", "descarca-aplicatia",
    ] + outletCards
    /// What an outlet shares for a story without a picture of its own: Știrile ProTV's card, and
    /// HotNews's, a file named only after its size or after the site; Digi24's stands behind its gateway.
    static let outletCards = ["placeholder", "stirileprotv-og", "/1200x630.", "/hotnews.jpg", "/bin/images/digi24"]
    static let tokens: Set<String> = ["logo", "logos", "avatar", "avatars", "icon", "icons", "ico", "huawei", "spacer"]
    /// A file named only after a store ("…/google.png", "…/apple.svg").
    static let storeStems: Set<String> = ["google", "apple", "huawei", "android", "ios"]

    public static func isPromo(_ value: String) -> Bool {
        let lower = value.lowercased()
        if lower.hasPrefix("data:") { return true }
        let path = URL(string: value).map { $0.path().lowercased() } ?? lower
        if fragments.contains(where: path.contains) { return true }
        let words = path.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if words.contains(where: tokens.contains) { return true }
        let file = path.split(separator: "/").last.map(String.init) ?? ""
        let stem = file.split(separator: ".").first.map(String.init) ?? file
        return storeStems.contains(stem)
    }

    public static func isPromo(_ url: URL) -> Bool { isPromo(url.absoluteString) || isOutletCard(url) }

    /// The picture an outlet shares for every story that has none.
    public static func isOutletCard(_ url: URL) -> Bool {
        let path = ImageIdentity.original(url).path().lowercased()
        return outletCards.contains(where: path.contains)
    }

    /// An `<img>` tag announcing a store or app download in its alt / title / class.
    public static func isPromoTag(_ tag: Substring) -> Bool {
        let lower = tag.lowercased()
        let markers = ["google play", "app store", "app gallery", "appgallery", "descarcă aplicația", "descarca aplicatia",
                       "get it on", "store-btn", "class=\"logo", "class=\"icon", "class=\"avatar"]
        return markers.contains(where: lower.contains)
    }
}
