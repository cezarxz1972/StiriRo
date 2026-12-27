import Foundation
import Testing
@testable import StiriCore

/// The parts of the Știrile ProTV site: which address belongs where, and what never belongs.
@Suite("Microsites of Știrile ProTV")
struct ProTVMicrositesTests {
    private static func article(_ address: String, title: String = "Un titlu destul de lung pentru un test", source: NewsSource = .protv,
                                at date: Date = .now) -> Article {
        let url = URL(string: address)!
        return Article(id: URLCanonicalizer.canonical(url), source: source, title: title, summary: "", url: url, imageURL: nil, publishedAt: date,
                       category: .actualitate, rawCategory: nil, isNoise: false)
    }

    @Test("Ids are unique and plain, names are said, every list is on the newsroom's own site")
    func registry() {
        let all = ProTVEcosystemRegistry.all
        #expect(all.count == 76)
        #expect(Set(all.map(\.id)).count == all.count)
        #expect(all.allSatisfy { $0.id.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") } && !$0.displayName.isEmpty })
        #expect(all.allSatisfy { ProTVEcosystemRegistry.isAllowed($0.baseURL) })
        #expect(all.compactMap { $0.archiveURL(page: 3) }.allSatisfy { ProTVEcosystemRegistry.isAllowed($0) && $0.query() == "page=3" })
        let prefixes = all.flatMap(\.pathPrefixes)
        #expect(Set(prefixes).count == prefixes.count, "An address is claimed by two parts")
        #expect(ProTVEcosystemRegistry.groups.flatMap(\.subsites).count == all.count)
    }

    @Test("Each address in its part, today's and yesterday's forms alike", arguments: [
        ("https://stirileprotv.ro/stiri/actualitate/o-stire.html", "actualitate"),
        ("https://stirileprotv.ro/show-buzz/horoscop/horoscop-14-mai.html", "horoscop"),
        ("https://stirileprotv.ro/show-buzz/o-stire.html", "show-buzz"),
        ("https://stirileprotv.ro/romania-te-iubesc/reportaj.html", "romania-te-iubesc"),
        ("https://stirileprotv.ro/emisiuni-integrale/romania-te-iubesc/editie.html", "romania-te-iubesc"),
        ("https://stirileprotv.ro/emisiuni-integrale/alta-emisiune/editie.html", "emisiuni"),
        ("https://ilikeit.stirileprotv.ro/un-telefon-nou.html", "ilikeit"),
        ("https://incont.stirileprotv.ro/banci/dobanzi.html", "incont"),
        ("https://m.stirileprotv.ro/special/un-reportaj-vechi.html", "special-vechi"),
        ("https://stirileprotv.ro/stiri/timis/accident-la-timisoara.html", "timis"),
        ("https://STIRILEPROTV.ro/Stiri/Politic/o-stire.html", "politic"),
    ])
    func address(_ address: String, id: String) throws {
        #expect(ProTVEcosystemRegistry.subsite(for: try #require(URL(string: address)))?.id == id)
    }

    @Test("protv.md, partners and links that lead away are never ours", arguments: [
        "https://protv.md/actualitate/o-stire.html", "https://www.protv.md/stiri/actualitate/o-stire.html", "https://stirileprotv.md/stiri/actualitate/o-stire.html",
        "https://adevarul.ro/stiri/actualitate/o-stire.html", "https://www.sport.ro/stiri/sport/o-stire.html", "https://voyo.ro/video/x.html",
        "https://stirileprotv.ro.example.com/stiri/actualitate/o-stire.html", "https://falsstirileprotv.ro/stiri/actualitate/o-stire.html",
        "https://altceva.stirileprotv.ro/stiri/actualitate/o-stire.html", "https://stirileprotv.ro/redirect?url=https://adevarul.ro/stire.html",
        "ftp://stirileprotv.ro/stiri/actualitate/o-stire.html",
    ])
    func foreign(_ address: String) throws {
        #expect(!ProTVEcosystemRegistry.isAllowed(try #require(URL(string: address))))
    }

