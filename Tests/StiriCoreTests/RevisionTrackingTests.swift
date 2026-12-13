import Foundation
import Testing
@testable import StiriCore

@Suite("Headline revisions (ACTUALIZAT)")
struct RevisionTrackingTests {
    private static let url = URL(string: "https://www.digi24.ro/stiri/actualitate/incendiu-in-centrul-capitalei-3012345")!

    private func makeStore() throws -> (ArticleStore, URL) {
        let url = URL.temporaryDirectory.appending(path: "stiri-revisions-\(UUID().uuidString)/db.sqlite")
        return (try ArticleStore(fileURL: url), url)
    }

    private func version(_ title: String, summary: String = "Pompierii intervin în centrul Capitalei.") -> Article {
        Article(id: URLCanonicalizer.canonical(Self.url), source: .digi24, title: title, summary: summary, url: Self.url,
                imageURL: nil, publishedAt: Date(timeIntervalSince1970: 1_797_000_000), category: .actualitate,
                rawCategory: nil, isNoise: false)
    }

    private let t1 = Date(timeIntervalSince1970: 1_797_000_600)
    private let t2 = Date(timeIntervalSince1970: 1_797_001_800)
    private let t3 = Date(timeIntervalSince1970: 1_797_003_000)

    @Test("A real headline change on the same URL is detected and persisted in SQLite")
    func detectsHeadlineChange() async throws {
        let (store, url) = try makeStore()
        let first = await store.trackRevisions([version("Incendiu în centrul Capitalei")], now: t1)
        #expect(first.first?.contentUpdatedAt == nil)
        #expect(first.first?.previousTitle == nil)

        let second = await store.trackRevisions([version("UPDATE Incendiu în centrul Capitalei: 3 persoane rănite")], now: t2)
        #expect(second.first?.previousTitle == "Incendiu în centrul Capitalei")
        #expect(second.first?.contentUpdatedAt == t2)
        #expect(second.first?.isUpdated == true)

        // Persisted: a fresh store instance (relaunch) still sees the revision on every read path.
        let reopened = try ArticleStore(fileURL: url)
        let updated = version("UPDATE Incendiu în centrul Capitalei: 3 persoane rănite")
        await reopened.upsert([updated])
        let cached = await reopened.cachedArticles(now: Date(timeIntervalSince1970: 1_797_003_600))
        #expect(cached.first?.previousTitle == "Incendiu în centrul Capitalei")
        #expect(cached.first?.contentUpdatedAt == t2)
        #expect(await reopened.article(id: updated.id)?.previousTitle == "Incendiu în centrul Capitalei")
        await reopened.save(updated)
        #expect(await reopened.savedEntries().first?.article.contentUpdatedAt == t2)
    }

    @Test("Changed numbers count as an update")
    func numbers() {
        #expect(RevisionDetector.isMeaningfulTitleChange(from: "Bilanț: 3 morți în accidentul de pe A1", to: "Bilanț: 5 morți în accidentul de pe A1"))
        #expect(RevisionDetector.isMeaningfulTitleChange(from: "Accident pe A1", to: "BREAKING Accident pe A1"))
    }

