import Foundation
import Testing
@testable import StiriCore

/// Builds articles with full control over date, category, URL path and byline.
private func make(
    _ title: String,
    source: NewsSource = .digi24,
    summary: String = "",
    at date: Date,
    category: NewsCategory = .actualitate,
    rawCategory: String? = nil,
    path: String? = nil,
    author: String? = nil,
    noise: Bool = false
) -> Article {
    let slug = path ?? "/stiri/" + RomanianText.normalize(title).split(separator: " ").joined(separator: "-")
    let url = URL(string: "https://www.\(source.rawValue).ro\(slug)")!
    return Article(id: URLCanonicalizer.canonical(url), source: source, title: title, summary: summary, url: url,
                   imageURL: nil, publishedAt: date, category: category, rawCategory: rawCategory,
                   isNoise: noise, author: author)
}

/// A Bucharest wall-clock time on 13 Dec 2026 (UTC+2).
private func bucharest(_ hour: Int, _ minute: Int = 0, day: Int = 13) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = CalendarDay.timeZone
    return calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
}

private let utc = TimeZone(identifier: "UTC")!

@Suite("Alerts")
struct AlertTests {
    @Test("Keywords match diacritic- and case-insensitively on word starts")
    func keywordMatching() {
        #expect(AlertMatcher.contains("Guvernul a adoptat bugetul", keyword: "guvern"))
        #expect(AlertMatcher.contains("ALERTĂ METEO: cod galben de ninsori", keyword: "alerta meteo"))
        #expect(AlertMatcher.contains("Alerta meteo extinsă", keyword: "Alertă  Meteo"))
        #expect(AlertMatcher.contains("Trafic oprit pe Transfăgărășan", keyword: "transfagarasan"))
        #expect(AlertMatcher.contains("Ședință de guvern ș.a.", keyword: "ședință"))
        #expect(!AlertMatcher.contains("Eroare de sintaxă", keyword: "taxa"))
        #expect(!AlertMatcher.contains("Ceva", keyword: "  "))
    }

    @Test("Keyword chips are parsed and de-duplicated")
    func parsing() {
        #expect(AlertSettings.parseKeywords("guvern, buget;  transport ,alertă meteo, Guvern, ") == ["guvern", "buget", "transport", "alertă meteo"])
        let settings = AlertSettings(keywords: ["Buget", "buget", "  ", "Alertă   meteo"])
        #expect(settings.normalizedKeywords == ["buget", "alerta meteo"])
    }

    @Test("Keyword OR source vs keyword only in selected sources")
    func matchModes() {
        let now = bucharest(10)
        let budget = make("Guvernul discută bugetul pe 2027", source: .protv, at: now)
        let digi = make("Accident pe DN1", source: .digi24, at: now)
        let digiBudget = make("Bugetul, votat în Parlament", source: .digi24, at: now)
        var settings = AlertSettings(isEnabled: true, keywords: ["buget"], watchedSources: [.digi24], matchMode: .keywordOrSource)
        #expect(AlertMatcher.match(budget, settings: settings) == .keyword("buget"))
        #expect(AlertMatcher.match(digi, settings: settings) == .source(.digi24))

        settings.matchMode = .keywordInSources
        #expect(AlertMatcher.match(budget, settings: settings) == nil)
        #expect(AlertMatcher.match(digi, settings: settings) == nil)
        #expect(AlertMatcher.match(digiBudget, settings: settings) == .keyword("buget"))

        settings.watchedSources = []
        #expect(AlertMatcher.match(budget, settings: settings) == .keyword("buget"))
    }

    @Test("Summary text counts too; noise never notifies")
    func summaryAndNoise() {
        let now = bucharest(10)
        let settings = AlertSettings(isEnabled: true, keywords: ["transport"])
        #expect(AlertMatcher.match(make("Greva de mâine", summary: "Transportul public din Capitală se oprește", at: now), settings: settings) != nil)
        #expect(AlertMatcher.match(make("(P) Transport ieftin", at: now, noise: true), settings: settings) == nil)
    }

