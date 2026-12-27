import Foundation
import Testing
@testable import StiriCore

private let day = CalendarDay(year: 2023, month: 2, day: 15)!
/// Long after `day`: nothing may depend on it.
private let now = bucharest(2026, 12, 22, 9, 30)

/// A Bucharest wall-clock time.
private func bucharest(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = CalendarDay.timeZone
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
}

private func at(_ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date { bucharest(2023, 2, 15, hour, minute, second) }

private func make(_ title: String, _ source: NewsSource, _ date: Date, category: NewsCategory = .actualitate, summary: String = "",
                  author: String? = nil, noise: Bool = false, precision: DatePrecision = .second) -> Article {
    let slug = RomanianText.normalize(title).split(separator: " ").joined(separator: "-")
    let host = source.isCustom ? "custom.example" : "www.\(source.rawValue).ro"
    let url = URL(string: "https://\(host)/stiri/\(slug)")!
    return Article(id: URLCanonicalizer.canonical(url), source: source, title: title, summary: summary, url: url, imageURL: nil,
                   publishedAt: date, category: category, rawCategory: nil, isNoise: noise, author: author, datePrecision: precision)
}

/// Ranks like the app does for a past day, then builds.
private func briefing(_ articles: [Article], _ period: BriefingPeriod = .allDay, only: Set<String>? = nil,
                      available: [NewsSource] = NewsSource.builtIn, hideClickbait: Bool = false) -> DailyBriefing {
    DailyBriefingBuilder().build(stories: DateEdition.rank(articles, on: day, now: now), targetDate: at(17), period: period,
                                 selectedSourceIDs: only, availableSources: available, hideClickbait: hideClickbait, now: now)
}

private func headlines(_ briefing: DailyBriefing) -> Set<String> { Set(briefing.sections.flatMap(\.items).map(\.headline)) }

@Suite("Briefing for a past day")
struct BriefingHistoricalDayTests {
    private let articles = [
        make("Cutremur puternic în județul Gorj", .digi24, at(0)),
        make("Guvernul discută legea pensiilor", .hotnews, at(12, 59, 59), category: .politica),
        make("Tren blocat lângă Predeal", .observator, at(13)),
        make("Ninsori abundente în Harghita", .agerpres, at(23, 59, 59)),
        make("Incendiu stins la Constanța", .protv, bucharest(2023, 2, 14, 23, 59, 59)),
        make("Festival anulat la Timișoara", .kanald, bucharest(2023, 2, 16, 0)),
    ]

    @Test("Windows are cut on the chosen day in Bucharest, to the second")
    func windows() {
        let morning: Set = ["Cutremur puternic în județul Gorj", "Guvernul discută legea pensiilor"]
        let evening: Set = ["Tren blocat lângă Predeal", "Ninsori abundente în Harghita"]
        #expect(headlines(briefing(articles, .morning)) == morning)
        #expect(headlines(briefing(articles, .evening)) == evening)
        #expect(headlines(briefing(articles, .allDay)) == morning.union(evening))
    }

    @Test("The builder itself drops other days, without relying on the ranking step")
    func builderFiltersDay() {
        let result = DailyBriefingBuilder().build(stories: articles.map(RankedStory.init(article:)), targetDate: at(8), period: .allDay,
                                                  availableSources: NewsSource.builtIn, now: now)
        #expect(result.day == day)
        #expect(result.storyCount == 4)
        #expect(result.articleCounts == [.digi24: 1, .hotnews: 1, .observator: 1, .agerpres: 1])
    }

    @Test("Any moment of the target day names the same day, also around UTC midnight")
    func targetDate() {
        for moment in [at(0), at(1, 30), at(23, 59, 59)] {
            let result = DailyBriefingBuilder().build(stories: [], targetDate: moment, period: .allDay, now: now)
            #expect(result.day == day)
        }
    }

    @Test("A 23-hour day (clocks forward) still splits at 13:00 local time")
    func daylightSaving() {
        let spring = CalendarDay(year: 2023, month: 3, day: 26)!
        let morning = BriefingPeriod.morning.window(on: spring), evening = BriefingPeriod.evening.window(on: spring)
        #expect(morning.upperBound == bucharest(2023, 3, 26, 13))
        #expect(morning.upperBound.timeIntervalSince(morning.lowerBound) == TimeInterval(12 * 3600))
        #expect(evening.upperBound == bucharest(2023, 3, 27, 0))
    }

    @Test("Stories of a past day keep a recency score measured from the end of that day")
    func recencyDoesNotDecay() throws {
        let stories = DateEdition.rank(articles, on: day, now: now)
        let latest = try #require(stories.first { $0.lead.source == .agerpres })
        let earliest = try #require(stories.first { $0.lead.source == .digi24 })
        #expect(latest.breakdown.recency > 3.9)
        #expect(earliest.breakdown.recency > 0)
        #expect(latest.breakdown.recency > earliest.breakdown.recency)
    }

    @Test("Advertorials and soft news are neither listed nor counted; clickbait only on request")
    func exclusions() {
        let list = [
            make("Podul de la Brăila, inspectat", .digi24, at(9)),
            make("(P) Credite avantajoase", .digi24, at(9), noise: true),
            make("Horoscop: zodiile norocoase", .kanald, at(9)),
            make("Un gest IREAL pe stadion", .protv, at(10)),
        ]
        let open = briefing(list), strict = briefing(list, hideClickbait: true)
        #expect(open.articleCounts == [.digi24: 1, .protv: 1])
        #expect(open.storyCount == 2)
        #expect(strict.articleCounts == [.digi24: 1])
        #expect(headlines(strict) == ["Podul de la Brăila, inspectat"])
    }

    @Test("Sections follow the editorial domains")
    func domains() {
        let list = [
            make("Meci decisiv pentru Rapid", .digi24, at(9), category: .sport),
            make("Telescop nou la Cluj", .digi24, at(9), category: .techStiinta),
            make("Simulare la matematică", .digi24, at(9), category: .educatie),
            make("Vaccin nou disponibil", .digi24, at(9), category: .sanatate),
            make("Summit la Viena", .digi24, at(9), category: .extern),
            make("Copac prăbușit la Buzău", .digi24, at(9)),
            make("Dobânzi mai mici", .digi24, at(9), category: .economie),
            make("Vot final la Senat", .digi24, at(9), category: .politica),
        ]
        #expect(briefing(list).sections.map(\.domain.title)
            == ["Politică", "Economie", "Actualitate", "Extern", "Sănătate", "Educație", "Tech & Știință", "Sport"])
    }
}

