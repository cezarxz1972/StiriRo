import Foundation

/// Groups the articles in which different outlets cover the same event.
///
/// TF-IDF vectors (headline 2.5×, lead 1×) compared by cosine through an inverted index, with
/// what a Romanian news desk would add: shared names and exact figures pull two articles together;
/// different towns, ages, people or kinds of incident push them apart; recurring rubrics
/// (weather codes, exchange rate, horoscope, church calendar) only match on the same day; and the
/// further apart two articles were published, the more alike they must be. Clusters grow from
/// the strongest pair down, and two groups join only when they agree as groups, so one ambiguous
/// headline cannot chain unrelated stories together.
struct EditorialClusterEngine: Sendable {
    let configuration: RankingConfiguration

    init(configuration: RankingConfiguration = .default) { self.configuration = configuration }

    // MARK: Documents

    struct Term {
        var id: Int32
        var inTitle: Bool
        var isName: Bool
        /// A name of the headline that is neither a place nor an everyday word.
        var isSubject = false
        var isCommon = false
        /// Weight in the headline + lead vector, and in the headline-only one.
        var full: Float = 0
        var title: Float = 0
    }

    /// Set of small place numbers.
    struct PlaceSet {
        private var low: UInt64 = 0, high: UInt64 = 0
        var isEmpty: Bool { low | high == 0 }
        mutating func insert(_ place: UInt8) { if place < 64 { low |= 1 << place } else { high |= 1 << (place - 64) } }
        func isDisjoint(with other: PlaceSet) -> Bool { low & other.low == 0 && high & other.high == 0 }
    }

    /// Kinds of incident that exclude each other unless a headline names both.
    struct Incident: OptionSet {
        let rawValue: UInt16
        static let vocabulary: [(word: String, bit: UInt16)] = [
            ("accident", 0), ("accidentat", 0), ("coliziune", 0), ("incendiu", 1), ("foc", 1), ("flacari", 1), ("arde", 1),
            ("explozie", 2), ("deflagratie", 2), ("cutremur", 3), ("seism", 3), ("injunghiat", 4), ("crima", 4), ("ucis", 4), ("omor", 4),
            ("impuscat", 4), ("jaf", 5), ("furt", 5), ("furat", 5), ("talhar", 5), ("viol", 6), ("inecat", 7), ("avalansa", 8),
            ("droguri", 9), ("cocaina", 9), ("inundatii", 10), ("viitura", 10), ("greva", 11), ("protest", 11),
        ]
    }

    /// Recurring pieces that read alike every day.
    enum Rubric: UInt8 { case weather, horoscope, calendar, exchangeRate, lottery, fuel, guide }

    struct Document {
        /// Its terms in `Corpus.terms`, sorted by id.
        var terms = 0..<0
        var hasSubject = false
        var numbers: [(value: Double, unit: Int32)] = []
        var ages: [Double] = []
        var places = PlaceSet()
        var titlePlaces = PlaceSet()
        var incident: Incident = []
        var rubric: Rubric?
        var day = 0
        var titleNorm = 0.0
        var fullNorm = 0.0
        var titleWeight = 0.0
        var hasLead = false
    }

    // MARK: Vocabulary

    private static func stemHash(_ word: String) -> UInt64 {
        var bytes = Array(RomanianText.normalize(word).utf8)
        RomanianStemmer.stem(&bytes)
        return RomanianStemmer.hash(bytes)
    }

    /// Words so frequent in Romanian headlines that sharing them says little, whatever the corpus.
    private static let common: Set<UInt64> = Set("""
        accident persoane persoana politie politist politisti ancheta anchetatori romania romani roman romanesc bucuresti capitala ministru
        ministerul guvern presedinte premier parlament lege proiect decizie masuri masura situatie problema mort ranit victima barbat
        femeie tanar copil om oameni spital judet localitate oras comuna strada masina autoturism sofer pompieri interventie european europa
        tara tari stat autoritati oficial anunt declaratie mesaj an luna saptamana ora lei euro milioane miliarde mii pret bani
        buget lider partid coalitie alegeri tribunal judecator procuror dosar arestat retinut cercetat acuzat incident atac razboi armata
        meci echipa jucator antrenor campionat victorie film vedeta emisiune gest scandal criza risc pericol alerta avertisment
        elev scoala profesor medic pacient companie firma piata economie crestere scadere nivel record mondial international local national
        sfarsit inceput program cale zona casa familie mama tata fiu fiica sot sotie viata lume grav puternic important major urgent special
        castiga pierde cere vrea trebuie ramane incepe continua primeste ofera face devine revine apare raspuns intrebare motiv
        """.split(whereSeparator: \.isWhitespace).map { stemHash(String($0)) })

