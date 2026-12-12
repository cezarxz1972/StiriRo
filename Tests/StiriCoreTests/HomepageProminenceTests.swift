import Foundation
import Testing
@testable import StiriCore

@Suite("Homepage prominence")
struct HomepageProminenceTests {
    @Test("Lead stories are detected on the original homepages and match feed items by slug", arguments: [NewsSource.digi24, .protv, .observator])
    func detectsLeads(source: NewsSource) throws {
        let slugs = try #require(Fixture.homepageSlugs()[source])
        #expect(slugs.count >= 15)
        let feedSlugs = Set(try Fixture.articles(source).map(\.slug))
        let matched = slugs.prefix(12).count { feedSlugs.contains($0) }
        #expect(matched >= 8, "most homepage leads should be in the feed")
    }

    @Test("Digi24 hero is the first article link on the page")
    func digiHero() throws {
        let slugs = try #require(Fixture.homepageSlugs()[.digi24])
        #expect(slugs.first?.contains("explozii-puternice-la-o-fabrica-de-armament-din-serbia") == true)
    }
}