    @Test("Candidates: disabled, old or pre-enable items are skipped; one per URL")
    func candidates() {
        let now = bucharest(12)
        let fresh = make("Bugetul a fost aprobat", at: bucharest(11, 30))
        let old = make("Buget vechi", at: bucharest(6))
        let beforeEnable = make("Buget înainte de activare", at: bucharest(11))
        var settings = AlertSettings(isEnabled: false, keywords: ["buget"], enabledAt: bucharest(11, 15))
        #expect(AlertMatcher.candidates(in: [fresh], settings: settings, now: now).isEmpty)
        settings.isEnabled = true
        let found = AlertMatcher.candidates(in: [fresh, old, beforeEnable, fresh], settings: settings, now: now)
        #expect(found.map(\.article.id) == [fresh.id])
        #expect(AlertMatcher.candidates(in: [fresh], settings: AlertSettings(isEnabled: true), now: now).isEmpty)
    }

    @Test("Quiet hours wrap midnight")
    func quietHours() {
        let night = QuietHours(startHour: 23, endHour: 7)
        func at(_ hour: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(hour * 3600)) }
        #expect(night.contains(at(23), timeZone: utc))
        #expect(night.contains(at(2), timeZone: utc))
        #expect(!night.contains(at(7), timeZone: utc))
        #expect(!night.contains(at(12), timeZone: utc))
        let lunch = QuietHours(startHour: 12, endHour: 14)
        #expect(lunch.contains(at(13), timeZone: utc))
        #expect(!lunch.contains(at(14), timeZone: utc))
        #expect(!QuietHours(startHour: 5, endHour: 5).contains(at(5), timeZone: utc))
        #expect(night.label == "23:00–07:00")
    }

    @Test("At most three single notifications, otherwise one grouped summary")
    func burstCap() {
        let items = (0..<5).map { AlertItem(article: make("Știre \($0)", at: bucharest(10, $0)), reason: .keyword("x")) }
        #expect(AlertDelivery.plan([]) == .none)
        #expect(AlertDelivery.plan(Array(items.prefix(3))) == .individual(Array(items.prefix(3))))
        #expect(AlertDelivery.plan(items) == .summary(count: 5, items: items))
        #expect(AlertDelivery.summaryTitle(count: 5) == "5 știri noi pe subiectele tale")
    }

    @Test("Sent alerts are deduplicated by canonical URL in SQLite; settings persist")
    func deduplication() async throws {
        let store = try ArticleStore(fileURL: URL.temporaryDirectory.appending(path: "stiri-alerts-\(UUID().uuidString)/db.sqlite"))
        #expect(await store.claimUnsentAlerts(["a", "b", "a"]) == ["a", "b"])
        #expect(await store.claimUnsentAlerts(["b", "c"]) == ["c"])
        #expect(await store.sentAlertIDs(among: ["a", "z"]) == ["a"])

        #expect(await store.alertSettings() == AlertSettings())
        let settings = AlertSettings(isEnabled: true, keywords: ["guvern"], watchedSources: [.hotnews],
                                     matchMode: .keywordInSources, quietHours: QuietHours(startHour: 23, endHour: 7),
                                     backgroundCheck: .thirty, enabledAt: bucharest(9))
        await store.storeAlertSettings(settings)
        #expect(await store.alertSettings() == settings)
    }
}

@Suite("Daily briefing")
struct BriefingTests {
    private let day = CalendarDay(year: 2026, month: 12, day: 13)!

    @Test("Morning and evening windows split at 13:00 Bucharest time")
    func windows() {
        let morning = BriefingPeriod.morning.window(on: day)
        let evening = BriefingPeriod.evening.window(on: day)
        #expect(morning.lowerBound == bucharest(0))
        #expect(morning.upperBound == bucharest(13))
        #expect(evening.lowerBound == bucharest(13))
        #expect(evening.upperBound == bucharest(0, day: 14))
        #expect(BriefingPeriod.allDay.window(on: day) == bucharest(0)..<bucharest(0, day: 14))
        #expect(BriefingPeriod.current(at: bucharest(12, 59)) == .morning)
        #expect(BriefingPeriod.current(at: bucharest(13)) == .evening)
    }

    @Test("Domains from categories and headline keywords")
    func domains() {
        let now = bucharest(9)
        #expect(BriefingDomain.classify(make("X", at: now, category: .politica)) == .politic)
        #expect(BriefingDomain.classify(make("Guvernul a adoptat o ordonanță", at: now)) == .politic)
        #expect(BriefingDomain.classify(make("Zelenski cere sprijin NATO", at: now)) == .extern)
        #expect(BriefingDomain.classify(make("Prețurile la carburanți cresc", at: now)) == .economie)
        #expect(BriefingDomain.classify(make("Accident grav pe autostradă", at: now)) == .socialSiguranta)
        #expect(BriefingDomain.classify(make("Echipa a câștigat finala", at: now, category: .sport)) == .altele)
    }