    /// Towns and counties → county, so "Ploiești" and "Prahova" agree and "Cluj" and "Iași" do not.
    private static let places: [UInt64: UInt8] = {
        let counties: [[String]] = [
            ["alba", "sebes", "aiud", "blaj"], ["arad", "ineu"], ["arges", "pitesti", "mioveni", "campulung"], ["bacau", "onesti", "comanesti"],
            ["bihor", "oradea", "salonta"], ["bistrita", "nasaud"], ["botosani", "dorohoi"], ["brasov", "sinaia", "fagaras", "sacele", "codlea"],
            ["braila"], ["bucuresti", "capitala", "ilfov", "otopeni", "voluntari", "bragadiru"], ["buzau"], ["caras", "resita"], ["calarasi", "oltenita"],
            ["cluj", "napoca", "turda", "floresti", "gherla"], ["constanta", "mangalia", "navodari", "mamaia", "medgidia"], ["covasna", "gheorghe"],
            ["dambovita", "targoviste", "titu"], ["dolj", "craiova", "bailesti"], ["galati", "tecuci"], ["giurgiu"], ["gorj"], ["harghita", "miercurea"],
            ["hunedoara", "deva", "petrosani", "lupeni"], ["ialomita", "slobozia", "urziceni"], ["iasi", "pascani"], ["maramures", "sighet"],
            ["mehedinti", "severin"], ["mures", "reghin", "sighisoara"], ["neamt", "roman"], ["olt", "slatina", "caracal"], ["prahova", "ploiesti", "campina"],
            ["satu"], ["salaj", "zalau"], ["sibiu", "medias"], ["suceava", "falticeni", "radauti"], ["teleorman", "alexandria"],
            ["timis", "timisoara", "lugoj"], ["tulcea"], ["vaslui", "barlad", "husi"], ["valcea", "ramnicu"], ["vrancea", "focsani"],
            // Countries, with the capitals and adjectives headlines use for them.
            ["ucraina", "kiev", "kiiv"], ["rusia", "moscova", "kremlin"], ["turcia", "istanbul", "ankara"], ["spania", "madrid", "barcelona"],
            ["italia", "roma", "milano"], ["franta", "paris"], ["germania", "berlin", "munchen"], ["ungaria", "budapesta"], ["bulgaria", "sofia"],
            ["serbia", "belgrad"], ["polonia", "varsovia"], ["grecia", "atena"], ["israel", "gaza", "ierusalim"], ["iran", "teheran"],
            ["china", "beijing"], ["japonia", "tokyo"], ["india"], ["anglia", "britanie", "londra"], ["austria", "viena"], ["elvetia"],
            ["chisinau"], ["siria"], ["egipt"], ["australia"], ["brazilia"], ["mexic"], ["venezuela"], ["croatia"], ["portugalia", "lisabona"], ["norvegia"], ["danemarca"], ["suedia"], ["olanda"], ["belgia"],
            ["cehia", "praga"], ["slovacia"], ["slovenia"], ["finlanda"], ["irlanda"], ["coreea"], ["liban"], ["irak"], ["canada"],
        ]
        var result: [UInt64: UInt8] = [:]
        for (index, names) in counties.enumerated() { for name in names { result[stemHash(name)] = UInt8(index) } }
        return result
    }()

    private static let incidents: [UInt64: UInt16] = Dictionary(
        Incident.vocabulary.map { (stemHash($0.word), 1 << $0.bit) }, uniquingKeysWith: { a, _ in a })