    @Test("Show Buzz means its horoscope too; the horoscope does not mean Show Buzz")
    func families() {
        #expect(ProTVEcosystemRegistry.including(["show-buzz"]).isSuperset(of: ["horoscop", "film-tv", "muzica"]))
        #expect(ProTVEcosystemRegistry.including(["horoscop"]) == ["horoscop"])
        #expect(ProTVEcosystemRegistry.including([]).isEmpty)
        let horoscope = Self.article("https://stirileprotv.ro/show-buzz/horoscop/horoscop-14-mai.html")
        let buzz = Self.article("https://stirileprotv.ro/show-buzz/o-stire.html"), root = Self.article("https://stirileprotv.ro/o-stire-la-radacina.html")
        let other = Self.article("https://www.digi24.ro/stiri/actualitate/o-stire-1234", source: .digi24)
        #expect(ProTVEcosystemRegistry.counts(in: [horoscope, buzz, root, other]) == ["horoscop": 1, "show-buzz": 2])
        #expect(ProTVEcosystemRegistry.contains(horoscope.url, in: ["show-buzz"]) && !ProTVEcosystemRegistry.contains(buzz.url, in: ["horoscop"]))
        #expect(ProTVEcosystemRegistry.contains(root.url, in: []) && !ProTVEcosystemRegistry.contains(root.url, in: ["show-buzz"]))
        #expect(horoscope.outletLabel == "Știrile ProTV · Horoscop" && root.outletLabel == "Știrile ProTV" && other.subsite == nil)
        #expect(ProTVEcosystemRegistry.title(of: ["ilikeit", "ibani"]) == "iLikeIT, iBani")
        #expect(ProTVEcosystemRegistry.title(of: ["ilikeit", "ibani", "auto"]) == "3 microsite-uri")
        #expect(ProTVEcosystemRegistry.title(of: ["nu-exista"]) == nil)
    }

    // MARK: Schema v13

    @Test("An older database gains the parts and the honest dates, and loses nothing")
    func migration() async throws {
        let file = TestFolder.root.appending(path: "v12-\(UUID().uuidString).sqlite")
        let midnight = CalendarDay.literal(2009, 5, 14).start, exact = CalendarDay.literal(2015, 5, 14).start.addingTimeInterval(36_060)
        let old = Self.article("https://stirileprotv.ro/stiri/politic/o-stire-din-2009.html", title: "Premierul a prezentat bugetul pe 2009", at: midnight)
        let recent = Self.article("https://stirileprotv.ro/stiri/ilikeit/un-telefon-din-2015.html", title: "Un telefon nou, lansat la București", at: exact)
        let other = Self.article("https://www.digi24.ro/stiri/actualitate/o-stire-destul-de-lunga-1234", title: "Drumuri închise în Harghita", source: .digi24, at: midnight)
        let desk = Self.article("https://hotnews.ro/analiza-indicii-bvb-au-inchis-pe-plus-761096", title: "Indicii BVB au închis pe plus", source: .hotnews, at: exact)
        let signed = Self.article("https://hotnews.ro/ce-a-facut-bursa-luni-761097", title: "Ce a făcut bursa luni", source: .hotnews, at: exact).withAuthor("Dan Popa")
        do {
            let store = try ArticleStore(fileURL: file)
            await store.indexMetadata([old, recent, other, desk, signed])
            await store.save(recent)
            await store.save(other)
            await store.save(desk)
            await store.upsertCustomSource(CustomSource(id: "custom:test", name: "Sursa mea", feedURL: URL(string: "https://exemplu.ro/feed")!,
                                                        siteURL: URL(string: "https://exemplu.ro")!))
            await store.upsertSmartFolder(SmartFolder(name: "Buget", query: "buget"))
        }
        do {
            let db = try SQLiteDatabase(path: file.path(percentEncoded: false))
            try db.execute("DROP INDEX catalog_subsite")
            try db.execute("ALTER TABLE catalog DROP COLUMN subsite_id")
            try db.execute("DROP TABLE archive_days")
            // What older versions had taken for the reporter of a Digi24 page of those years.
            try db.execute("INSERT OR REPLACE INTO authors (id, author, checked) VALUES (?, 'Data publicării', 1)", [.text(other.id)])
            for table in ["catalog", "saved"] {
                try db.execute("UPDATE \(table) SET json = CAST(json_set(CAST(json AS TEXT), '$.author', 'Data publicării') AS BLOB) WHERE id = ?", [.text(other.id)])
            }
            try db.execute("UPDATE catalog SET author_norm = 'data publicarii' WHERE id = ?", [.text(other.id)])
            // And the section taken for the reporter of a HotNews story its desk signed.
            try db.execute("INSERT OR REPLACE INTO authors (id, author, checked) VALUES (?, 'Burse', 1)", [.text(desk.id)])
            for table in ["catalog", "saved"] {
                try db.execute("UPDATE \(table) SET json = CAST(json_set(CAST(json AS TEXT), '$.author', 'Burse') AS BLOB) WHERE id = ?", [.text(desk.id)])
            }
            try db.execute("UPDATE catalog SET author_norm = 'burse' WHERE id = ?", [.text(desk.id)])
            try db.execute("PRAGMA user_version = 12")
        }
        for _ in 0..<2 {   // Opening it again changes nothing more.
            let store = try ArticleStore(fileURL: file)
            #expect(await store.subsiteCounts() == ["politic": 1, "ilikeit": 1])
            let found = await store.searchIndex(SearchQuery(text: "bugetul"), limit: 10).map(\.article)
            #expect(found.map(\.id) == [old.id])
            #expect(found.first?.effectiveDatePrecision == .day)
            #expect(found.first.map { CalendarDay(containing: $0.publishedAt) } == CalendarDay.literal(2009, 5, 14))
            #expect(await store.searchIndex(SearchQuery(text: "telefon"), limit: 10).map(\.article.publishedAt) == [exact])
            #expect(await store.searchIndex(SearchQuery(text: "harghita"), limit: 10).map(\.article.effectiveDatePrecision) == [.second])
            #expect(Set(await store.savedEntries().map(\.article.id)) == [recent.id, other.id, desk.id])
            #expect(await store.searchIndex(SearchQuery(text: "indicii"), limit: 10).map(\.article.author) == [nil])
            #expect(await store.searchIndex(SearchQuery(text: "Dan Popa", mode: .author), limit: 10).map(\.article.id) == [signed.id])
            #expect(await store.savedEntries().allSatisfy { $0.article.author == nil })
            #expect(await store.searchIndex(SearchQuery(text: "harghita"), limit: 10).map(\.article.author) == [nil])
            #expect(await store.searchIndex(SearchQuery(text: "publicarii"), limit: 10).isEmpty)
            #expect(await store.customSources().map(\.name) == ["Sursa mea"])
            #expect(await store.smartFolders().map(\.name) == ["Buget"])
        }
    }

