import Foundation

/// The kinds of pages of stirileprotv.ro. Each has a pause of its own (`SiteGate`), so an archive
/// search the site holds back never stops the news, the month files or a story the person opens.
public enum ProTVEndpointClass: String, Sendable, CaseIterable {
    /// RSS, the homepage and the first page of "Ultimele știri".
    case feedAndHomepage
    /// The files that list addresses (months, topics, authors), and robots.txt.
    case sitemaps
    /// One story, or one clip.
    case articleReader
    /// Author, topic, section and search pages, and the further pages of any list.
    case htmlSearchAndArchive

    /// nil for every other site, protv.md included, and for what a page brings along (pictures,
    /// styles): the site's network answers those from its own copies.
    public static func classify(_ url: URL) -> ProTVEndpointClass? {
        guard ProTVEcosystemRegistry.isAllowed(host: url.host()) else { return nil }
        if isFeedHost(url) { return .feedAndHomepage }
        let path = url.path().lowercased()
        let name = path.split(separator: "/").last ?? "", ending = name.contains(".") ? name.split(separator: ".").last.map(String.init) ?? "" : ""
        if carriedPaths.contains(where: path.hasPrefix) || carriedFiles.contains(ending) { return nil }
        if ending == "xml" || name.hasSuffix(".xml.gz") || path == "/robots.txt" { return .sitemaps }
        if ending == "html" || path.hasPrefix("/video/play/") { return .articleReader }
        // "?page=1" is how an archive asks for it: refused, it holds back the archive, not the news.
        if url.query()?.contains("page=") != true, firstPages.contains(path) { return .feedAndHomepage }
        return .htmlSearchAndArchive
    }

    /// rss.stirileprotv.ro has a limit apart from the rest: it still answered while every page of
    /// stirileprotv.ro was refused (checked live, 29 Dec 2026).
    static func isFeedHost(_ url: URL) -> Bool { url.host()?.lowercased() == "rss.stirileprotv.ro" }

    /// A page that counts against the limit of the site itself (`ProTVRequestPacer`).
    static func isCounted(_ url: URL) -> Bool { !isFeedHost(url) && classify(url) != nil }

    private static let firstPages: Set<String> = ["", "/", "/ultimele-stiri", "/ultimele-stiri/", "/rss", "/rss/"]
    private static let carriedPaths = ["/img/", "/build/", "/cdn-cgi/", "/assets/", "/static/", "/fonts/"]
    private static let carriedFiles: Set<String> = ["jpg", "jpeg", "png", "webp", "avif", "gif", "svg", "ico", "css", "js", "json", "woff", "woff2", "mp4", "m3u8", "ts"]

    /// N of `?page=N`, 1 without it.
    static func page(of url: URL) -> Int {
        for item in (url.query() ?? "").split(separator: "&") where item.hasPrefix("page=") { return Int(item.dropFirst(5)) ?? 1 }
        return 1
    }
}