    /// Words two desks use for the same thing.
    private static let synonyms: [UInt64: UInt64] = Dictionary([
        ("seism", "cutremur"), ("foc", "incendiu"), ("flacari", "incendiu"), ("arde", "incendiu"), ("ard", "incendiu"), ("executiv", "guvern"),
        ("american", "sua"), ("camion", "tir"), ("tren", "feroviar"), ("bolid", "autoturism"), ("masina", "autoturism"), ("automobil", "autoturism"),
        ("scumpeste", "crestere"), ("scumpesc", "crestere"), ("scumpire", "crestere"), ("majorare", "crestere"),
        ("ieftineste", "scadere"), ("ieftinire", "scadere"), ("ieftinesc", "scadere"), ("incarcerat", "arestat"), ("politai", "politist"),
        ("agent", "politist"), ("uniunea", "ue"), ("prezident", "presedinte"),
    ].map { (stemHash($0.0), stemHash($0.1)) }, uniquingKeysWith: { a, _ in a })

    private static let ageUnit = stemHash("ani")
    private static let months: Set<UInt64> = Set(["ianuarie", "februarie", "martie", "aprilie", "iunie", "iulie", "august", "septembrie",
                                                  "octombrie", "noiembrie", "decembrie"].map(RomanianStemmer.hash))

    /// Words without which a headline cannot be a rubric: the phrase check runs only for these.
    private static let rubricWords: Set<UInt64> = Set([
        "horoscop", "zodie", "zodia", "zodiile", "zodiac", "curs", "cursul", "loto", "loterie", "loteria", "loteriei", "numerele", "joker", "calendar",
        "calendarul", "sarbatoare", "sarbatori", "cruce", "sfant", "sfantul", "sfinti", "pret", "pretul", "preturi", "cod", "vremea", "prognoza", "meteo",
        "avertizare", "alerta", "program", "programul", "jurnalul", "revista",
    ].map(stemHash))

    static func rubric(title: String) -> Rubric? {
        let text = Array((" " + RomanianText.normalize(title) + " ").utf8)
        // Phrases at a word start ("zodi" finds "zodiile").
        func has(_ phrases: String...) -> Bool {
            text.indices.contains { start in
                text[start] == 0x20 && phrases.contains { text[(start + 1)...].starts(with: $0.utf8) }
            }
        }
        if has("horoscop", "zodi") { return .horoscope }
        if has("curs valutar", "curs bnr", "cursul bnr", "cursul valutar", "cursul euro", "curs euro") { return .exchangeRate }
        if has("loto ", "loteri", "numerele castigatoare", "joker ") { return .lottery }
        if has("calendar ortodox", "calendar crestin", "sarbatoare ", "cruce rosie", "sfantul zilei", "ce sfant") { return .calendar }
        if has("pretul carburantilor", "pret carburanti", "preturi carburanti", "pretul benzinei", "pretul motorinei") { return .fuel }
        if has("cod galben", "cod portocaliu", "cod rosu", "vremea ", "prognoza meteo", "prognoza anm", "meteo ", "avertizare meteo", "alerta meteo",
               "avertizari meteo", "cum va fi vremea") { return .weather }
        if has("program tv", "stirile zilei", "jurnalul de stiri", "revista presei") { return .guide }
        return nil
    }

    // MARK: Corpus

    /// All documents with their weights and the inverted index. Terms sit in one flat array, so
    /// comparing two articles is a merge over contiguous memory.
    struct Corpus {
        var documents: [Document] = []
        var terms: ContiguousArray<Term> = []
        var idf: [Double] = []
        /// Per term: a word that says little on its own; a town, county or country.
        var isCommon: [Bool] = []
        var isPlace: [Bool] = []
        /// Document frequency per term.
        var frequency: [Int32] = []
    }

    /// Words of the lead that are read.
    static let leadWords = 45