    @Test("Whitespace, entities, quotes, punctuation and casing never flag an update")
    func ignoresNoise() async throws {
        let (store, _) = try makeStore()
        await store.trackRevisions([version("Guvernul a aprobat „bugetul” pe 2027, spune Bolojan")], now: t1)
        let noisy = [
            "  Guvernul  a aprobat „bugetul” pe 2027, spune Bolojan ",
            "Guvernul a aprobat &quot;bugetul&quot; pe 2027, spune Bolojan",
            "Guvernul a aprobat \"bugetul\" pe 2027 - spune Bolojan",
            "Guvernul a aprobat “bugetul” pe 2027, spune Bolojan.",
            "GUVERNUL A APROBAT „BUGETUL” PE 2027, SPUNE BOLOJAN",
            "Guvernul a aprobat &#8222;bugetul&#8221; pe 2027, spune Bolojan",
            "Guvernul a aprobat «bugetul» pe 2027; spune Bolojan!",
        ]
        for (offset, title) in noisy.enumerated() {
            let tracked = await store.trackRevisions([version(title)], now: t2.addingTimeInterval(Double(offset)))
            #expect(tracked.first?.contentUpdatedAt == nil, "\(title)")
            #expect(tracked.first?.previousTitle == nil, "\(title)")
        }
        // Diacritics added or legacy cedilla forms are not edits either.
        #expect(!RevisionDetector.isMeaningfulTitleChange(from: "Ședința de guvern s-a amânat", to: "Sedinta de guvern s-a amanat"))
        #expect(!RevisionDetector.isMeaningfulTitleChange(from: "Ședința de guvern", to: "Şedinţa de guvern"))
        #expect(!RevisionDetector.isMeaningfulTitleChange(from: "Ședința de guvern", to: "Ședința de&nbsp;guvern"))
    }

    @Test("Summaries: truncation and small tweaks are ignored, a substantial rewrite is recorded")
    func summaries() async throws {
        let base = "Pompierii intervin în centrul Capitalei, unde un bloc a luat foc în această după-amiază."
        #expect(!RevisionDetector.isMeaningfulSummaryChange(from: base, to: "Pompierii intervin în centrul Capitalei, unde un bloc a luat foc…"))
        #expect(!RevisionDetector.isMeaningfulSummaryChange(from: base, to: base.replacing("această", with: "aceasta")))
        #expect(!RevisionDetector.isMeaningfulSummaryChange(from: "", to: base))

        let (store, _) = try makeStore()
        await store.trackRevisions([version("Incendiu în centrul Capitalei", summary: base)], now: t1)
        let rewritten = "Trei persoane au fost rănite și zeci de locatari evacuați după ce flăcările s-au extins la acoperiș."
        let tracked = await store.trackRevisions([version("Incendiu în centrul Capitalei", summary: rewritten)], now: t2)
        #expect(tracked.first?.previousTitle == nil)
        #expect(tracked.first?.previousSummary == base)
        #expect(tracked.first?.contentUpdatedAt == t2)
    }

    @Test("Multiple sequential updates keep the most recent prior headline and refresh the time")
    func sequentialUpdates() async throws {
        let (store, _) = try makeStore()
        await store.trackRevisions([version("Incendiu în centrul Capitalei")], now: t1)
        await store.trackRevisions([version("Incendiu în centrul Capitalei: un bloc evacuat")], now: t2)
        let third = await store.trackRevisions([version("Incendiu în centrul Capitalei: trei răniți, bloc evacuat")], now: t3)
        #expect(third.first?.previousTitle == "Incendiu în centrul Capitalei: un bloc evacuat")
        #expect(third.first?.contentUpdatedAt == t3)

        // Seeing the same version again (or a noise variant of it) changes nothing.
        let again = await store.trackRevisions([version("Incendiu în centrul Capitalei:  trei răniți, bloc evacuat.")], now: t3.addingTimeInterval(600))
        #expect(again.first?.previousTitle == "Incendiu în centrul Capitalei: un bloc evacuat")
        #expect(again.first?.contentUpdatedAt == t3)

        // An outlet alternating between two known wordings (RSS vs listing page) is not a new
        // update, and a "previous" headline identical to the current one is never shown.
        let flip = await store.trackRevisions([version("Incendiu în centrul Capitalei: un bloc evacuat")], now: t3.addingTimeInterval(1200))
        #expect(flip.first?.previousTitle == nil)
        #expect(flip.first?.contentUpdatedAt == nil)
    }

