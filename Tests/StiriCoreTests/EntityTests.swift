import Foundation
import Testing
@testable import StiriCore

@Suite("Entity extraction")
struct EntityExtractionTests {
    private func names(_ title: String, _ summary: String = "", body: String? = nil) -> [String] {
        RomanianEntityExtractor.entities(title: title, summary: summary, body: body).map(\.display)
    }

    @Test("People, institutions and places of real-looking headlines", arguments: [
        ("Premierul Ilie Bolojan a anunțat măsurile Guvernului la București", ["Ilie Bolojan", "Guvernul", "București"]),
        ("Ministerul Sănătății trimite echipe la Spitalul Județean Constanța", ["Ministerul Sănătății", "Spitalul Județean Constanța"]),
        ("Decizia CCR, criticată de Nicușor Dan: „E greu de înțeles”", ["CCR", "Nicușor Dan"]),
        ("Ursula von der Leyen, întâlnire cu Volodimir Zelenski la Kiev", ["Ursula von der Leyen", "Volodimir Zelenski", "Kiev"]),
        ("BNR-ul menține dobânda. Mugur Isărescu, explicații", ["BNR", "Mugur Isărescu"]),
        ("AUR și PSD, negocieri în Parlament", ["AUR", "PSD", "Parlamentul"]),
        ("Accident la Cluj-Napoca, șoferul a fugit", ["Cluj-Napoca"]),
        ("Curtea de Apel București suspendă ordinul", ["Curtea de Apel București"]),
    ])
    func headlines(title: String, expected: [String]) {
        let found = names(title)
        for name in expected { #expect(found.contains(name), "\(name) in \(found)") }
        #expect(found.count == expected.count, "\(found)")
    }

    @Test("Case forms collapse to the nominative", arguments: [
        ("Bugetul Ministerului Sănătății crește", "Ministerul Sănătății"), ("Decizia Guvernului", "Guvernul"), ("Votul Senatului", "Senatul"),
        ("Plenul Camerei Deputaților", "Camera Deputaților"), ("Drumurile din județul Bacăului", "Bacău"), ("Granița Ucrainei", "Ucraina"),
        ("Ședința Curții Constituționale", "CCR"), ("Raportul Băncii Naționale a României", "BNR"), ("Statul de plată al Primăriei Sectorului 1", "Primăria Sectorului"),
        ("Politica Uniunii Europene", "Uniunea Europeană"),
    ])
    func inflections(title: String, expected: String) {
        #expect(names(title).first?.hasPrefix(expected) == true, "\(names(title))")
    }

    @Test("Sentence starts, months, brands and ordinary capitals are not people", arguments: [
        "Astăzi plouă în toată țara", "Vremea se schimbă. Meteorologii anunță ninsori", "Piața Victoriei, blocată de protestatari",
        "Black Friday aduce reduceri mari", "Marea Schimbare vine de la 1 ianuarie", "Un aur mai scump decât anul trecut", "Oamenii au ieșit în stradă",
    ])
    func noFalsePeople(title: String) {
        #expect(RomanianEntityExtractor.entities(title: title).filter { $0.type != .location }.isEmpty, "\(names(title))")
    }

    @Test("A surname alone joins its full name; body-only names need two mentions; types are right")
    func collapse() {
        let entities = RomanianEntityExtractor.entities(
            title: "Bolojan, despre buget", summary: "Ilie Bolojan a vorbit despre buget.",
            body: "Bolojan a spus că așteaptă avizul. Întâlnirea cu Sorin Grindeanu a durat două ore. Andrei Popescu a fost prezent.")
        #expect(entities.count { $0.type == .person } == 1)
        #expect(entities.first == NamedEntity(norm: "ilie bolojan", display: "Ilie Bolojan", type: .person))
        #expect(names("Trump amenință cu tarife").first == "Donald Trump")
        #expect(RomanianEntityExtractor.entities(title: "Președintele Klaus Iohannis la NATO, în Bruxelles").map(\.type) == [.person, .institution, .location])
        #expect(RomanianEntityExtractor.entities(title: "").isEmpty)
    }

    @Test("Legacy cedillas and other spellings give one key")
    func spellings() {
        #expect(RomanianEntityExtractor.entities(title: "Preşedintele Nicuşor Dan la Iaşi") == RomanianEntityExtractor.entities(title: "Președintele Nicușor Dan la Iași"))
        #expect(names("Întâlnire cu Volodymyr Zelensky") == ["Volodimir Zelenski"])
    }
}

@Suite("Entity index and dossiers")
struct EntityStoreTests {
    private func store() throws -> (ArticleStore, URL) {
        let url = FileManager.default.temporaryDirectory.appending(path: "entities-\(UUID()).sqlite")
        return (try ArticleStore(fileURL: url), url)
    }

