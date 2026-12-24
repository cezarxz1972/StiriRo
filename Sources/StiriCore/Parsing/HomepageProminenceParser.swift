import Foundation

/// Extracts the ordered list of article links from an outlet's homepage.
///
/// Link order in the HTML mirrors editorial placement (hero first), so instead of
/// relying on fragile CSS class names we take the first occurrence of each article
/// URL. Matching against feed items happens by slug.
public enum HomepageProminenceParser {
    /// Returns slugs ordered by first appearance (index 0 = lead story).
    public static func orderedSlugs(html: String, source: NewsSource, limit: Int = 40) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        // Custom sources: the feed's own order is kept (no outlet-specific link pattern).
        guard let pattern = articleLinkPattern(for: source) else { return [] }
        for match in html.matches(of: pattern) {
            let path = String(match.output.1)
            guard let url = URL(string: path, relativeTo: source.homepageURL) else { continue }
            let slug = URLCanonicalizer.slug(of: url)
            guard slug.count > 12, seen.insert(slug).inserted else { continue }
            ordered.append(slug)
            if ordered.count == limit { break }
        }
        return ordered
    }

    /// Regex whose first capture is an article URL (absolute or site-relative) for the outlet.
    /// - Parameter allSections: also sections kept off the news feed (Digi24's `/magazin/`), which
    ///   an author page or a search lists like any other story.
    static func articleLinkPattern(for source: NewsSource, allSections: Bool = false) -> Regex<(Substring, Substring)>? {
        switch source {
        case .digi24 where allSections:
            /href="((?:https:\/\/www\.digi24\.ro)?\/(?:stiri|magazin|fara-categorie|special|opinii)\/[^"#?]+-\d{6,})"/
        case .digi24:
            // Article URLs end in a numeric id: /stiri/actualitate/...-4077061
            /href="((?:https:\/\/www\.digi24\.ro)?\/stiri\/[^"#?]+-\d{6,})"/
        case .protv:
            /href="(https:\/\/stirileprotv\.ro\/[a-z0-9\-\/]+\/[a-z0-9\-]{12,}\.html)"/
        case .observator:
            /href="((?:https:\/\/observatornews\.ro)?\/[a-z\-]+\/[^"#?]+-\d{5,}\.html)"/
        case .agerpres:
            // https://agerpres.ro/<section>/2026/12/12/<slug>--1621851
            /href="(https:\/\/(?:www\.)?agerpres\.ro\/[a-z\-]+\/\d{4}\/\d{2}\/\d{2}\/[^"#?]+--\d{5,})"/
        case .kanald:
            /href="(https:\/\/www\.kanald\.ro\/[a-z0-9\-]{12,}-\d{7,})"/
        case .hotnews:
            /href="(https:\/\/hotnews\.ro\/[a-z0-9\-]{12,}-\d{6,})"/
        default:
            nil
        }
    }
}