@Suite("Briefing sources")
struct BriefingSourceTests {
    /// Registered but disabled, so parallel suites never see it in `NewsSource.allCases`.
    private let custom: NewsSource = {
        let site = URL(string: "https://custom.example/")!
        let source = CustomSource(id: "custom:briefing-test-\(UUID().uuidString.prefix(6).lowercased())", name: "G4 Știri.ro",
                                  feedURL: URL(string: "https://custom.example/feed")!, siteURL: site, isWordPress: false, isEnabled: false)
        CustomSourceRegistry.shared.upsert(source)
        return source.source
    }()
    private var available: [NewsSource] { NewsSource.builtIn + [custom] }

    private var articles: [Article] {
        [
            make("Guvernul a aprobat bugetul pe 2023 după ședința de miercuri", .digi24, at(10), category: .politica),
            make("Bugetul pe 2023, aprobat de Guvern în ședința de miercuri", .hotnews, at(10, 20), category: .politica),
            make("Accident grav pe autostrada A2", .observator, at(11)),
            make("Consiliul Local Cluj mută piața", custom, at(12)),
        ]
    }

    @Test("nil means every available outlet; stories covered twice show both")
    func allSources() throws {
        let result = briefing(articles, available: available)
        #expect(result.scope.isAll)
        #expect(result.storyCount == 3)
        let budget = try #require(result.sections.first { $0.domain == .politica }?.items.first)
        #expect(Set(budget.sources) == [.digi24, .hotnews])
    }

    @Test("A single built-in outlet: its own article, time and no other logos")
    func singleBuiltIn() throws {
        let result = briefing(articles, only: ["hotnews"], available: available)
        let item = try #require(result.sections.flatMap(\.items).first)
        #expect(result.storyCount == 1)
        #expect(item.article.source == .hotnews)
        #expect(item.sources == [.hotnews])
        #expect(item.clock == "10:20")
        // Chips keep showing what the other outlets have.
        #expect(result.articleCounts == [.digi24: 1, .hotnews: 1, .observator: 1, custom: 1])
    }

    @Test("A single custom RSS outlet")
    func singleCustom() {
        let result = briefing(articles, only: [custom.rawValue], available: available)
        #expect(result.sections.flatMap(\.items).map(\.article.source) == [custom])
        #expect(result.subtitle == "G4 Știri.ro · Toată ziua · 1 știre")
    }

