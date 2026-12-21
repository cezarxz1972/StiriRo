import Foundation
import Testing
@testable import StiriCore

@Suite("Clustering and ranking")
struct ClusteringTests {
    @Test("Same event from three outlets with different wording and diacritics clusters together")
    func clustersAcrossSources() throws {
        let articles = [
            Fixture.article("Explozii puternice la o fabrică de armament din Serbia. Mai multe persoane ar fi fost rănite", source: .digi24),
            Fixture.article("Imagini apocaliptice de la fabrica de muniții din Serbia. Exploziile au zguduit zona", source: .protv),
            Fixture.article("Momentul exploziilor devastatoare din Serbia. Mărturii din infern la fabrica de armament", source: .observator),
            Fixture.article("Guvernul a aprobat noile pensii speciale pentru magistrați", source: .digi24),
            Fixture.article("Simona Halep revine pe teren la turneul de la Dubai", source: .protv),
        ]
        let clusters = try clustersWithBackground(articles)
        let serbia = clusters.first { $0.contains { $0.title.contains("Serbia") } }
        #expect(serbia?.count == 3)
        #expect(Set(serbia?.map(\.source) ?? []).count == 3)
        #expect(clusters.count == 3)
    }

    @Test("Legacy cedilla (ş/ţ) and comma-below (ș/ț) spellings cluster")
    func cedillaVariants() throws {
        let articles = [
            Fixture.article("Preşedintele Nicuşor Dan a convocat şedinţa CSAT pentru mâine", source: .digi24),
            Fixture.article("Președintele Nicușor Dan convoacă ședința CSAT", source: .observator),
        ]
        #expect(try clustersWithBackground(articles).count == 1)
    }

    @Test("Articles more than 12 hours apart do not cluster")
    func timeWindow() {
        let articles = [
            Fixture.article("Cod galben de viscol în Moldova și Muntenia", source: .digi24, hoursAgo: 1),
            Fixture.article("Cod galben de viscol în Moldova și Muntenia", source: .protv, hoursAgo: 20),
        ]
        #expect(StoryClusterer().cluster(articles).count == 2)
    }

    @Test("Unrelated stories that share common words stay apart")
    func noFalsePositives() throws {
        let articles = [
            Fixture.article("Accident grav pe DN1: trei mașini implicate lângă Ploiești", source: .digi24),
            Fixture.article("Accident de muncă la o fabrică din Cluj, un muncitor rănit", source: .protv),
        ]
        #expect(try clustersWithBackground(articles).count == 2)
    }

    @Test("Duplicates by canonical URL and near-identical same-source titles are removed")
    func deduplication() {
        let a = Fixture.article("Bugetul pe 2027 a fost adoptat de Parlament", source: .digi24, slug: "buget-2027-1")
        let sameURL = Fixture.article("Bugetul pe 2027 a fost adoptat de Parlament", source: .digi24, hoursAgo: 0.5, slug: "buget-2027-1")
        let fuzzy = Fixture.article("Bugetul pe 2027 a fost adoptat de Parlament!", source: .digi24, hoursAgo: 2, slug: "buget-2027-2")
        let otherSource = Fixture.article("Bugetul pe 2027 a fost adoptat de Parlament", source: .protv)
        let result = StoryClusterer().deduplicate([a, sameURL, fuzzy, otherSource])
        #expect(result.count == 2)
        #expect(result.contains { $0.source == .protv })
    }

    @Test("Multi-source story outranks a fresher single-source story; noise sinks")
    func scoring() {
        let articles = [
            Fixture.article("Explozie la fabrica de armament din Serbia, zeci de răniți", source: .digi24, hoursAgo: 3),
            Fixture.article("Serbia: explozie la o fabrică de armament, zeci de răniți", source: .protv, hoursAgo: 3),
            Fixture.article("Un câine a salvat un copil dintr-o fântână în Vaslui", source: .observator, hoursAgo: 0.1),
            Fixture.article("Horoscop 13 decembrie 2026", source: .protv, hoursAgo: 0, noise: true),
        ]
        let ranked = RankingEngine().rank(articles: articles, homepageSlugs: [:], now: Fixture.captureDate)
        #expect(ranked.first?.sourceCount == 2)
        #expect(ranked.last?.isNoise == true)
        #expect((ranked.first?.breakdown.convergence ?? 0) > 0)
    }

    @Test("Homepage hero placement boosts a story")
    func prominence() {
        let lead = Fixture.article("Parlamentul a votat moțiunea de cenzură", source: .digi24, hoursAgo: 4, slug: "motiune-cenzura-1234567")
        let other = Fixture.article("Prețul cafelei crește din nou", source: .digi24, hoursAgo: 4, slug: "pret-cafea-7654321")
        let ranked = RankingEngine().rank(
            articles: [other, lead],
            homepageSlugs: [.digi24: ["motiune-cenzura-1234567"]],
            now: Fixture.captureDate
        )
        #expect(ranked.first?.lead.id == lead.id)
        #expect(ranked.first?.homepageRank == 0)
    }

    @Test("On the live captures, the Serbia explosion is covered by all three outlets and ranks near the top")
    func liveCaptures() throws {
        let articles = try [NewsSource.digi24, .protv, .observator].flatMap(Fixture.articles)
        let ranked = RankingEngine().rank(articles: articles, homepageSlugs: try Fixture.homepageSlugs(), now: Fixture.captureDate)
        let top = ranked.prefix(5)
        let serbia = try #require(ranked.first { story in
            story.sourceCount == 3 && story.allArticles.contains { RomanianText.normalize($0.title).contains("fabrica de armament din serbia") }
        })
        #expect(top.contains(serbia))
        // Clusters should not snowball into giant unrelated groups.
        #expect(ranked.allSatisfy { $0.allArticles.count <= 40 })
        #expect(ranked.prefix(10).allSatisfy { !$0.isNoise })
    }

    /// IDF needs a realistic corpus: cluster the synthetic articles alongside the live
    /// captures (shifted far into the past so they never join), then keep only synthetic clusters.
    private func clustersWithBackground(_ articles: [Article]) throws -> [[Article]] {
        let ids = Set(articles.map(\.id))
        let background = try NewsSource.builtIn.flatMap(Fixture.articles).map { article in
            Article(
                id: "bg-" + article.id, source: article.source, title: article.title, summary: article.summary,
                url: article.url, imageURL: article.imageURL, publishedAt: article.publishedAt.addingTimeInterval(-30 * 24 * 3600),
                category: article.category, rawCategory: article.rawCategory, isNoise: article.isNoise
            )
        }
        return StoryClusterer().cluster(articles + background)
            .map { $0.filter { ids.contains($0.id) } }
            .filter { !$0.isEmpty }
    }
}