    static func corpus(_ articles: [Article], titlesOnly: Bool = false) -> Corpus {
        var corpus = Corpus()
        corpus.documents.reserveCapacity(articles.count)
        var ids: [UInt64: Int32] = [:]
        ids.reserveCapacity(articles.count * 24)
        var df: [Int32] = []
        /// Written as a name somewhere inside a sentence.
        var isNameSomewhere: [Bool] = []
        var ambiguous: [(document: Int, term: Int32)] = []
        let bucharest = CalendarDay.calendar

        /// What the tables say about each term, looked up once per distinct word.
        var place: [UInt8] = [], incident: [UInt16] = [], isRubricWord: [Bool] = []
        let unplaced = UInt8.max

        func intern(_ word: UInt64) -> Int32 {
            if let id = ids[word] { return id }
            let hash = synonyms[word] ?? word
            if hash != word, let id = ids[hash] {
                ids[word] = id
                return id
            }
            let id = Int32(df.count)
            ids[word] = id
            ids[hash] = id
            place.append(places[hash] ?? unplaced)
            incident.append(incidents[hash] ?? 0)
            isRubricWord.append(rubricWords.contains(hash))
            df.append(0)
            isNameSomewhere.append(false)
            corpus.isCommon.append(common.contains(hash))
            corpus.isPlace.append(place[Int(id)] != unplaced)
            return id
        }

        for (position, article) in articles.enumerated() {
            var document = Document()
            var mayBeRubric = false
            var terms: [Term] = []
            terms.reserveCapacity(48)
            func read(_ text: String, inTitle: Bool, limit: Int) {
                var lastNumber: Double?
                /// A sentence-initial capital waiting for its neighbour ("Cristiano" + "Ronaldo").
                var pending: (index: Int, position: Int)?
                HeadlineTokenizer.scan(text, limit: limit) { token in
                    if let number = token.number {
                        // Years say nothing about which event it is.
                        let isYear = number >= 1900 && number < 2100 && number == number.rounded()
                        lastNumber = isYear ? nil : number
                        if titlesOnly { terms.append(Term(id: intern(token.id), inTitle: inTitle, isName: false)) }
                        return
                    }
                    let id = intern(token.id)
                    if let number = lastNumber {
                        lastNumber = nil
                        if token.id == ageUnit {
                            if number >= 1, number <= 110 { document.ages.append(number) }
                        } else if !months.contains(token.id) {
                            document.numbers.append((number, id))
                        }
                    }
                    if token.isName { isNameSomewhere[Int(id)] = true }
                    if token.isName, let pending, pending.position + 1 == token.position { terms[pending.index].isName = true }
                    pending = token.isAmbiguousName ? (terms.count, token.position) : nil
                    if token.isAmbiguousName { ambiguous.append((position, id)) }
                    let county = place[Int(id)]
                    if county != unplaced, token.isName || token.isAmbiguousName {
                        document.places.insert(county)
                        if inTitle { document.titlePlaces.insert(county) }
                    }
                    if inTitle, isRubricWord[Int(id)] { mayBeRubric = true }
                    if inTitle { document.incident.insert(Incident(rawValue: incident[Int(id)])) }
                    terms.append(Term(id: id, inTitle: inTitle, isName: token.isName))
                }
            }
            read(article.title, inTitle: true, limit: 40)
            if !titlesOnly {
                document.hasLead = article.summary.utf8.count > 30
                read(article.summary, inTitle: false, limit: leadWords)
                document.rubric = mayBeRubric ? rubric(title: article.title) : nil
                if document.rubric != nil {
                    document.day = Int(article.publishedAt.timeIntervalSince1970
                        + Double(bucharest.timeZone.secondsFromGMT(for: article.publishedAt))) / 86_400
                }
            }
            // One entry per term, sorted by id for merge joins.
            terms.sort { $0.id < $1.id }
            let start = corpus.terms.count
            for term in terms {
                let last = corpus.terms.count - 1
                if last >= start, corpus.terms[last].id == term.id {
                    corpus.terms[last].inTitle = corpus.terms[last].inTitle || term.inTitle
                    corpus.terms[last].isName = corpus.terms[last].isName || term.isName
                } else {
                    corpus.terms.append(term)
                    df[Int(term.id)] += 1
                }
            }
            document.terms = start..<corpus.terms.count
            corpus.documents.append(document)
        }
        // "Meloni ajunge la București": a sentence-initial capital is a name when the word is one elsewhere.
        for (document, id) in ambiguous where isNameSomewhere[Int(id)] {
            if let index = corpus.documents[document].terms.first(where: { corpus.terms[$0].id == id }) { corpus.terms[index].isName = true }
        }

        // A handful of articles is no corpus: frequencies are read as if from a few hundred.
        let n = Double(max(articles.count, 250))
        corpus.idf = df.indices.map { index in
            let value = log((n + 1) / (Double(df[index]) + 0.5))
            return max(0.1, corpus.isCommon[index] ? value * 0.35 : value)
        }
        corpus.frequency = df
        for position in corpus.documents.indices {
            var title = 0.0, full = 0.0, sum = 0.0
            for index in corpus.documents[position].terms {
                let term = corpus.terms[index], id = Int(term.id)
                let own = corpus.idf[id] * (term.isName ? 1.2 : 1)
                let weight = own * (term.inTitle ? 2.5 : 1)
                corpus.terms[index].title = Float(own)
                corpus.terms[index].full = Float(weight)
                corpus.terms[index].isCommon = corpus.isCommon[id]
                full += weight * weight
                guard term.inTitle else { continue }
                title += own * own
                sum += own
                if term.isName, !corpus.isCommon[id], !corpus.isPlace[id] {
                    corpus.terms[index].isSubject = true
                    corpus.documents[position].hasSubject = true
                }
            }
            corpus.documents[position].titleNorm = title.squareRoot()
            corpus.documents[position].fullNorm = full.squareRoot()
            corpus.documents[position].titleWeight = sum
        }
        return corpus
    }