    @Test("Builds sections from the right window, without noise, cross-source first")
    func build() throws {
        let multi = make("VIDEO | Guvernul a aprobat bugetul pe 2027", source: .digi24,
                         summary: "Executivul a adoptat proiectul de buget.  Deficitul țintit este de 6%. Urmează Parlamentul.",
                         at: bucharest(9), category: .politica)
        let multiProtv = make("Bugetul pe 2027, aprobat de Guvern", source: .protv, at: bucharest(9, 20), category: .politica)
        let single = make("Ministrul Justiției, audiat în comisie", source: .hotnews, at: bucharest(10), category: .politica)
        let evening = make("Moțiune de cenzură depusă în Parlament", source: .observator, at: bucharest(18), category: .politica)
        let advertorial = make("(P) Oferte la credite", source: .digi24, at: bucharest(8), category: .economie, noise: true)
        let horoscope = make("Horoscop 13 decembrie: zodiile norocoase", source: .kanald, at: bucharest(7), category: .divers)
        let accident = make("Accident cu trei mașini pe DN1", source: .agerpres, at: bucharest(11))

        let stories = [
            RankedStory(lead: single, related: [], breakdown: ScoreBreakdown(convergence: 0, prominence: 2, recency: 1), homepageRank: 1),
            RankedStory(lead: multi, related: [multiProtv], breakdown: ScoreBreakdown(convergence: 3, prominence: 1, recency: 0.5), homepageRank: 0),
            RankedStory(article: evening),
            RankedStory(article: advertorial),
            RankedStory(article: horoscope),
            RankedStory(article: accident),
        ]
        let briefing = DailyBriefingBuilder().build(stories: stories, day: day, period: .morning, now: bucharest(12))
        #expect(briefing.sections.map(\.domain) == [.politic, .socialSiguranta])
        let politic = try #require(briefing.sections.first)
        #expect(politic.items.map(\.id) == [multi.id, single.id])
        let first = try #require(politic.items.first)
        #expect(first.headline == "Guvernul a aprobat bugetul pe 2027")
        #expect(first.summary == "Executivul a adoptat proiectul de buget. Deficitul țintit este de 6%.")
        #expect(first.sourceCount == 2)
        #expect(first.publishedAt == bucharest(9))

        let eveningBriefing = DailyBriefingBuilder().build(stories: stories, day: day, period: .evening, now: bucharest(20))
        #expect(eveningBriefing.sections.flatMap(\.items).map(\.id) == [evening.id])
        let allDay = DailyBriefingBuilder().build(stories: stories, day: day, period: .allDay, now: bucharest(20))
        #expect(allDay.storyCount == 4)
        #expect(!allDay.sections.flatMap(\.items).contains { $0.id == advertorial.id || $0.id == horoscope.id })
    }

    @Test("Near-duplicate headlines are shown once and domains are capped")
    func distinctAndCapped() {
        let a = make("Cutremur de 5,2 în Vrancea, resimțit în București", source: .digi24, at: bucharest(3))
        let b = make("Cutremur de 5,2 în Vrancea resimțit în București", source: .protv, at: bucharest(3, 5))
        let prominent = ScoreBreakdown(prominence: 3)
        var stories = [RankedStory(lead: a, related: [], breakdown: prominent, homepageRank: 0),
                       RankedStory(lead: b, related: [], breakdown: prominent, homepageRank: 1)]
        let cities = ["Cluj", "Iași", "Brașov", "Arad", "Sibiu", "Oradea", "Bacău", "Galați", "Ploiești", "Craiova"]
        for (index, city) in cities.enumerated() {
            stories.append(RankedStory(article: make("Incendiu la un depozit din \(city)", source: .agerpres, at: bucharest(4, index))))
        }
        let briefing = DailyBriefingBuilder(maxPerDomain: 5).build(stories: stories, day: day, period: .morning, now: bucharest(12))
        let items = briefing.sections.flatMap(\.items)
        #expect(items.count == 5)
        #expect(items.filter { $0.headline.hasPrefix("Cutremur") }.count == 1)
    }

