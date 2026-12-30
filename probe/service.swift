import Foundation
@testable import StiriCore
@MainActor func makeService(pages: PageCache, sitemaps: SitemapDiskCache, store: ArticleStore, recovery: ProTVRecovery, plain: HTTPClient) -> ArchiveSearchService {
    ArchiveSearchService(client: pages, sitemaps: sitemaps, store: store, recovery: recovery, news: NewsSearchService(), perSourceTimeout: .seconds(20))
}
