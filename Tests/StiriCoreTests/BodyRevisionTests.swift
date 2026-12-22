import Foundation
import Testing
@testable import StiriCore

@Suite("Body text diff (ACTUALIZAT)")
struct BodyRevisionTests {
    private static let url = URL(string: "https://www.digi24.ro/stiri/actualitate/bilant-accident-a1-3099999")!
    private let published = Date(timeIntervalSince1970: 1_797_000_000)
    private let t1 = Date(timeIntervalSince1970: 1_797_000_600)
    private let t2 = Date(timeIntervalSince1970: 1_797_003_000)

    private func makeStore() throws -> (ArticleStore, URL) {
        let url = URL.temporaryDirectory.appending(path: "stiri-body-\(UUID().uuidString)/db.sqlite")
        return (try ArticleStore(fileURL: url), url)
    }

    private func article(_ url: URL = Self.url, published: Date? = nil) -> Article {
        Article(id: URLCanonicalizer.canonical(url), source: .digi24, title: "Accident grav pe A1", summary: "Trafic blocat pe A1.",
                url: url, imageURL: nil, publishedAt: published ?? self.published, category: .actualitate, rawCategory: nil, isNoise: false)
    }

    private func extracted(_ paragraphs: [String]) -> ExtractedArticle {
        ExtractedArticle(title: "Accident grav pe A1", blocks: paragraphs.map(ArticleBlock.paragraph), method: .sourceRules)
    }

    private let v1 = [
        "Un accident grav a avut loc vineri pe autostrada A1, în apropiere de Pitești.",
        "Trei persoane au fost rănite și transportate la spital.",
        "Traficul este blocat pe sensul către București.",
    ]
    private let v2 = [
        "Un accident grav a avut loc vineri pe autostrada A1, în apropiere de Pitești.",
        "Cinci persoane au fost rănite, dintre care două în stare gravă, și transportate la spital.",
        "Traficul este blocat pe sensul către București.",
        "Polițiștii au deschis o anchetă pentru vătămare corporală din culpă.",
    ]

    // MARK: Engine

    @Test("Myers paragraph + word diff marks removed and added words and counts them")
    func wordAndParagraphDiff() {
        let result = TextDiffEngine.diff(oldParagraphs: v1, newParagraphs: v2)
        #expect(result.paragraphs.map(\.kind) == [.unchanged, .modified, .unchanged, .added])
        let modified = result.paragraphs[1]
        #expect(modified.oldText == v1[1])
        #expect(modified.newText == v2[1])
        let removed = modified.segments.filter { $0.operation == .removed }.map(\.text).joined()
        let added = modified.segments.filter { $0.operation == .added }.map(\.text).joined()
        #expect(removed.contains("Trei"))
        #expect(added.contains("Cinci"))
        #expect(added.contains("două în stare gravă"))
        #expect(result.stats.addedParagraphs == 1)
        #expect(result.stats.modifiedParagraphs == 1)
        #expect(result.stats.removedParagraphs == 0)
        #expect(result.summary.hasPrefix("+1 paragraf · 1 paragraf modificat · "))
        #expect(result.summary.hasSuffix("cuvinte modificate"))
    }