    @Test("A subset of outlets")
    func subset() {
        let result = briefing(articles, only: ["digi24", "observator"], available: available)
        #expect(Set(result.sections.flatMap(\.items).flatMap(\.sources)) == [.digi24, .observator])
        #expect(result.storyCount == 2)
    }

    @Test("A disabled outlet never shows, even inside a shared story")
    func disabledOutlet() {
        let result = briefing(articles, available: [.hotnews, .observator])
        #expect(Set(result.sections.flatMap(\.items).flatMap(\.sources)) == [.hotnews, .observator])
        #expect(result.articleCounts[.digi24] == nil)
    }

    @Test("Chips: Toate → one outlet → several → back to Toate")
    func chipTransitions() {
        let outlets = NewsSource.builtIn
        var selection = BriefingSourceSelection.all
        #expect(selection.isAll && !selection.isPicked(.observator))
        #expect(selection.sources(in: outlets) == outlets)

        selection.click(.observator)
        #expect(selection.sources(in: outlets) == [.observator])
        selection.toggle(.digi24, available: outlets)
        #expect(selection.sources(in: outlets) == [.digi24, .observator])
        selection.toggle(.observator, available: outlets)
        #expect(selection.sources(in: outlets) == [.digi24])
        selection.toggle(.digi24, available: outlets)
        #expect(selection.isAll)

        selection.click(.protv)
        selection.click(.hotnews)
        #expect(selection.sources(in: outlets) == [.hotnews])
        selection.click(.hotnews)
        #expect(selection.isAll)

        selection.toggle(.kanald, available: outlets)
        selection.toggle(.agerpres, available: outlets)
        selection.selectOnly(.agerpres)
        #expect(selection.sources(in: outlets) == [.agerpres])
        selection.reset()
        #expect(selection.isAll)
    }

    @Test("Picking every outlet one by one is Toate; removed outlets fall out of the selection")
    func normalization() {
        let outlets = NewsSource.builtIn
        var selection = BriefingSourceSelection.all
        for source in outlets { selection.toggle(source, available: outlets) }
        #expect(selection.isAll)

        let picked = BriefingSourceSelection(sourceIDs: ["digi24", custom.rawValue])
        #expect(picked.normalized(for: outlets).sourceIDs == ["digi24"])
        #expect(BriefingSourceSelection(sourceIDs: [custom.rawValue]).normalized(for: outlets).isAll)
        #expect(BriefingSourceSelection(sourceIDs: []).isAll)
    }
}

@Suite("Briefing titles, Markdown and file names")
struct BriefingExportTests {
    private let articles = [
        make("Ședință de Guvern despre energie", .observator, at(9, 5), category: .politica,
             summary: "Miniștrii au discutat noul plan energetic timp de trei ore.", author: "Ana Ionescu"),
        make("Drum închis la Sinaia", .agerpres, at(12), precision: .day),
    ]

    @Test("One outlet on a past morning")
    func single() {
        let result = briefing(articles, .morning, only: ["observator"])
        #expect(result.dateTitle(now: now) == "15 Februarie 2023")
        #expect(result.subtitle == "Observator · Dimineața · 1 știre")
        #expect(result.exportName == "NewsRO-Briefing-2023-02-15-Observator")
        let markdown = result.markdown()
        #expect(markdown.hasPrefix("# Briefing NewsRO — 15 Februarie 2023 (Dimineața · Observator)\n"))
        #expect(markdown.contains("_Generat local la 22.12.2026 09:30 · 1 știre_"))
        #expect(markdown.contains("## Politică\n"))
        #expect(markdown.contains("- **Ședință de Guvern despre energie** — Miniștrii au discutat noul plan energetic timp de trei ore.\n"
            + "  Observator · Ana Ionescu · 09:05 · [link](\(articles[0].url.absoluteString))"))
    }

    @Test("Several outlets, today")
    func multiple() {
        let today = DailyBriefing(day: CalendarDay(containing: now), period: .allDay,
                                  scope: BriefingScope(selection: BriefingSourceSelection(sourceIDs: ["hotnews", "digi24"]), available: NewsSource.builtIn))
        #expect(today.dateTitle(now: now) == "Astăzi, 22 Decembrie")
        #expect(today.markdown().hasPrefix("# Briefing NewsRO — 22 Decembrie 2026 (Toată ziua · Digi24, HotNews)\n"))
        #expect(today.exportName == "NewsRO-Briefing-2026-12-22-Digi24-HotNews")
        #expect(today.subtitle == "Digi24, HotNews · Toată ziua · 0 subiecte")
    }

    @Test("All outlets")
    func all() {
        let result = briefing(articles, .evening)
        // The story of which only the day is known may be from the evening too.
        #expect(headlines(result) == ["Drum închis la Sinaia"])
        #expect(result.subtitle == "Toate sursele (6) · Seara · 1 subiect")
        #expect(result.exportName == "NewsRO-Briefing-2023-02-15-Toate")
        #expect(result.markdown().hasPrefix("# Briefing NewsRO — 15 Februarie 2023 (Seara · Toate sursele)\n"))
    }

    @Test("File names are plain ASCII and stay short")
    func fileNames() {
        func name(_ ids: Set<String>) -> String {
            BriefingScope(selection: BriefingSourceSelection(sourceIDs: ids), available: NewsSource.builtIn).fileComponent
        }
        #expect(name(["protv"]) == "Stirile-ProTV")
        #expect(name(["kanald", "agerpres"]) == "Agerpres-Kanal-D")
        #expect(name(["digi24", "protv", "observator", "agerpres"]) == "4-surse")
    }

    @Test("A day-only date is never printed as a time")
    func unknownTime() throws {
        let result = briefing(articles, only: ["agerpres"])
        #expect(try #require(result.sections.first?.items.first).clock == nil)
        #expect(result.markdown().contains("Agerpres · fără oră exactă · [link]"))
        #expect(!result.markdown().contains("12:00"))
    }
}