    // MARK: Similarity

    /// How surely two articles cover the same event, about 0…1.
    static func similarity(_ a: Document, _ b: Document, _ corpus: Corpus) -> Double {
        corpus.terms.withUnsafeBufferPointer { similarity(a, b, $0) }
    }

    static func similarity(_ a: Document, _ b: Document, _ terms: UnsafeBufferPointer<Term>) -> Double {
        var titleDot: Float = 0, fullDot: Float = 0, crossAB: Float = 0, crossBA: Float = 0
        /// Distinctive shared words that are not names; shared names.
        var topics = 0, names = 0, sharedTitle = 0
        var sharesSubject = false
        var i = a.terms.lowerBound, j = b.terms.lowerBound
        let endA = a.terms.upperBound, endB = b.terms.upperBound
        while i < endA, j < endB {
            let x = terms[i], y = terms[j]
            if x.id < y.id { i += 1; continue }
            if x.id > y.id { j += 1; continue }
            i += 1
            j += 1
            fullDot += x.full * y.full
            let own = x.title * y.title
            if x.inTitle, y.inTitle {
                titleDot += own
                sharedTitle += 1
            }
            if x.inTitle { crossAB += own }
            if y.inTitle { crossBA += own }
            if x.isSubject || y.isSubject { sharesSubject = true }
            guard x.inTitle || y.inTitle, !x.isCommon else { continue }
            if x.isName || y.isName { names += 1 } else { topics += 1 }
        }
        guard fullDot > 0 else { return 0 }
        let title = Double(titleDot) / max(a.titleNorm * b.titleNorm, 0.001)
        let full = Double(fullDot) / max(a.fullNorm * b.fullNorm, 0.001)
        // A headline found inside the other article's headline + lead.
        let cross = max(b.hasLead ? Double(crossAB) / max(a.titleNorm * a.titleNorm, 0.001) : 0,
                        a.hasLead ? Double(crossBA) / max(b.titleNorm * b.titleNorm, 0.001) : 0)
        var score = 0.5 * title + 0.35 * full + 0.15 * min(1, cross)
        if !a.hasLead || !b.hasLead { score = max(score, 0.7 * title + 0.3 * min(1, cross), 0.9 * title) }

        // Names and exact figures.
        if names >= 1, topics >= 1 { score += min(0.12, 0.04 * Double(names)) }
        let sharedNumbers = a.numbers.isEmpty || b.numbers.isEmpty ? 0 : a.numbers.count { x in b.numbers.contains { $0.value == x.value && ($0.unit == x.unit || x.value >= 10) } }
        if sharedNumbers > 0, topics + names >= 1 { score += min(0.12, 0.06 * Double(sharedNumbers)) }
        let sharesAge = a.ages.contains { b.ages.contains($0) }
        if sharesAge { score += 0.05 }

        // The same person in the news twice is not one story.
        if topics == 0 { score *= names >= 3 ? 0.8 : 0.55 }
        // One shared word in a headline is a coincidence unless the leads agree.
        if sharedTitle <= 1, full < 0.35 { score *= 0.75 }

        // Contradictions.
        if !a.titlePlaces.isEmpty, !b.titlePlaces.isEmpty, a.titlePlaces.isDisjoint(with: b.titlePlaces) {
            score *= a.titlePlaces.isDisjoint(with: b.places) && b.titlePlaces.isDisjoint(with: a.places) ? 0.45 : 0.8
        } else if !a.places.isEmpty, !b.places.isEmpty, a.places.isDisjoint(with: b.places) {
            score *= 0.6
        }
        if !a.ages.isEmpty, !b.ages.isEmpty, !sharesAge { score *= 0.6 }
        if !a.incident.isEmpty, !b.incident.isEmpty, a.incident.isDisjoint(with: b.incident) { score *= 0.55 }
        // Both headlines name someone (or some body), and neither name appears in the other article.
        if a.hasSubject, b.hasSubject, !sharesSubject { score *= 0.72 }
        if a.rubric != b.rubric, a.rubric != nil, b.rubric != nil { score *= 0.3 }
        return score
    }

