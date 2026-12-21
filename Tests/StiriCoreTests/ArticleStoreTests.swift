import Foundation
import Testing
@testable import StiriCore

@Suite("Local storage")
struct ArticleStoreTests {
    private func makeStore() throws -> ArticleStore {
        let url = URL.temporaryDirectory.appending(path: "stiri-test-\(UUID().uuidString)/db.sqlite")
        return try ArticleStore(fileURL: url)
    }

    @Test("Feed cache round-trips and prunes items older than 7 days")
    func cacheAndPrune() async throws {
        let store = try makeStore()
        let fresh = Fixture.article("Știre nouă", source: .digi24, hoursAgo: 1)
        let old = Fixture.article("Știre veche", source: .protv, hoursAgo: 24 * 8)
        await store.upsert([fresh, old])
        await store.prune(now: Fixture.captureDate)
        // Read at the fixtures' capture time so the test never expires with the calendar.
        let cached = await store.cachedArticles(now: Fixture.captureDate)
        #expect(cached.contains { $0.id == fresh.id })
        let all = await store.cachedArticles(now: Fixture.captureDate)
        #expect(!all.contains { $0.id == old.id })
    }

    @Test("Saved stories and history persist")
    func library() async throws {
        let store = try makeStore()
        let article = Fixture.article("De citit mai târziu", source: .observator)
        await store.save(article)
        await store.recordRead(article)
        #expect(await store.savedEntries().map(\.id) == [article.id])
        #expect(await store.historyEntries().count == 1)
        await store.unsave(id: article.id)
        #expect(await store.savedEntries().isEmpty)
    }

    @Test("HTTP validators and extracted articles persist")
    func validatorsAndExtracted() async throws {
        let store = try makeStore()
        await store.storeValidators([.digi24: HTTPValidators(etag: "\"abc\"", lastModified: nil)])
        #expect(await store.validators()[.digi24]?.etag == "\"abc\"")

        let extracted = ExtractedArticle(title: "T", blocks: [.paragraph("Hello")], method: .sourceRules)
        await store.storeExtracted(extracted, id: "x")
        #expect(await store.extracted(id: "x") == extracted)
    }
}