    @Test("Incremental, batched, re-read after an edit, removed with the article")
    func index() async throws {
        let (store, url) = try store()
        defer { try? FileManager.default.removeItem(at: url) }
        let articles = (0..<5).map { Fixture.article("Ilie Bolojan, la ședința numărul \($0)", source: .digi24, hoursAgo: Double($0), slug: "bolojan-\($0)") }
        await store.indexMetadata(articles)
        #expect(await store.pendingEntityCount() == 5)
        #expect(await store.indexEntities(limit: 2) == 2)
        #expect(await store.pendingEntityCount() == 3)
        #expect(await store.indexEntities() == 3)
        #expect(await store.indexEntities() == 0)
        #expect(await store.entityCounts(["ilie bolojan", "nimeni"]) == ["ilie bolojan": 5])
        // The same article again costs nothing; an edited headline is read again.
        await store.indexMetadata([articles[0]])
        #expect(await store.pendingEntityCount() == 0)
        await store.indexMetadata([Fixture.article("Marcel Ciolacu, la ședință", source: .digi24, slug: "bolojan-0")])
        #expect(await store.indexEntities() == 1)
        #expect(await store.entityCounts(["ilie bolojan", "marcel ciolacu"]) == ["ilie bolojan": 4, "marcel ciolacu": 1])
        // Pruning the article removes its mentions, and only its own.
        await store.deleteFromCatalog(id: articles[1].id)
        #expect(await store.entityCounts(["ilie bolojan"]) == ["ilie bolojan": 3])
    }

    @Test("Migration from v8 keeps articles and backfills them")
    func migration() async throws {
        let (first, url) = try store()
        defer { try? FileManager.default.removeItem(at: url) }
        await first.indexMetadata([Fixture.article("Nicușor Dan, la Cotroceni", source: .protv)])
        await first.rewindEntities()
        let store = try ArticleStore(fileURL: url)
        #expect(await store.userVersion() == ArticleStore.schemaVersion)
        #expect(await store.pendingEntityCount() == 1)
        await store.indexEntities()
        #expect(await store.entityCounts(["nicusor dan"])["nicusor dan"] == 1)
    }

    @Test("Dossier: totals, outlets, newest first, attributed quotes, Markdown")
    func dossier() async throws {
        let (store, url) = try store()
        defer { try? FileManager.default.removeItem(at: url) }
        let quoted = Fixture.article("Bolojan, despre pensii", source: .digi24, summary: "Premierul Ilie Bolojan a vorbit la Guvern.", hoursAgo: 30, slug: "1")
        let articles = [quoted, Fixture.article("Ilie Bolojan, vizită la Cluj", source: .digi24, hoursAgo: 2, slug: "2"),
                        Fixture.article("Ilie Bolojan: „Nu vom crește taxele în anul următor”", source: .protv, hoursAgo: 1, slug: "3"),
                        Fixture.article("Simona Halep, la Cluj", source: .protv, hoursAgo: 1, slug: "4")]
        await store.indexMetadata(articles)
        let extracted = ExtractedArticle(title: quoted.title, blocks: [
            .paragraph("„Pensiile vor fi plătite la timp, avem banii necesari”, a declarat Ilie Bolojan."),
            .paragraph("„Aceasta este o altă poveste, spusă de altcineva”, a declarat Sorin Grindeanu."),
        ], method: .readability)
        await store.storeExtracted(extracted, for: quoted)
        while await store.indexEntities() > 0 {}
        let dossier = try #require(await store.dossier(for: "ilie bolojan"))
        #expect(dossier.entity.display == "Ilie Bolojan")
        #expect(dossier.totalCount == 3)
        #expect(dossier.outlets == [.init(source: .digi24, count: 2), .init(source: .protv, count: 1)])
        #expect(dossier.articles.map(\.publishedAt) == dossier.articles.map(\.publishedAt).sorted(by: >))
        #expect(Set(dossier.quotes.map(\.quote.text)) == ["Pensiile vor fi plătite la timp, avem banii necesari", "Nu vom crește taxele în anul următor"])
        #expect(dossier.firstDate < dossier.lastDate)
        let markdown = dossier.markdown(now: Fixture.captureDate)
        for part in ["# Dosar: Ilie Bolojan", "3 articole", "## Declarații & Citate atribuite", "| Digi24 | 2 |", "## Cronologie articole", "](https://"] {
            #expect(markdown.contains(part), "\(part)")
        }
        #expect(!markdown.contains("Grindeanu"))
        #expect(await store.dossier(for: "necunoscut") == nil)
    }

    @Test("A search or topic finds its dossier by name, case form or surname")
    func matching() async throws {
        let (store, url) = try store()
        defer { try? FileManager.default.removeItem(at: url) }
        await store.indexMetadata((0..<3).map { Fixture.article("Ilie Bolojan și Ministerul Sănătății, runda \($0)", source: .digi24, slug: "r\($0)") }
            + [Fixture.article("Simona Halep câștigă", source: .protv)])
        while await store.indexEntities() > 0 {}
        for text in ["Ilie Bolojan", "bolojan", "Bolojan"] { #expect(await store.entity(matching: text)?.norm == "ilie bolojan", "\(text)") }
        #expect(await store.entity(matching: "Ministerului Sănătății")?.display == "Ministerul Sănătății")
        #expect(await store.entity(matching: "Simona Halep") == nil, "one article is not a dossier")
        #expect(await store.entity(matching: "") == nil)
    }
}

extension ArticleStore {
    fileprivate func deleteFromCatalog(id: String) { try? db.execute("DELETE FROM catalog WHERE id = ?", [.text(id)]) }

    fileprivate func rewindEntities() {
        for sql in ["DROP TRIGGER catalog_entities_ad", "DROP TRIGGER catalog_entities_au", "DROP INDEX catalog_entities_pending",
                    "DROP TABLE article_entities", "ALTER TABLE catalog DROP COLUMN entities_v", "PRAGMA user_version = 8"] { try? db.execute(sql) }
    }
}
