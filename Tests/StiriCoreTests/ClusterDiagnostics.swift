import Foundation
import Testing
@testable import StiriCore

/// Prints the top of the live ranking; run with `swift test --filter diagnostics` to tune weights.
@Suite("Diagnostics")
struct ClusterDiagnostics {
    @Test func diagnostics() throws {
        guard ProcessInfo.processInfo.environment["STIRI_DIAG"] != nil else { return }
        let articles = try NewsSource.allCases.flatMap(Fixture.articles)
        let ranked = RankingEngine().rank(articles: articles, homepageSlugs: try Fixture.homepageSlugs(), now: Fixture.captureDate)
        for story in ranked.prefix(40) {
            let b = story.breakdown
            print(String(repeating: "-", count: 60))
            print("\(story.score.formatted(.number.precision(.fractionLength(2)))) [c \(b.convergence.formatted(.number.precision(.fractionLength(1)))) p \(b.prominence.formatted(.number.precision(.fractionLength(1)))) r \(b.recency.formatted(.number.precision(.fractionLength(1))))] \(story.lead.source.wordmark): \(story.lead.title)")
            for related in story.related {
                print("      + \(related.source.wordmark): \(related.title)")
            }
        }
        print("clusters: \(ranked.count), multi-source: \(ranked.count { $0.sourceCount > 1 })")
    }
}

@Suite("Extraction diagnostics")
struct ExtractionDiagnostics {
    @Test func dumpExtraction() throws {
        guard ProcessInfo.processInfo.environment["STIRI_DIAG"] != nil else { return }
        for testCase in ArticleExtractionTests.cases {
            let url = try #require(URL(string: testCase.url))
            let article = ArticleExtractor.extract(html: try Fixture.string(testCase.file), url: url)
            print("==== \(testCase.file) [\(article.method)] \(article.title) | \(article.author ?? "-") | \(article.readingMinutes) min | gallery \(article.gallery.count)")
            for block in article.blocks { print("  ", block) }
        }
    }
}