    /// The score two articles need, by the time between them; nil when they are too far apart.
    func requiredScore(gap: TimeInterval) -> Double? {
        guard gap <= configuration.clusterWindow else { return nil }
        let hours = gap / 3600
        if hours <= 12 { return configuration.clusterThreshold }
        if hours <= 18 { return configuration.clusterThreshold + 0.05 }
        return configuration.clusterThreshold + 0.17
    }

    /// Daily rubrics match only within one Bucharest day and half a day of each other.
    private static func isRubricMatch(_ a: Document, _ b: Document, gap: TimeInterval) -> Bool {
        guard a.rubric != nil || b.rubric != nil else { return true }
        // A rubric against an ordinary story is judged by its words alone.
        guard a.rubric != nil, b.rubric != nil else { return gap <= 12 * 3600 }
        return a.day == b.day && gap <= 12 * 3600
    }

    // MARK: Clustering

    /// Index groups of `articles` (already deduplicated); articles alone in their story included.
    func groups(_ articles: [Article]) -> [[Int]] {
        // Oldest first, so an article only looks back at the ones before it.
        let order = articles.indices.sorted { articles[$0].publishedAt < articles[$1].publishedAt }
        let sorted = order.map { articles[$0] }
        let corpus = Self.corpus(sorted)
        let times = sorted.map(\.publishedAt.timeIntervalSince1970)
        // Outlets as small numbers: comparing ids as strings for every pair would dominate.
        var outletNumbers: [NewsSource: Int] = [:]
        let sources = sorted.map { article in
            if let number = outletNumbers[article.source] { return number }
            outletNumbers[article.source] = outletNumbers.count
            return outletNumbers.count - 1
        }

        struct Edge { var a: Int32, b: Int32, score: Double }
        var edges: [Edge] = []
        var partial = [Float](repeating: 0, count: sorted.count)
        var touched: [Int32] = []
        // Words in a large share of the articles never nominate a pair on their own.
        let ubiquitous = Int32(max(40, sorted.count / 8))
        // Inverted index of the articles already passed (they are the only possible partners):
        // linked lists through one entry per term occurrence.
        var newest = [Int32](repeating: -1, count: corpus.idf.count)
        var previous = ContiguousArray<Int32>(repeating: -1, count: corpus.terms.count)
        var owner = ContiguousArray<Int32>(repeating: 0, count: corpus.terms.count)
        var windowStart = 0
        corpus.terms.withUnsafeBufferPointer { terms in
            for current in sorted.indices {
                while times[current] - times[windowStart] > configuration.clusterWindow { windowStart += 1 }
                guard !sorted[current].isNoise else { continue }
                let document = corpus.documents[current]
                for index in document.terms {
                    let term = terms[index]
                    guard corpus.frequency[Int(term.id)] > 1, corpus.frequency[Int(term.id)] <= ubiquitous else { continue }
                    var entry = newest[Int(term.id)]
                    while entry >= 0 {
                        let other = owner[Int(entry)]
                        if Int(other) < windowStart { break }
                        if partial[Int(other)] == 0 { touched.append(other) }
                        partial[Int(other)] += term.full * terms[Int(entry)].full
                        entry = previous[Int(entry)]
                    }
                    previous[index] = newest[Int(term.id)]
                    owner[index] = Int32(current)
                    newest[Int(term.id)] = Int32(index)
                }
                for other in touched {
                    let other = Int(other)
                    let cosine = Double(partial[other]) / max(document.fullNorm * corpus.documents[other].fullNorm, 0.001)
                    partial[other] = 0
                    // Too little in common to ever reach the threshold.
                    guard cosine > 0.09, sources[other] != sources[current] else { continue }
                    let gap = times[current] - times[other]
                    guard let required = requiredScore(gap: gap), Self.isRubricMatch(document, corpus.documents[other], gap: gap) else { continue }
                    let score = Self.similarity(document, corpus.documents[other], terms)
                    if score >= required { edges.append(Edge(a: Int32(other), b: Int32(current), score: score)) }
                }
                touched.removeAll(keepingCapacity: true)
            }
        }

        // Strongest pairs first; two groups of several articles join only if they agree on average.
        edges.sort { $0.score != $1.score ? $0.score > $1.score : ($0.a, $0.b) < ($1.a, $1.b) }
        var sets = UnionFind(count: sorted.count)
        var members: [Int: [Int]] = [:]
        for edge in edges {
            let rootA = sets.find(Int(edge.a)), rootB = sets.find(Int(edge.b))
            guard rootA != rootB else { continue }
            let left = members[rootA] ?? [rootA], right = members[rootB] ?? [rootB]
            if left.count + right.count > 2 {
                var total = 0.0, pairs = 0
                for x in left.suffix(6) {
                    for y in right.suffix(6) {
                        total += Self.similarity(corpus.documents[x], corpus.documents[y], corpus)
                        pairs += 1
                    }
                }
                guard total / Double(pairs) >= configuration.clusterThreshold * 0.7 else { continue }
            }
            sets.union(rootA, rootB)
            members[rootA] = nil
            members[rootB] = nil
            members[sets.find(rootA)] = left + right
        }
        var result = members.values.map { group in group.map { order[$0] } }
        for index in sorted.indices where members[sets.find(index)] == nil { result.append([order[index]]) }
        return result
    }