    @Test("Headline cleaner and Markdown output")
    func markdown() {
        #expect(HeadlineCleaner.clean("BREAKING NEWS: VIDEO | Guvernul   demisionează (FOTO)") == "Guvernul demisionează")
        #expect(HeadlineCleaner.clean("Ultima oră! cutremur în Vrancea") == "Cutremur în Vrancea")
        #expect(HeadlineCleaner.clean("VIDEO Ce s-a întâmplat la Cluj") == "Ce s-a întâmplat la Cluj")
        #expect(HeadlineCleaner.clean("Alertă meteo: cod galben") == "Alertă meteo: cod galben")
        #expect(HeadlineCleaner.briefSummary("Prima propoziție. A doua. A treia.") == "Prima propoziție. A doua.")
        #expect(HeadlineCleaner.briefSummary("Tichetele ar ajunge la peste 1.700 de lei. Plata vine în ianuarie. Altceva.")
                == "Tichetele ar ajunge la peste 1.700 de lei. Plata vine în ianuarie.")
        #expect(HeadlineCleaner.clean("INTERVIU Mircia Chelaru, noul șef") == "Mircia Chelaru, noul șef")

        let article = make("Guvernul a aprobat bugetul", summary: "Executivul a adoptat bugetul pe 2027 după o ședință lungă.",
                           at: bucharest(9), category: .politica, author: "Ion Popescu")
        let briefing = DailyBriefingBuilder().build(stories: [RankedStory(article: article)], day: day, period: .morning, now: bucharest(12, 5))
        let markdown = briefing.markdown()
        #expect(markdown.hasPrefix("# Briefing NewsRo — Duminică, 13 decembrie 2026 · Dimineața\n"))
        #expect(markdown.contains("## Politic"))
        #expect(markdown.contains("- **Guvernul a aprobat bugetul** — Executivul a adoptat bugetul pe 2027 după o ședință lungă."))
        #expect(markdown.contains("Digi24 · Ion Popescu · 09:00 · [link](\(article.url.absoluteString))"))
    }
}