    @Test("A day read whole is served from the Mac until a cleanup takes one of its stories")
    func days() async throws {
        let store = try ArticleStore(fileURL: TestFolder.root.appending(path: "whole-\(UUID().uuidString).sqlite"))
        let day = CalendarDay.literal(2012, 5, 14), now = CalendarDay.literal(2026, 12, 27).start
        let stories = (0..<5).map { Self.article("https://stirileprotv.ro/stiri/social/stirea-numarul-\($0).html", at: day.start.addingTimeInterval(Double($0) * 3600)) }
        await store.indexMetadata(Array(stories.prefix(4)))
        #expect(await store.archivedDay(day, source: .protv, now: now) == nil)
        await store.recordArchiveDay(day, source: .protv, now: now)
        #expect(await store.archivedDay(day, source: .protv, now: now)?.count == 4)
        #expect(await store.archivedDay(day, source: .digi24, now: now) == nil)
        await store.indexMetadata([stories[4]])
        #expect(await store.archivedDay(day, source: .protv, now: now)?.count == 5)
        #expect(await store.archivedDay(day, source: .protv, now: now.addingTimeInterval(61 * 24 * 3600)) == nil)
        await store.enforceStorageCap(maxBytes: 1, now: now)
        #expect(await store.archivedDay(day, source: .protv, now: now) == nil)
    }
}

/// "mai 2012", "anul 2014", "12.2014 guvern": a period typed in the search field.
@Suite("A period typed as words")
struct PeriodQueryTests {
    private let now = CalendarDay.literal(2026, 12, 27).start.addingTimeInterval(36_000)

    private func days(_ text: String) -> (first: CalendarDay?, last: CalendarDay?, words: String)? {
        PeriodQueryParser.parse(text, now: now).map { ($0.period.firstDay, $0.period.lastDay, $0.keywords) }
    }

    @Test("Months, years and stretches, with the words that go with them", arguments: [
        ("mai 2012", (2012, 5, 1), (2012, 5, 31), ""),
        ("din luna februarie 2012", (2012, 2, 1), (2012, 2, 29), ""),
        ("12.2014", (2014, 12, 1), (2014, 12, 31), ""),
        ("anul 2009", (2009, 1, 1), (2009, 12, 31), ""),
        ("alegeri prezidențiale noiembrie 2014", (2014, 11, 1), (2014, 11, 30), "alegeri prezidențiale"),
    ])
    func periods(_ text: String, first: (Int, Int, Int), last: (Int, Int, Int), words: String) throws {
        let found = try #require(days(text))
        #expect(found.first == .literal(first.0, first.1, first.2) && found.last == .literal(last.0, last.1, last.2))
        #expect(found.words == words)
    }

    @Test("Words, single days, bare numbers and times to come are not periods", arguments: [
        "guvern", "buget 2027", "14 mai 2012", "14.05.2012", "ieri", "mai mult", "Generația 2000", "mai 2031", "2012 de lei", "luna mai",
    ])
    func words(_ text: String) {
        #expect(days(text) == nil)
    }
}