    @Test("Articles cached before revision tracking still decode")
    func backwardCompatibleDecoding() throws {
        let original = version("Incendiu în centrul Capitalei")
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        json.removeValue(forKey: "previousTitle")
        json.removeValue(forKey: "previousSummary")
        json.removeValue(forKey: "contentUpdatedAt")
        json.removeValue(forKey: "author")
        let legacy = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(Article.self, from: legacy)
        #expect(decoded.title == original.title)
        #expect(decoded.previousTitle == nil)
        #expect(decoded.contentUpdatedAt == nil)
        #expect(!decoded.isUpdated)

        var revised = original
        revised.previousTitle = "Vechi"
        revised.contentUpdatedAt = t2
        let roundTrip = try JSONDecoder().decode(Article.self, from: JSONEncoder().encode(revised))
        #expect(roundTrip.previousTitle == "Vechi")
        #expect(roundTrip.contentUpdatedAt == t2)
    }

    @Test("Schema v1 databases migrate to v2 without losing feeds, saved items, reads or alerts")
    func migrationFromV1() async throws {
        let url = URL.temporaryDirectory.appending(path: "stiri-rev-migrate-\(UUID().uuidString)/db.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let article = version("Incendiu în centrul Capitalei")
        do {
            let v1 = try ArticleStore(fileURL: url)
            await v1.upsert([article])
            await v1.save(article)
            await v1.markRead(id: article.id)
            await v1.storeAlertSettings(AlertSettings(isEnabled: true))
            _ = await v1.claimUnsentAlerts(["alert-1"])
        }
        do {
            // Roll the file back to a v1 database as shipped before revision tracking.
            let raw = try SQLiteDatabase(path: url.path(percentEncoded: false))
            try raw.execute("DROP TABLE revisions")
            try raw.execute("PRAGMA user_version = 1")
        }
        let store = try ArticleStore(fileURL: url)
        #expect(await store.userVersion() == ArticleStore.schemaVersion)
        #expect(await store.cachedArticles(now: Date(timeIntervalSince1970: 1_797_003_600)).map(\.id) == [article.id])
        #expect(await store.savedEntries().map(\.id) == [article.id])
        #expect(await store.readIDs() == [article.id])
        #expect(await store.alertSettings().isEnabled)
        #expect(await store.sentAlertIDs(among: ["alert-1"]) == ["alert-1"])
        await store.trackRevisions([article], now: t1)
        let tracked = await store.trackRevisions([version("UPDATE Incendiu în centrul Capitalei")], now: t2)
        #expect(tracked.first?.contentUpdatedAt == t2)
    }

    @Test("Revision metadata is pruned with the feed cache but kept for saved stories")
    func pruning() async throws {
        let (store, _) = try makeStore()
        let oldURL = URL(string: "https://www.digi24.ro/stiri/actualitate/stire-veche-1")!
        let savedURL = URL(string: "https://www.digi24.ro/stiri/actualitate/stire-salvata-2")!
        func make(_ url: URL, _ title: String) -> Article {
            Article(id: URLCanonicalizer.canonical(url), source: .digi24, title: title, summary: "", url: url, imageURL: nil,
                    publishedAt: Date(timeIntervalSince1970: 1_797_000_000), category: .actualitate, rawCategory: nil, isNoise: false)
        }
        await store.trackRevisions([make(oldURL, "Titlu vechi"), make(savedURL, "Titlu salvat")], now: t1)
        await store.trackRevisions([make(oldURL, "Titlu vechi schimbat"), make(savedURL, "Titlu salvat schimbat")], now: t2)
        await store.save(make(savedURL, "Titlu salvat schimbat"))
        await store.prune(now: Date(timeIntervalSince1970: 1_797_000_000 + ArticleStore.retention + 3600))
        let after = await store.applyingRevisions([make(oldURL, "Titlu vechi schimbat"), make(savedURL, "Titlu salvat schimbat")])
        #expect(after[0].contentUpdatedAt == nil)
        #expect(after[1].previousTitle == "Titlu salvat")
    }
}
