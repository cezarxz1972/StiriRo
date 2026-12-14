import Foundation
@testable import StiriCore

enum Fixture {
    static func data(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures") else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: name])
        }
        return try Data(contentsOf: url)
    }

    static func string(_ name: String) throws -> String {
        String(decoding: try data(name), as: UTF8.self)
    }

    static func articles(_ source: NewsSource) throws -> [Article] {
        let file = switch source {
        case .digi24: "feed_digi.xml"
        case .protv: "feed_protv.xml"
        case .observator: "feed_obs.xml"
        case .kanald: "feed_kanald.xml"
        case .hotnews: "feed_hotnews.xml"
        case .agerpres: "home_agerpres.html"
        default: "feed_digi.xml"
        }
        // Fixtures were captured on 12 Dec 2026 between 22:20 and 23:10 UTC.
        let items = switch source.feedKind {
        case .rss: try RSSParser.parse(try data(file))
        case .homepage: HomepageFeedParser.items(html: try string(file), source: source)
        }
        return FeedItemMapper.articles(from: items, source: source, now: phase2CaptureDate)
    }

    static func homepageFile(_ source: NewsSource) -> String {
        switch source {
        case .digi24: "home_digi.html"
        case .protv: "home_protv.html"
        case .observator: "home_obs.html"
        case .agerpres: "home_agerpres.html"
        case .kanald: "home_kanald.html"
        case .hotnews: "home_hotnews.html"
        default: "home_digi.html"
        }
    }

    static func homepageSlugs() throws -> [NewsSource: [String]] {
        var result: [NewsSource: [String]] = [:]
        for source in NewsSource.builtIn {
            result[source] = HomepageProminenceParser.orderedSlugs(html: try string(homepageFile(source)), source: source)
        }
        return result
    }

    static let captureDate = Date(timeIntervalSince1970: 1_797_114_000) // 2026-12-12T22:20:00Z
    /// Second capture (new sources, video pages): 2026-12-12T23:10:00Z.
    static let phase2CaptureDate = Date(timeIntervalSince1970: 1_797_117_000)

    static func article(
        _ title: String,
        source: NewsSource,
        summary: String = "",
        hoursAgo: Double = 1,
        slug: String? = nil,
        noise: Bool = false
    ) -> Article {
        let host = switch source {
        case .digi24: "https://www.digi24.ro/stiri/"
        case .protv: "https://stirileprotv.ro/stiri/"
        case .observator: "https://observatornews.ro/eveniment/"
        case .agerpres: "https://agerpres.ro/politica/2026/12/12/"
        case .kanald: "https://www.kanald.ro/"
        case .hotnews: "https://hotnews.ro/"
        default: source.homepageURL.absoluteString
        }
        let path = slug ?? RomanianText.normalize(title).split(separator: " ").joined(separator: "-")
        let url = URL(string: host + path) ?? URL(fileURLWithPath: "/")
        return Article(
            id: URLCanonicalizer.canonical(url),
            source: source,
            title: title,
            summary: summary,
            url: url,
            imageURL: URL(string: "https://example.com/\(path).jpg"),
            publishedAt: captureDate.addingTimeInterval(-hoursAgo * 3600),
            category: .actualitate,
            rawCategory: nil,
            isNoise: noise
        )
    }
}