@Suite("Briefing day cache")
struct BriefingDayCacheTests {
    @Test("Only outlets without an answer are fetched when the selection grows")
    func missingSources() {
        var cache = BriefingDayCache()
        #expect(cache.missingSources(on: day, from: [.observator]) == [.observator])
        cache.update(day) { $0.statuses[.observator] = .found(9) }
        #expect(cache.missingSources(on: day, from: [.observator]).isEmpty)
        cache.update(day) { $0.statuses[.digi24] = .failed }
        // A failed outlet waits for „Reîncearcă" instead of being asked on every click.
        #expect(cache.missingSources(on: day, from: NewsSource.builtIn) == [.protv, .agerpres, .kanald, .hotnews])
        #expect(cache.missingSources(on: day.adding(days: 1), from: [.observator]) == [.observator])
    }

    @Test("The least recently used day leaves first; deep idle keeps only the day on screen")
    func eviction() {
        var cache = BriefingDayCache(capacity: 3)
        let days = (0..<4).map { day.adding(days: $0) }
        for item in days.prefix(3) { cache.update(item) { $0.hasLocalArticles = true } }
        cache.update(days[0]) { _ in }
        cache.update(days[3]) { _ in }
        #expect(cache.cachedDays == [days[2], days[0], days[3]])
        #expect(cache.day(days[1]) == nil)
        cache.removeAll(except: days[0])
        #expect(cache.cachedDays == [days[0]])
        cache.removeAll()
        #expect(cache.day(days[0]) == nil)
    }

    @Test("Batches merge without duplicates; a page read patches the line in place")
    func mergeAndPatch() throws {
        var entry = BriefingDayCache.Day()
        let first = make("Pod nou peste Dunăre", .digi24, at(12), precision: .day)
        entry.add([first])
        entry.add([first, make("Școli închise la Iași", .protv, at(9))])
        #expect(entry.articles.count == 2)
        #expect(entry.needsRanking)
        entry.stories = DateEdition.rank(entry.articles, on: day, now: now)
        entry.needsRanking = false
        entry.add([first])
        #expect(!entry.needsRanking)
        entry.patch([first.id: first.withVerifiedDate(at(18, 40), precision: .minute).withAuthor("Ion Popescu")])
        let line = try #require(entry.stories.first { $0.lead.id == first.id }?.lead)
        #expect(line.publishedAt == at(18, 40))
        #expect(line.author == "Ion Popescu")
        // The exact time moved it from morning to evening.
        let evening = DailyBriefingBuilder().build(stories: entry.stories, targetDate: day.start, period: .evening,
                                                   availableSources: NewsSource.builtIn, now: now)
        #expect(evening.sections.flatMap(\.items).map(\.id) == [first.id])
    }

    @Test("One outlet on a past day asks only that outlet's archive")
    func singleOutletFetch() async {
        let stub = RouteStub { _ in nil }
        let result = await DateArchiveService(client: stub).articles(on: day, sources: [.hotnews], now: now)
        #expect(Set(result.statuses.keys) == [.hotnews])
        #expect(stub.requestCount > 0)
        #expect(stub.requests(containing: "hotnews.ro").count == stub.requestCount)
    }
}