    @Test("Whitespace, punctuation, quotes and casing never count as edits; output is deterministic")
    func noiseAndDeterminism() {
        let noisy = ["  Un accident grav a avut loc vineri pe autostrada A1 în apropiere de Pitești ",
                     "Trei persoane au fost rănite și transportate la spital",
                     "TRAFICUL este blocat pe sensul către București!"]
        let result = TextDiffEngine.diff(oldParagraphs: v1, newParagraphs: noisy)
        #expect(!result.stats.hasChanges)
        #expect(result.summary == "Fără modificări în text")
        #expect(TextDiffEngine.diff(old: v1.joined(separator: "\n"), new: v2.joined(separator: "\n"))
            == TextDiffEngine.diff(old: v1.joined(separator: "\n"), new: v2.joined(separator: "\n")))
    }

    @Test("Removed and replaced paragraphs")
    func removedParagraphs() {
        let result = TextDiffEngine.diff(oldParagraphs: ["Alfa beta gama.", "Delta epsilon zeta.", "Eta theta iota."],
                                         newParagraphs: ["Alfa beta gama.", "Eta theta iota."])
        #expect(result.paragraphs.map(\.kind) == [.unchanged, .removed, .unchanged])
        #expect(result.stats.removedParagraphs == 1)
        #expect(result.stats.removedWords == 3)
        let replaced = TextDiffEngine.diff(oldParagraphs: ["Unu doi trei."], newParagraphs: ["Patru cinci șase."])
        #expect(replaced.paragraphs.map(\.kind) == [.removed, .added])
    }

    @Test("Word segments read back as the original texts")
    func segmentsRoundTrip() {
        let old = "Guvernul a aprobat ieri bugetul pe 2027, a anunțat premierul."
        let new = "Guvernul a aprobat azi noaptea bugetul pe 2027 și rectificarea, a anunțat premierul Ilie Bolojan."
        let segments = TextDiffEngine.wordDiff(old: old, new: new)
        let rebuiltNew = segments.filter { $0.operation != .removed }.map(\.text).joined()
        #expect(rebuiltNew == new)
        let rebuiltOld = segments.filter { $0.operation != .added }.map(\.text).joined()
        // Unchanged words carry the new punctuation; the old words themselves are all there.
        #expect(rebuiltOld.split(separator: " ").map { RevisionDetector.key(String($0)) }
            == old.split(separator: " ").map { RevisionDetector.key(String($0)) })
    }

    @Test("Edit script is minimal on classic inputs")
    func myersMinimal() {
        let a = Array("ABCABBA"), b = Array("CBABAC")
        let script = TextDiffEngine.editScript(a, b)
        let edits = script.filter { if case .equal = $0 { false } else { true } }.count
        #expect(edits == 5)
        let rebuilt = script.compactMap { edit -> Character? in
            switch edit {
            case .equal(_, let j), .insert(let j): b[j]
            case .delete: nil
            }
        }
        #expect(rebuilt == b)
        #expect(TextDiffEngine.editScript([Int](), [1, 2]) == [.insert(0), .insert(1)])
        #expect(TextDiffEngine.editScript([1, 2], [Int]()) == [.delete(0), .delete(1)])
    }

    @Test("Romanian counts")
    func counts() {
        #expect(RomanianCount.format(1, one: "paragraf", many: "paragrafe") == "1 paragraf")
        #expect(RomanianCount.format(2, one: "paragraf", many: "paragrafe") == "2 paragrafe")
        #expect(RomanianCount.format(14, one: "cuvânt", many: "cuvinte") == "14 cuvinte")
        #expect(RomanianCount.format(20, one: "cuvânt", many: "cuvinte") == "20 de cuvinte")
        #expect(RomanianCount.format(101, one: "cuvânt", many: "cuvinte") == "101 cuvinte")
    }

    @Test("Trivial re-extraction noise is not a body revision")
    func detector() {
        let a = v1.joined(separator: "\n")
        #expect(!BodyRevisionDetector.isMeaningfulChange(from: a, to: a.replacingOccurrences(of: ",", with: " ,")))
        #expect(!BodyRevisionDetector.isMeaningfulChange(from: a, to: a.replacingOccurrences(of: "Trei", with: "Trei  ")))
        #expect(BodyRevisionDetector.isMeaningfulChange(from: a, to: v2.joined(separator: "\n")))
    }

    // MARK: Store

    @Test("Re-extraction archives the prior body in previous_body_text and stamps the article")
    func storeCapturesPreviousBody() async throws {
        let (store, url) = try makeStore()
        let item = article()
        await store.upsert([item])
        await store.storeExtracted(extracted(v1), for: item, now: t1)
        #expect(await store.revisionSnapshot(id: item.id) == nil)
        #expect(await store.cachedArticles(now: t1).first?.isUpdated == false)

        await store.storeExtracted(extracted(v2), for: item, now: t2)
        let snapshot = try #require(await store.revisionSnapshot(id: item.id))
        #expect(snapshot.previousBody == v1.joined(separator: "\n"))
        #expect(snapshot.currentBody == v2.joined(separator: "\n"))
        #expect(snapshot.bodyUpdatedAt == t2)
        #expect(snapshot.updatedAt == t2)
        #expect(!snapshot.hasHeadlineChange)
        let diff = try #require(snapshot.bodyDiff())
        #expect(diff.stats.addedParagraphs == 1)

        // Persisted: a relaunch sees it on cards, saved entries and single lookups.
        let reopened = try ArticleStore(fileURL: url)
        #expect(await reopened.userVersion() >= 7)
        let cached = await reopened.cachedArticles(now: t2).first
        #expect(cached?.bodyUpdatedAt == t2)
        #expect(cached?.contentUpdatedAt == t2)
        #expect(cached?.hasBodyRevision == true)
        #expect(await reopened.article(id: item.id)?.isUpdated == true)
    }

    @Test("A whitespace-only re-extraction keeps the earlier snapshot untouched")
    func noiseDoesNotOverwrite() async throws {
        let (store, _) = try makeStore()
        let item = article()
        await store.storeExtracted(extracted(v1), for: item, now: t1)
        await store.storeExtracted(extracted(v1.map { $0 + " " }), for: item, now: t2)
        #expect(await store.revisionSnapshot(id: item.id) == nil)
        await store.storeExtracted(extracted(v2), for: item, now: t2)
        await store.storeExtracted(extracted(v2.map { "  " + $0 }), for: item, now: t2.addingTimeInterval(600))
        #expect(await store.revisionSnapshot(id: item.id)?.bodyUpdatedAt == t2)
    }

    @Test("Headline and body revisions combine; the latest time wins")
    func headlineAndBody() async throws {
        let (store, _) = try makeStore()
        let item = article()
        await store.trackRevisions([item], now: t1)
        let renamed = Article(id: item.id, source: .digi24, title: "Accident grav pe A1: cinci răniți", summary: item.summary,
                              url: item.url, imageURL: nil, publishedAt: published, category: .actualitate, rawCategory: nil, isNoise: false)
        await store.trackRevisions([renamed], now: t1.addingTimeInterval(60))
        await store.storeExtracted(extracted(v1), for: renamed, now: t1)
        await store.storeExtracted(extracted(v2), for: renamed, now: t2)
        let snapshot = try #require(await store.revisionSnapshot(id: item.id))
        #expect(snapshot.previousTitle == "Accident grav pe A1")
        #expect(snapshot.headlineDiff() != nil)
        #expect(snapshot.hasBodyChange)
        let applied = await store.applyingRevisions([renamed]).first
        #expect(applied?.previousTitle == "Accident grav pe A1")
        #expect(applied?.contentUpdatedAt == t2)
    }

    @Test("Periodic cleanup prunes unsaved body snapshots but never those of saved stories")
    func pruningProtectsSaved() async throws {
        let (store, _) = try makeStore()
        let savedURL = URL(string: "https://www.digi24.ro/stiri/actualitate/salvat-3000001")!
        let otherURL = URL(string: "https://www.digi24.ro/stiri/actualitate/nesalvat-3000002")!
        let now = Date(timeIntervalSince1970: 1_797_000_000 + 2 * 24 * 3600)
        let saved = article(savedURL, published: now.addingTimeInterval(-3600))
        let other = article(otherURL, published: now.addingTimeInterval(-3600))
        for item in [saved, other] {
            await store.storeExtracted(extracted(v1), for: item, now: t1)
            await store.storeExtracted(extracted(v2), for: item, now: t2)
        }
        await store.save(saved)
        #expect(await store.hasBodyRevision(id: saved.id))
        #expect(await store.hasBodyRevision(id: other.id))

        // Eight days after the edit: the unsaved snapshot goes, the saved one stays.
        let later = t2.addingTimeInterval(8 * 24 * 3600)
        await store.prune(now: later)
        #expect(await store.hasBodyRevision(id: saved.id))
        #expect(!(await store.hasBodyRevision(id: other.id)))
        #expect(await store.revisionSnapshot(id: saved.id)?.previousBody == v1.joined(separator: "\n"))

        // The storage cap strips unsaved snapshots first and never a saved one.
        await store.storeExtracted(extracted(v1), for: other, now: later)
        await store.storeExtracted(extracted(v2), for: other, now: later.addingTimeInterval(60))
        _ = await store.enforceStorageCap(maxBytes: 1, now: later)
        #expect(await store.hasBodyRevision(id: saved.id))
        #expect(!(await store.hasBodyRevision(id: other.id)))
    }

    @Test("Cache maintenance keeps saved snapshots")
    func maintenanceKeepsSaved() async throws {
        let (store, _) = try makeStore()
        let item = article()
        await store.storeExtracted(extracted(v1), for: item, now: t1)
        await store.storeExtracted(extracted(v2), for: item, now: t2)
        await store.save(item)
        let service = CacheMaintenanceService(store: store)
        await service.run(limit: .mb40, clearEverything: true, now: t2.addingTimeInterval(30 * 24 * 3600))
        #expect(await store.hasBodyRevision(id: item.id))
    }

    @Test("A better reading of the same page is not an edit by the newsroom")
    func olderExtractor() async throws {
        let store = try ArticleStore(fileURL: TestFolder.root.appending(path: "newsro-format-\(UUID().uuidString)/a.sqlite"))
        let article = Fixture.article("Guvernul a adoptat bugetul", source: .agerpres)
        let short = "Guvernul a adoptat bugetul pentru anul viitor în ședința de luni."
        let rest = "Ministrul Finanțelor a prezentat cifrele: deficit de 6 la sută, investiții record și o rezervă pentru situații neprevăzute."
        var old = ExtractedArticle(title: article.title, blocks: [.paragraph(short)], method: .sourceRules)
        old.formatVersion = ExtractedArticle.currentFormatVersion - 1
        await store.storeExtracted(old, for: article)
        let full = ExtractedArticle(title: article.title, blocks: [.paragraph(short), .paragraph(rest)], method: .sourceRules)
        await store.storeExtracted(full, for: article)
        #expect(await !store.hasBodyRevision(id: article.id))
        // From here on, a change in the text is one.
        await store.storeExtracted(ExtractedArticle(title: article.title, blocks: [.paragraph(short)], method: .sourceRules), for: article)
        #expect(await store.hasBodyRevision(id: article.id))
    }

    @Test("Stale cached bodies of recent or saved articles are re-checked; fresh or old ones are not")
    func refreshPolicy() {
        let now = Date(timeIntervalSince1970: 1_797_100_000)
        #expect(ArticleContentService.shouldRefresh(extractedAt: now.addingTimeInterval(-3600), publishedAt: now.addingTimeInterval(-7200), isSaved: false, now: now))
        #expect(!ArticleContentService.shouldRefresh(extractedAt: now.addingTimeInterval(-300), publishedAt: now.addingTimeInterval(-7200), isSaved: false, now: now))
        #expect(!ArticleContentService.shouldRefresh(extractedAt: now.addingTimeInterval(-3600), publishedAt: now.addingTimeInterval(-10 * 86400), isSaved: false, now: now))
        #expect(ArticleContentService.shouldRefresh(extractedAt: now.addingTimeInterval(-3600), publishedAt: now.addingTimeInterval(-10 * 86400), isSaved: true, now: now))
        #expect(!ArticleContentService.shouldRefresh(extractedAt: nil, publishedAt: now, isSaved: true, now: now))
    }
}
