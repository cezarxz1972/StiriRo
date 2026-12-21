import Foundation
import Testing
@testable import StiriCore

@Suite("Romanian stemmer")
struct RomanianStemmerTests {
    @Test("Every form of a word has the same stem", arguments: [
        (["guvern", "guvernul", "guvernului", "Guvernul"], "guvern"),
        (["președintele", "președintelui", "președinte", "președinții", "preşedintele"], "presedint"),
        (["spital", "spitalul", "spitalele", "spitalelor", "spitale"], "spital"),
        (["explozie", "explozia", "explozii", "exploziile", "exploziilor"], "exploz"),
        (["fabrică", "fabrica", "fabrici", "fabricile", "fabricilor"], "fabric"),
        (["accident", "accidentul", "accidente", "accidentelor"], "accident"),
        (["incendiu", "incendiul", "incendiului", "incendii", "incendiile"], "incend"),
        (["pensie", "pensii", "pensiile", "pensiilor"], "pens"),
        (["drum", "drumul", "drumuri", "drumurile", "drumurilor"], "drum"),
        (["măsură", "măsuri", "măsurile", "măsurilor"], "masur"),
        (["școală", "școli", "școlile", "școlilor"], "scol"),
        (["aprobat", "aprobă", "aprobarea", "aprobate"], "aprob"),
        (["arestat", "arestați", "arestarea", "arestată"], "arest"),
        (["lege", "legea", "legii", "legile"], "leg"),
        (["Moldova", "Moldovei"], "moldov"),
        (["leu", "lei", "leilor", "RON"], "lei"),
        (["euro", "EUR"], "euro"),
    ])
    func forms(words: [String], stem: String) {
        for word in words { #expect(RomanianStemmer.stem(word) == stem, "\(word)") }
    }

    @Test("Short words and acronyms are never cut")
    func untouched() {
        for acronym in ["BNR", "ANAF", "CCR", "NATO", "MAE", "CSM", "ANM", "SUA", "DNA"] {
            #expect(RomanianStemmer.stem(acronym) == acronym.lowercased())
            #expect(RomanianStemmer.stem(acronym.lowercased()) == acronym.lowercased())
        }
        for word in ["gaz", "tir", "ape", "foc"] { #expect(RomanianStemmer.stem(word) == word) }
        #expect(RomanianStemmer.stem("mandatul") == "mandat")
        #expect(RomanianStemmer.stem("deputații") == "deputat")
    }

    @Test("Different words keep different stems")
    func distinct() {
        for (a, b) in [("minister", "ministru"), ("România", "români"), ("măsuri", "mase"), ("pensii", "pensule"), ("Cluj", "clujeni")] {
            #expect(RomanianStemmer.stem(a) != RomanianStemmer.stem(b), "\(a) / \(b)")
        }
    }
}

@Suite("Editorial clustering")
struct EditorialClusteringTests {
    struct Pair: Sendable, CustomTestStringConvertible {
        var a: String
        var leadA = ""
        var b: String
        var leadB = ""
        var gap = 1.0
        var testDescription: String { "\(a) / \(b)" }
    }

    /// The same event, worded by two news desks.
    static let sameStory: [Pair] = [
        Pair(a: "Președintele Nicușor Dan a promulgat legea pensiilor magistraților",
             b: "Nicușor Dan a semnat decretul: legea privind pensiile magistraților, promulgată"),
        Pair(a: "Cutremur cu magnitudinea 4,2 în Vrancea", b: "Seism de 4,2 grade în zona seismică Vrancea, resimțit la București"),
        Pair(a: "BNR a menținut dobânda de politică monetară la 6,5%", b: "Banca Națională păstrează dobânda-cheie la 6,5%. Ce spune BNR despre inflație"),
        Pair(a: "Incendiu puternic la un depozit de anvelope din Ploiești", b: "Prahova: Foc violent la un depozit din Ploiești. Ard anvelope pe o suprafață mare"),
        Pair(a: "Trei morți după ce un microbuz s-a ciocnit cu un TIR pe DN2, în Buzău",
             b: "Accident cumplit în Buzău: microbuz lovit de un TIR pe DN2. Trei oameni au murit"),
        Pair(a: "Guvernul a aprobat majorarea salariului minim la 4.500 de lei", b: "Salariul minim crește la 4.500 lei. Executivul a adoptat hotărârea"),
        Pair(a: "Simona Halep își anunță retragerea din tenis", b: "Halep se retrage din tenis: „A venit momentul”"),
        Pair(a: "CCR amână decizia privind reforma pensiilor speciale", b: "Curtea Constituțională a amânat pronunțarea pe pensiile speciale. Noul termen CCR"),
        Pair(a: "FCSB a învins CFR Cluj cu 2-1 și urcă pe primul loc", b: "CFR Cluj - FCSB 1-2. Campioana urcă pe locul întâi în Superligă"),
        Pair(a: "Trump amenință UE cu tarife de 50% din ianuarie", b: "Donald Trump anunță tarife vamale de 50% pentru Uniunea Europeană"),
        Pair(a: "Polițist din Iași, reținut pentru luare de mită", b: "Un polițist din Iași a fost reținut după ce ar fi luat mită de la un șofer"),
        Pair(a: "Pasagerii unui avion Wizz Air, blocați 10 ore pe aeroportul Otopeni",
             b: "Haos la Otopeni: 180 de pasageri Wizz Air au așteptat avionul 10 ore"),
        Pair(a: "Fost ministru al Sănătății, trimis în judecată de DNA pentru abuz în serviciu",
             b: "DNA l-a trimis în judecată pe un fost ministru al Sănătății. Acuzația: abuz în serviciu"),
        Pair(a: "Bărbat de 43 de ani, ucis de urs în Harghita", b: "Atac de urs mortal în Harghita. Un bărbat de 43 de ani a murit"),
        Pair(a: "Zelenski: Ucraina acceptă armistițiul propus de SUA", b: "Ucraina este de acord cu armistițiul american, anunță Volodimir Zelenski"),
        Pair(a: "Metroul din Drumul Taberei, oprit după o defecțiune", b: "Circulația metroului, întreruptă în Drumul Taberei din cauza unei defecțiuni tehnice"),
        Pair(a: "Explozie la o fabrică de armament din Serbia", b: "Exploziile de la fabrica de armament din Serbia au rănit zeci de oameni", gap: 16),
        Pair(a: "Preţul gazelor creşte de la 1 ianuarie", leadA: "ANRE a anunţat că tarifele la gaze vor fi majorate cu 12 la sută pentru consumatorii casnici.",
             b: "Gazele se scumpesc de la 1 ianuarie. Anunțul ANRE", leadB: "Consumatorii casnici vor plăti tarife mai mari cu 12% la gaze, potrivit ANRE."),
    ]

    /// Headlines that share words, places or people but tell different stories.
    static let differentStories: [Pair] = [
        Pair(a: "Cod galben de viscol în Moldova și Muntenia", b: "Cod galben de viscol în Moldova și Muntenia", gap: 19),
        Pair(a: "Accident grav la Cluj: doi tineri au murit", b: "Accident grav la Iași: doi tineri au murit"),
        Pair(a: "Un bărbat din Bacău și-a înjunghiat soția", b: "Un bărbat din Constanța și-a înjunghiat vecinul"),
        Pair(a: "Incendiu la un bloc din Craiova, 20 de oameni evacuați", b: "Incendiu la un bloc din Brașov, un copil intoxicat"),
        Pair(a: "Cristiano Ronaldo a marcat de trei ori pentru Al Nassr", b: "Cristiano Ronaldo și-a cumpărat un avion privat"),
        Pair(a: "Președintele Nicușor Dan, vizită oficială la Paris", b: "Nicușor Dan a trimis legea bugetului la reexaminare"),
        Pair(a: "Bărbat de 43 de ani, reținut pentru violență domestică", b: "Bărbat de 27 de ani, reținut pentru trafic de droguri"),
        Pair(a: "Guvernul a aprobat rectificarea bugetară", b: "Guvernul a aprobat strategia pentru energie nucleară"),
        Pair(a: "Prețul benzinei a scăzut la pompă", b: "Prețul apartamentelor a scăzut în marile orașe"),
        Pair(a: "Horoscop 13 decembrie: zodia care primește bani", b: "Horoscop 14 decembrie: zodia care primește vești bune", gap: 15),
        Pair(a: "Curs valutar BNR 12 decembrie: euro, 5,09 lei", b: "Curs valutar BNR 11 decembrie: euro, 5,08 lei", gap: 23),
        Pair(a: "Cutremur în Vrancea, magnitudine 3,1", b: "Cutremur în Turcia, magnitudine 6,1. Clădiri prăbușite"),
        Pair(a: "DNA: Primarul din Slatina, trimis în judecată", b: "DNA: Fost judecător din Timișoara, trimis în judecată"),
        Pair(a: "Ministrul Educației anunță schimbări la Bacalaureat", b: "Ministrul Sănătății anunță schimbări la programul de vaccinare"),
        Pair(a: "Simona Halep revine la turneul de la Cluj", b: "Sorana Cîrstea, eliminată la turneul de la Cluj"),
        Pair(a: "Sărbătoare 13 decembrie: ce sfinți sunt pomeniți în calendarul ortodox",
             b: "Sărbătoare 14 decembrie: ce sfinți sunt pomeniți în calendarul ortodox", gap: 20),
        Pair(a: "Tren deraiat în Spania, 12 răniți", b: "Tren deraiat la Titu, traficul feroviar este blocat"),
        Pair(a: "Un elev a fost bătut într-o școală din Galați", b: "Elevii primesc burse mai mari din semestrul al doilea"),
        Pair(a: "Trump l-a primit pe Netanyahu la Casa Albă", b: "Trump cere scăderea dobânzii de referință"),
    ]

    private static func articles(_ pair: Pair) -> [Article] {
        [Fixture.article(pair.a, source: .digi24, summary: pair.leadA, hoursAgo: 1 + pair.gap, slug: "a"),
         Fixture.article(pair.b, source: .protv, summary: pair.leadB, hoursAgo: 1, slug: "b")]
    }

    private static func score(_ pair: Pair, background: [Article] = []) -> Double {
        let corpus = EditorialClusterEngine.corpus(articles(pair) + background)
        return EditorialClusterEngine.similarity(corpus.documents[0], corpus.documents[1], corpus)
    }

    /// The day's real captures, a month older, so frequencies are those of a real news day.
    private static let background: [Article] = (try? NewsSource.builtIn.flatMap(Fixture.articles).map { article in
        Article(id: "bg-" + article.id, source: article.source, title: article.title, summary: article.summary, url: article.url,
                           imageURL: nil, publishedAt: article.publishedAt.addingTimeInterval(-30 * 24 * 3600), category: article.category,
                rawCategory: article.rawCategory, isNoise: article.isNoise)
    }) ?? []

    private static func areTogether(_ pair: Pair, background: [Article]) -> Bool {
        let own = articles(pair), ids = Set(own.map(\.id))
        return StoryClusterer().cluster(own + background).contains { ids.isSubset(of: Set($0.map(\.id))) }
    }

    @Test("Two outlets, one event", arguments: sameStory)
    func truePositives(pair: Pair) {
        #expect(Self.areTogether(pair, background: Self.background), "score \(Self.score(pair, background: Self.background))")
        #expect(Self.areTogether(pair, background: []), "alone: \(Self.score(pair))")
    }

    @Test("Look-alike headlines about different events", arguments: differentStories)
    func hardNegatives(pair: Pair) {
        #expect(!Self.areTogether(pair, background: Self.background), "score \(Self.score(pair, background: Self.background))")
        #expect(!Self.areTogether(pair, background: []), "alone: \(Self.score(pair))")
    }

    @Test("The further apart, the more alike two articles must be")
    func window() {
        let engine = EditorialClusterEngine()
        let scores = [1.0, 14, 20].compactMap { engine.requiredScore(gap: $0 * 3600) }
        #expect(scores.count == 3)
        #expect(scores == scores.sorted())
        #expect(engine.requiredScore(gap: 40 * 3600) == nil)
        // An evolving story keeps clustering the next morning when the wording is close.
        let evolving = Pair(a: "Explozie la fabrica de armament din Serbia, zeci de răniți", b: "Serbia: zeci de răniți în explozia de la fabrica de armament", gap: 22)
        #expect(Self.areTogether(evolving, background: Self.background))
    }

    @Test("One ambiguous headline does not chain two stories together")
    func noChaining() {
        let articles = [
            Fixture.article("Incendiu la un hotel din Mamaia, turiștii au fost evacuați", source: .digi24, slug: "1"),
            Fixture.article("Hotelul din Mamaia a luat foc: turiști evacuați în noapte", source: .protv, slug: "2"),
            Fixture.article("Incendiu la hotel și percheziții la firme de turism din Constanța", source: .observator, slug: "3"),
            Fixture.article("Percheziții la firme de turism din Constanța, prejudiciu de 2 milioane de euro", source: .hotnews, slug: "4"),
            Fixture.article("Prejudiciu de 2 milioane de euro: percheziții la firme de turism", source: .agerpres, slug: "5"),
        ]
        let clusters = StoryClusterer().cluster(articles)
        #expect(!clusters.contains { cluster in
            cluster.contains { $0.source == .protv } && cluster.contains { $0.source == .agerpres }
        })
    }

    @Test("Clustering is deterministic")
    func deterministic() {
        let first = StoryClusterer().cluster(Self.background).map { Set($0.map(\.id)) }
        let second = StoryClusterer().cluster(Self.background.reversed()).map { Set($0.map(\.id)) }
        #expect(Set(first) == Set(second))
    }

    @Test("400 articles cluster in milliseconds (generous bound: tests run unoptimized)")
    func speed() {
        var articles = Self.background
        while articles.count < 400 { articles += articles.prefix(400 - articles.count).map { $0.shifted("x\(articles.count)") } }
        let clusterer = StoryClusterer()
        _ = clusterer.cluster(articles)
        let elapsed = ContinuousClock().measure { _ = clusterer.cluster(articles) }
        print("400 articles: \(elapsed)")
        #expect(elapsed < .seconds(3))
    }
}

extension Article {
    fileprivate func shifted(_ suffix: String) -> Article {
        Article(id: id + suffix, source: source, title: title, summary: summary, url: url, imageURL: nil,
                publishedAt: publishedAt.addingTimeInterval(-600), category: category,
                rawCategory: rawCategory, isNoise: isNoise)
    }
}