@Suite("Quick filters and authors")
struct QuickFilterTests {
    @Test("Hard-news mode hides advertorials, zodiac, celebrity and clickbait")
    func softNews() {
        let now = bucharest(10)
        let soft = [
            make("(P) Cel mai bun credit", at: now),
            make("Horoscop 14 decembrie", at: now),
            make("Ce le rezervă astrele nativilor din zodia Berbec", at: now),
            make("Vedeta s-a afișat într-o ținută îndrăzneață", source: .kanald, at: now),
            make("Nu o să-ți vină să crezi ce a găsit în pod", at: now),
            make("Iată ce a pățit un șofer", at: now),
            make("Concert caritabil", source: .protv, at: now, path: "/showbiz/concert-caritabil"),
            make("Rochia serii", at: now, rawCategory: "Monden"),
            make("Rețeta de cozonac", at: now, rawCategory: "Life & Style"),
            make("Concurentul a izbucnit în lacrimi, află din ediția de duminică, doar la Kanal D", source: .kanald, at: now),
        ]
        for article in soft { #expect(SoftNewsClassifier.isSoft(article), "\(article.title)") }
        let hard = [
            make("Guvernul a aprobat bugetul pe 2027", at: now),
            make("Bărbat arestat după ce și-a ucis iubita", at: now),
            make("Taxa pe carbon intră în vigoare", at: now),
            make("Accident pe DN1", at: now, rawCategory: "Actualitate"),
        ]
        for article in hard { #expect(!SoftNewsClassifier.isSoft(article), "\(article.title)") }
    }

    @Test("Quick filter combinations")
    func quickFilters() {
        let article = make("Guvernul a aprobat bugetul", at: bucharest(10))
        let ad = make("(P) Oferta zilei", at: bucharest(10), noise: true)
        #expect(QuickFilters().allows(ad, hasVideo: false, isRead: true))
        #expect(!QuickFilters().isActive)
        #expect(!QuickFilters(videoOnly: true).allows(article, hasVideo: false, isRead: false))
        #expect(QuickFilters(videoOnly: true).allows(article, hasVideo: true, isRead: false))
        #expect(!QuickFilters(hideRead: true).allows(article, hasVideo: false, isRead: true))
        #expect(!QuickFilters(hardNewsOnly: true).allows(ad, hasVideo: true, isRead: false))
        #expect(QuickFilters(videoOnly: true, hardNewsOnly: true, hideRead: true).allows(article, hasVideo: true, isRead: false))
    }

    @Test("Author filter ignores case, diacritics and spacing")
    func authors() {
        #expect(AuthorFilter.matches("Ștefan  Popescu", name: "stefan popescu"))
        #expect(AuthorFilter.matches("Ioana Țăranu", name: "IOANA TARANU"))
        #expect(!AuthorFilter.matches("Ion Popescu", name: "Ioana Popescu"))
        #expect(!AuthorFilter.matches(nil, name: "Ion"))
        #expect(!AuthorFilter.matches("Ion", name: " "))
        let byAuthor = SearchQuery(text: "Ștefan Popescu", mode: .author)
        #expect(SearchMatcher.matches(make("Orice", at: bucharest(9), author: "Stefan Popescu"), query: byAuthor))
        #expect(!SearchMatcher.matches(make("Ștefan Popescu, citat", at: bucharest(9), author: "Ana Ionescu"), query: byAuthor))
    }
}

@Suite("Read state and citations")
struct ReadStateAndCitationTests {
    private func makeStore() throws -> (ArticleStore, URL) {
        let url = URL.temporaryDirectory.appending(path: "stiri-reads-\(UUID().uuidString)/db.sqlite")
        return (try ArticleStore(fileURL: url), url)
    }

    @Test("Read/unread persists per canonical URL and survives reopening")
    func readUnread() async throws {
        let (store, url) = try makeStore()
        let article = make("De citit", at: bucharest(9))
        #expect(await store.readIDs().isEmpty)
        await store.recordRead(article, at: bucharest(10))
        #expect(await store.readIDs() == [article.id])
        #expect(await store.readDate(id: article.id) == bucharest(10))
        await store.markUnread(id: article.id)
        #expect(await store.readIDs().isEmpty)
        await store.markRead(id: article.id)
        let reopened = try ArticleStore(fileURL: url)
        #expect(await reopened.readIDs() == [article.id])
        #expect(await reopened.userVersion() == ArticleStore.schemaVersion)
        // Clearing the history keeps read markers.
        await reopened.clearHistory()
        #expect(await reopened.readIDs() == [article.id])
    }

    @Test("Read history is bounded to the newest 1,000 items")
    func bounded() async throws {
        let (store, _) = try makeStore()
        for index in 0..<(ArticleStore.readLimit + 25) {
            await store.markRead(id: "id-\(index)", at: Date(timeIntervalSince1970: TimeInterval(index)))
        }
        let ids = await store.readIDs()
        #expect(ids.count == ArticleStore.readLimit)
        #expect(!ids.contains("id-0"))
        #expect(ids.contains("id-\(ArticleStore.readLimit + 24)"))
    }

    @Test("Migration keeps existing data and seeds read markers from history")
    func migration() async throws {
        let url = URL.temporaryDirectory.appending(path: "stiri-migrate-\(UUID().uuidString)/db.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let article = make("Citit înainte de actualizare", at: bucharest(8))
        do {
            // A version-0 database as shipped before read tracking.
            let legacy = try SQLiteDatabase(path: url.path(percentEncoded: false))
            try legacy.execute("CREATE TABLE history (id TEXT PRIMARY KEY, date REAL NOT NULL, json BLOB NOT NULL)")
            try legacy.execute("CREATE TABLE saved (id TEXT PRIMARY KEY, date REAL NOT NULL, json BLOB NOT NULL)")
            let data = try JSONEncoder().encode(article)
            try legacy.execute("INSERT INTO history (id, date, json) VALUES (?, ?, ?)", [.text(article.id), .double(bucharest(9).timeIntervalSince1970), .blob(data)])
            try legacy.execute("INSERT INTO saved (id, date, json) VALUES (?, ?, ?)", [.text(article.id), .double(bucharest(9).timeIntervalSince1970), .blob(data)])
        }
        let store = try ArticleStore(fileURL: url)
        #expect(await store.userVersion() == 1)
        #expect(await store.readIDs() == [article.id])
        #expect(await store.savedEntries().map(\.id) == [article.id])
        #expect(await store.historyEntries().map(\.id) == [article.id])
        #expect(await store.article(id: article.id)?.title == article.title)
    }

    @Test("Editorial citation, Markdown link and clean text")
    func citations() {
        let url = URL(string: "https://www.digi24.ro/stiri/actualitate/buget-2027-(oficial)")!
        let article = Article(id: URLCanonicalizer.canonical(url), source: .digi24, title: "Guvernul  a aprobat [bugetul]",
                              summary: "Rezumat scurt.", url: url, imageURL: nil, publishedAt: bucharest(9, 5),
                              category: .politica, rawCategory: nil, isNoise: false)
        #expect(Citation.reference(article, author: "Ion Popescu")
                == "Guvernul a aprobat [bugetul] — Ion Popescu, Digi24 (13.12.2026 09:05) | https://www.digi24.ro/stiri/actualitate/buget-2027-(oficial)")
        #expect(Citation.reference(article, author: nil)
                == "Guvernul a aprobat [bugetul] — Digi24 (13.12.2026 09:05) | https://www.digi24.ro/stiri/actualitate/buget-2027-(oficial)")
        #expect(Citation.reference(article, author: "   ").contains("— Digi24 ("))
        #expect(Citation.markdownLink(article) == "[Guvernul a aprobat \\[bugetul\\]](https://www.digi24.ro/stiri/actualitate/buget-2027-%28oficial%29)")

        let content = ExtractedArticle(title: "Guvernul a aprobat bugetul", author: "Ion Popescu",
                                       blocks: [.paragraph("Primul  paragraf."), .heading("Reacții"), .quote("E un buget bun"),
                                                .listItem("deficit 6%"), .image(url, caption: nil)],
                                       method: .sourceRules)
        let text = Citation.cleanText(article, author: "Ion Popescu", content: content)
        #expect(text == """
        Guvernul a aprobat bugetul
        Ion Popescu, Digi24, 13.12.2026 09:05
        \(url.absoluteString)

        Primul paragraf.

        REACȚII

        „E un buget bun”

        • deficit 6%

        """)
        #expect(Citation.cleanText(article, author: nil, content: nil).hasSuffix("\n\nRezumat scurt.\n"))
    }

    @Test("Markdown export of a saved collection")
    func export() {
        let article = make("Bugetul pe 2027", source: .hotnews, summary: "Ce conține bugetul.", at: bucharest(9), author: "Ana Ionescu")
        let other = make("Ninsori în weekend", source: .agerpres, at: bucharest(10))
        let markdown = MarkdownExporter.collection(title: "Articole salvate",
                                                   entries: [ExportEntry(article: article, author: "Ana Ionescu", date: bucharest(11)),
                                                             ExportEntry(article: other, author: nil)],
                                                   now: bucharest(12))
        #expect(markdown.hasPrefix("# Articole salvate\n\n_Exportat din NewsRo la 13.12.2026 12:00 · 2 articole_\n"))
        #expect(markdown.contains("## Bugetul pe 2027\n\n- **Sursă:** HotNews\n- **Autor:** Ana Ionescu\n- **Data:** 13.12.2026 09:00\n- **Salvat:** 13.12.2026 11:00\n- **Link:** <\(article.url.absoluteString)>\n\n> Ce conține bugetul."))
        #expect(!markdown.contains("**Autor:** \n"))
        #expect(MarkdownExporter.fileName("Briefing 13/12: Seara") == "Briefing 13-12- Seara.md")
    }
}

@Suite("Briefing on the live captures")
struct BriefingFixtureTests {
    @Test("All six outlets: a clean, capped, duplicate-free briefing for 12 Dec 2026")
    func liveBriefing() throws {
        let articles = try NewsSource.allCases.flatMap(Fixture.articles)
        let ranked = RankingEngine().rank(articles: articles, homepageSlugs: try Fixture.homepageSlugs(), now: Fixture.captureDate)
        let day = try #require(CalendarDay(year: 2026, month: 12, day: 12))
        let briefing = DailyBriefingBuilder().build(stories: ranked, day: day, period: .allDay, now: Fixture.captureDate)
        let items = briefing.sections.flatMap(\.items)
        #expect(briefing.sections.count >= 3)
        #expect(items.count >= 12)
        #expect(Set(items.map(\.id)).count == items.count)
        for section in briefing.sections {
            #expect(section.items.count <= (section.domain == .altele ? 4 : 6))
        }
        for item in items {
            #expect(!SoftNewsClassifier.isSoft(item.article), "\(item.headline)")
            #expect(day.contains(item.publishedAt))
            #expect(!item.headline.isEmpty && item.headline == HeadlineCleaner.collapse(item.headline))
        }
        // Cross-source stories lead their sections.
        let multi = items.filter { $0.sourceCount > 1 }
        #expect(!multi.isEmpty)
        #expect(!items.contains { $0.article.url.path().contains("/sport") && BriefingDomain.classify($0.article) != .altele })
        try? briefing.markdown().write(toFile: NSTemporaryDirectory() + "briefing-fixture.md", atomically: true, encoding: .utf8)
    }
}