    // MARK: Duplicates

    /// Indices of `articles` (newest first) to keep: an outlet's near-identical headline is dropped.
    func distinct(_ articles: [Article]) -> [Int] {
        let corpus = Self.corpus(articles, titlesOnly: true)
        var kept: [Int] = []
        var keptBySource: [NewsSource: [Int]] = [:]
        let threshold = configuration.duplicateThreshold
        for index in articles.indices {
            let document = corpus.documents[index]
            let source = articles[index].source
            let isDuplicate = (keptBySource[source] ?? []).contains { other in
                let known = corpus.documents[other]
                let low = min(known.titleWeight, document.titleWeight), high = max(known.titleWeight, document.titleWeight)
                guard high > 0, low >= threshold * high else { return false }
                return Self.overlap(known, document, corpus) >= threshold
            }
            guard !isDuplicate else { continue }
            kept.append(index)
            keptBySource[source, default: []].append(index)
        }
        return kept
    }

    /// Weighted Jaccard of two headlines.
    private static func overlap(_ a: Document, _ b: Document, _ corpus: Corpus) -> Double {
        var shared = 0.0
        var i = a.terms.lowerBound, j = b.terms.lowerBound
        while i < a.terms.upperBound, j < b.terms.upperBound {
            let x = corpus.terms[i], y = corpus.terms[j]
            if x.id == y.id {
                shared += Double(min(x.title, y.title))
                i += 1
                j += 1
            } else if x.id < y.id { i += 1 } else { j += 1 }
        }
        let union = a.titleWeight + b.titleWeight - shared
        return union > 0 ? shared / union : 0
    }
}
