import Foundation

/// WordPress REST routes of a site detected as WordPress (custom sources such as G4Media,
/// Economedia or SpotMedia; verified December 2026 that their feeds carry the WordPress
/// generator or `wp-content` media). The same routes HotNews uses, built from the homepage:
/// keyword search, author lookup and the date window (`after` / `before`).
public struct WordPressSite: Sendable, Equatable {
    public var base: URL

    public init(_ homepage: URL) {
        var components = URLComponents(url: homepage, resolvingAgainstBaseURL: false) ?? URLComponents()
        components.path = ""
        components.query = nil
        components.fragment = nil
        base = components.url ?? homepage
    }

    /// Light post fields plus the embedded author and featured image (`_embed`).
    static let embed = "_embed=author,wp:featuredmedia"
    static let fields = "_fields=id,date,date_gmt,modified_gmt,link,title,excerpt,author,featured_media,jetpack_featured_media_url,parsely,_links,_embedded"

    private func posts(_ query: String) -> URL? {
        URL(string: base.absoluteString + "/wp-json/wp/v2/posts?" + query + "&" + Self.fields + "&" + Self.embed)
    }

    /// Newest posts (Latest wire, feed fallback).
    public func latestURL(perPage: Int = 30) -> URL? {
        posts("per_page=\(perPage)&orderby=date&order=desc")
    }

    /// Keyword search, 100 posts per page (the WordPress maximum).
    public func searchURL(query: String, page: Int, perPage: Int = 100) -> URL? {
        posts("search=\(ArchiveSearchProvider.encode(query))&per_page=\(perPage)&page=\(max(1, page))&orderby=relevance")
    }

    /// Authors whose name matches (public `/wp/v2/users`; some sites block it, then search
    /// results stamped with the author are used instead).
    public func usersURL(name: String) -> URL? {
        URL(string: base.absoluteString + "/wp-json/wp/v2/users?search=\(ArchiveSearchProvider.encode(name))&per_page=20&_fields=id,name,slug")
    }

    public func postsURL(authorID: Int, page: Int, perPage: Int = 100) -> URL? {
        posts("author=\(authorID)&per_page=\(perPage)&page=\(max(1, page))&orderby=date&order=desc")
    }

    /// Posts of one Bucharest day (site-local time window, padded by 3 h like HotNews).
    public func dayURL(_ day: CalendarDay, page: Int, perPage: Int = 100) -> URL? {
        let after = DateArchiveProvider.localStamp(day.start.addingTimeInterval(-3 * 3600))
        let before = DateArchiveProvider.localStamp(day.nextStart.addingTimeInterval(3 * 3600))
        return posts("after=\(after)&before=\(before)&per_page=\(perPage)&page=\(max(1, page))&orderby=date&order=desc")
    }

    /// Cheap detection probe.
    public var probeURL: URL? {
        URL(string: base.absoluteString + "/wp-json/wp/v2/posts?per_page=1&_fields=id,link")
    }

    /// The id of the author in a `/wp/v2/users` answer whose name matches `name`.
    public static func authorID(in data: Data, name: String) -> Int? {
        guard let users = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        for user in users {
            guard let display = user["name"] as? String, AuthorFilter.matches(display, name: name) else { continue }
            if let id = user["id"] as? Int { return id }
            if let id = (user["id"] as? NSNumber)?.intValue { return id }
        }
        return nil
    }
}
