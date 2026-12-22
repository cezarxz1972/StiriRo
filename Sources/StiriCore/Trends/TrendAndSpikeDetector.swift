import Foundation

/// A story that many newsrooms published within minutes: „Breaking acum".
public struct BreakingSpike: Identifiable, Hashable, Sendable {
    public let story: RankedStory
    /// Distinct outlets inside the tightest window.
    public let outletCount: Int
    /// Those outlets, in publication order.
    public let sources: [NewsSource]
    /// First and last publication inside the window.
    public let windowStart: Date
    public let windowEnd: Date
    /// Newest article of the whole cluster.
    public let latestUpdate: Date

    public var id: String { story.id }
    /// Every article id of the cluster (a dismissal survives a change of lead).
    public var articleIDs: Set<String> { Set(story.allArticles.map(\.id)) }
}

/// One „Subiectele zilei" pill.
public struct TrendingTopic: Identifiable, Hashable, Sendable {
    /// Folded grouping key ("ministerul sanatatii").
    public let key: String
    /// Clean Romanian form as most outlets wrote it ("Ministerul Sănătății").
    public let display: String
    public let outletCount: Int
    public let articleCount: Int
    /// Articles that mention the topic, newest first.
    public let articleIDs: [String]
    public var isPhrase: Bool { key.contains(" ") }
    public var id: String { key }
}

/// Pure, deterministic analysis of articles that are already on disk: no network, no AI API,
/// no timers. It runs once after each feed refresh, on the ranking actor.
public enum TrendAndSpikeDetector {
    // MARK: Breaking spikes

    public static let spikeWindow: TimeInterval = 45 * 60
    public static let spikeMinimumOutlets = 4
    public static let spikeFreshness: TimeInterval = 3 * 3600
    public static let maximumSpikes = 2

    /// Clusters where ≥4 distinct outlets published within 45 minutes and that were updated in
    /// the last 3 hours, strongest first (outlets, then recency); at most two.
    public static func breakingSpikes(in stories: [RankedStory], now: Date = .now) -> [BreakingSpike] {
        var spikes: [BreakingSpike] = []
        for story in stories where !story.isNoise {
            // Only real publication times count: a dateless listing card says nothing about "when".
            let dated = story.allArticles
                .filter { $0.hasVerifiedDate && !$0.source.isExternal && $0.publishedAt <= now.addingTimeInterval(5 * 60) }
                .sorted { ($0.publishedAt, $0.id) < ($1.publishedAt, $1.id) }
            guard let latest = dated.last?.publishedAt, now.timeIntervalSince(latest) <= spikeFreshness else { continue }
            guard Set(dated.map(\.source)).count >= spikeMinimumOutlets else { continue }
            guard let window = tightestWindow(dated) else { continue }
            spikes.append(BreakingSpike(story: story, outletCount: window.sources.count, sources: window.sources,
                                        windowStart: window.start, windowEnd: window.end, latestUpdate: latest))
        }
        return Array(spikes.sorted { a, b in
            if a.outletCount != b.outletCount { return a.outletCount > b.outletCount }
            if a.windowEnd != b.windowEnd { return a.windowEnd > b.windowEnd }
            return a.id < b.id
        }.prefix(maximumSpikes))
    }

    /// The 45-minute window holding the most distinct outlets (latest such window on ties), when
    /// it reaches the threshold. `articles` is sorted by date.
    private static func tightestWindow(_ articles: [Article]) -> (sources: [NewsSource], start: Date, end: Date)? {
        var best: (sources: [NewsSource], start: Date, end: Date)?
        var lower = 0
        for upper in articles.indices {
            while articles[upper].publishedAt.timeIntervalSince(articles[lower].publishedAt) > spikeWindow { lower += 1 }
            var seen: [NewsSource] = []
            for article in articles[lower...upper] where !seen.contains(article.source) { seen.append(article.source) }
            guard seen.count >= spikeMinimumOutlets else { continue }
            if best == nil || seen.count >= best!.sources.count {
                best = (seen, articles[lower].publishedAt, articles[upper].publishedAt)
            }
        }
        return best
    }

    // MARK: Topics of the day

    public static let topicWindow: TimeInterval = 24 * 3600
    public static let maximumTopics = 6
    /// A topic must be written about by this many distinct outlets.
    public static let topicMinimumOutlets = 2

    /// The 5–6 dominant topics and named entities of the last 24 hours, weighted by how many
    /// distinct outlets wrote about them (one outlet repeating a word never wins on its own).
    public static func topics(in articles: [Article], now: Date = .now, limit: Int = maximumTopics) -> [TrendingTopic] {
        let cutoff = now.addingTimeInterval(-topicWindow)
        var seenIDs = Set<String>()
        let recent = articles.filter {
            !$0.isNoise && !$0.source.isExternal && $0.publishedAt >= cutoff && $0.publishedAt <= now.addingTimeInterval(5 * 60)
                && seenIDs.insert($0.id).inserted
        }

        struct Tally {
            var outlets = Set<NewsSource>()
            var articles: [String: Date] = [:]
            var perOutlet: [NewsSource: Int] = [:]
            var surfaces: [String: Int] = [:]
            /// Articles that write the word with a capital / in lower case.
            var capitalised = 0
            var lowercase = 0
        }
        var tallies: [String: Tally] = [:]

        for article in recent {
            var keysInArticle: [String: String] = [:]
            for sentence in sentences(article.title) + sentences(article.summary) {
                for candidate in candidates(in: sentence) where keysInArticle[candidate.key] == nil {
                    keysInArticle[candidate.key] = candidate.surface
                }
            }
            for (key, surface) in keysInArticle {
                var tally = tallies[key, default: Tally()]
                tally.outlets.insert(article.source)
                tally.articles[article.id] = article.publishedAt
                tally.perOutlet[article.source, default: 0] += 1
                tally.surfaces[surface, default: 0] += 1
                if isCapitalised(surface) { tally.capitalised += 1 } else { tally.lowercase += 1 }
                tallies[key] = tally
            }
        }

        struct Scored {
            let key: String
            let tally: Tally
            /// Articles counted at most 3 per outlet, so a single newsroom cannot inflate it.
            let weightedArticles: Int
        }
        let scored = tallies.compactMap { key, tally -> Scored? in
            guard tally.outlets.count >= topicMinimumOutlets else { return nil }
            // A name, or a known subject. Any other common word ("condițiile", "sezon") is written
            // by every newsroom every day, about unrelated things.
            guard key.contains(" ") || isSubject(key) || tally.lowercase * 5 <= tally.capitalised else { return nil }
            return Scored(key: key, tally: tally, weightedArticles: tally.perOutlet.values.reduce(0) { $0 + min($1, 3) })
        }.sorted { a, b in
            if a.tally.outlets.count != b.tally.outlets.count { return a.tally.outlets.count > b.tally.outlets.count }
            if a.weightedArticles != b.weightedArticles { return a.weightedArticles > b.weightedArticles }
            let aWords = a.key.split(separator: " ").count, bWords = b.key.split(separator: " ").count
            if aWords != bWords { return aWords > bWords }
            return a.key < b.key
        }

        var chosen: [Scored] = []
        var chosenStems = Set<String>()
        for candidate in scored {
            guard chosen.count < limit else { break }
            let words = Set(candidate.key.split(separator: " ").map(String.init))
            // A word that only appears as part of a chosen phrase ("Banca" in "Banca Națională") or
            // a phrase made of an already chosen word with weaker coverage is the same topic.
            let duplicate = chosen.contains { other in
                let otherWords = Set(other.key.split(separator: " ").map(String.init))
                return !words.isDisjoint(with: otherWords)
                    && (words.isSubset(of: otherWords) || otherWords.isSubset(of: words))
            }
            // "Ucraina" and "Ucrainei" are one topic too.
            if !duplicate, chosenStems.insert(RomanianStemmer.stem(candidate.key)).inserted { chosen.append(candidate) }
        }

        return chosen.map { item in
            let display = displayForm(of: item.tally.surfaces) ?? item.key
            let ids = item.tally.articles.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.map(\.key)
            return TrendingTopic(key: item.key, display: display, outletCount: item.tally.outlets.count,
                                 articleCount: ids.count, articleIDs: ids)
        }
    }

    /// Articles of `topic` among `articles` (pill click), newest first.
    public static func articles(of topic: TrendingTopic, in articles: [Article]) -> [Article] {
        let ids = Set(topic.articleIDs)
        return articles.filter { ids.contains($0.id) }.sorted { $0.publishedAt > $1.publishedAt }
    }

    /// The most common spelling, in the nominative when anyone wrote it that way ("Guvernul", not
    /// "Guvernului").
    private static func displayForm(of surfaces: [String: Int]) -> String? {
        let nominative = surfaces.filter { surface, _ in
            let folded = fold(surface)
            return !["lui", "lor", "ei"].contains { folded.hasSuffix($0) }
        }
        return (nominative.isEmpty ? surfaces : nominative)
            .max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }?.key
    }

    // MARK: Candidates

    struct Candidate: Hashable {
        /// Folded, grouped form.
        let key: String
        /// The words as written.
        let surface: String
    }

    /// Sentence-ish chunks: a phrase never spans a colon, dash or full stop.
    static func sentences(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ".:;!?|–—•\n\"„”“()[]")).filter { !$0.isEmpty }
    }

    /// Words of one chunk as written (letters, digits and inner hyphens kept: "într-o").
    static func words(_ chunk: String) -> [String] {
        chunk.split { character in
            !(character.isLetter || character.isNumber || character == "-" || character == "'" || character == "’")
        }
        .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "-'’")) }
        .filter { !$0.isEmpty }
    }

    /// Single meaningful words plus capitalised multi-word names ("Banca Națională", "Curtea
    /// Constituțională", "Consiliul European"), at most three words long.
    static func candidates(in chunk: String) -> [Candidate] {
        let words = words(chunk)
        var result: [Candidate] = []
        for word in words {
            let folded = fold(word)
            if isTopicWord(folded), !word.contains("-") || isHyphenatedName(word) {
                result.append(Candidate(key: groupKey(folded), surface: word))
            }
        }
        // Proper names: runs of capitalised, non-filler words. The first word of a headline is
        // capitalised anyway, so a run starting there needs a second capitalised word.
        var run: [String] = []
        func flush() {
            defer { run = [] }
            guard run.count >= 2 else { return }
            for length in 2...min(3, run.count) {
                for start in 0...(run.count - length) {
                    let slice = Array(run[start..<(start + length)])
                    let key = slice.map { groupKey(fold($0)) }.joined(separator: " ")
                    result.append(Candidate(key: key, surface: slice.joined(separator: " ")))
                }
            }
        }
        for word in words {
            let folded = fold(word)
            if isCapitalised(word), folded.count >= 2, !stopwords.contains(folded), !folded.allSatisfy(\.isNumber) {
                run.append(word)
            } else {
                flush()
            }
        }
        flush()
        return result
    }

    static func fold(_ word: String) -> String {
        RomanianText.normalize(word).replacingOccurrences(of: " ", with: "")
    }

    /// Light Romanian grouping: the definite article and common case endings are folded together
    /// ("Guvernul" / "Guvernului" → "guvern"), keeping at least five letters of the stem.
    static func groupKey(_ folded: String) -> String {
        for suffix in ["ului", "ilor", "elor", "ul", "ua", "ei", "le", "lui"] where folded.hasSuffix(suffix) {
            let stem = String(folded.dropLast(suffix.count))
            if stem.count >= 5 { return stem }
        }
        return folded
    }

    static func isTopicWord(_ folded: String) -> Bool {
        // "-ează" is always a verb ("protestează").
        folded.count >= 4 && !folded.hasSuffix("eaza") && !stopwords.contains(folded) && !folded.allSatisfy(\.isNumber)
            && !genericStems.contains(RomanianStemmer.stem(folded)) && folded.unicodeScalars.contains { CharacterSet.letters.contains($0) }
    }

    /// "Cluj-Napoca", but not "într-un" or "Dându-i".
    static func isHyphenatedName(_ word: String) -> Bool {
        word.split(separator: "-").allSatisfy { isCapitalised(String($0)) }
    }

    static func isSubject(_ folded: String) -> Bool { subjectStems.contains(RomanianStemmer.stem(folded)) }

    /// Common nouns that do name a subject of the day. Compared by stem, so every form counts.
    static let subjectStems = Set([
        "buget", "taxe", "impozite", "inflatie", "salarii", "pensii", "preturi", "facturi", "dobanzi", "curs", "bursa", "somaj", "deficit",
        "energie", "gaze", "curent", "petrol", "benzina", "motorina", "carburanti", "locuinte", "chirii", "turism", "agricultura",
        "alegeri", "referendum", "motiune", "coalitie", "reforma", "coruptie", "spionaj", "sanctiuni", "tarife", "migratie",
        "razboi", "armistitiu", "drone", "rachete", "explozie", "atentat", "terorism", "ostatici",
        "inundatii", "cutremur", "incendiu", "viscol", "ninsoare", "zapada", "canicula", "furtuna", "seceta", "avalansa", "uragan", "tornada", "alunecari",
        "accident", "crima", "droguri", "evaziune", "frauda", "perchezitii", "proteste", "protest", "greva",
        "gripa", "vaccin", "vaccinare", "epidemie", "pandemie", "rujeola", "spitale", "medicamente", "cancer",
        "scoli", "bacalaureat", "evaluare", "universitati", "profesori", "autostrada", "metrou", "trenuri", "aeroport",
        "sarbatori", "colinde", "fotbal", "tenis", "olimpiada",
    ].map { RomanianStemmer.stem($0) })

    /// Institutions' and offices' generic words, often written with a capital: a topic only inside
    /// a full name ("Banca Națională"), never alone.
    static let genericStems = Set([
        "minister", "ministru", "ministri", "presedinte", "premier", "primar", "primaria", "prefect", "prefectura", "consiliu", "consilier",
        "national", "nationala", "general", "generala", "european", "europeana", "american", "americana", "rus", "rusi", "ruse", "program", "proiect",
        "casa", "directie", "director", "directorat", "uniune", "comisie", "comitet", "autoritate", "autoritati", "agentie", "inspectorat", "institut",
        "delegatie", "reprezentanti", "domn", "inalt", "calendar", "piata", "capitala", "municipiu", "judet", "judetean", "local",
        "politie", "politia", "politisti", "sindicat", "sindicalisti", "partid", "lider", "sef", "deputat", "senator", "purtator",
        "banca", "tribunal", "judecatorie", "curtea", "palat", "centru", "centrul", "serviciu", "departament", "companie", "societate",
        "drumuri", "transporturi", "statele", "statul", "republica", "sfant", "biserica", "fostul", "fosta", "mesaj", "raport", "acord", "decizie",
        "reuters", "hotnews", "digi", "observator", "agerpres", "mediafax", "facebook", "tiktok", "youtube", "whatsapp",
    ].map { RomanianStemmer.stem($0) })

    static func isCapitalised(_ word: String) -> Bool {
        guard let first = word.first else { return false }
        return first.isUppercase
    }

    /// Romanian function words, verbs of saying and news filler (diacritic-folded): never a topic.
    public static let stopwords: Set<String> = RomanianText.stopwords.union([
        "romania", "romaniei", "romanii", "romanilor", "roman", "romana", "romane", "romanesc", "romaneasca",
        "astazi", "azi", "maine", "ieri", "acum", "atunci", "inca", "deja", "mereu", "niciodata", "iar",
        "video", "foto", "galerie", "live", "update", "exclusiv", "breaking", "ultima", "urgent", "oficial", "surse",
        "stiri", "stire", "stirea", "stirile", "news", "articol", "presa", "jurnalist", "redactia",
        "anunta", "anuntat", "anuntul", "spune", "spus", "zice", "zis", "afirma", "afirmat", "declara", "declarat",
        "declaratie", "declaratia", "precizat", "precizeaza", "transmis", "transmite", "explicat", "explica",
        "dezvaluie", "dezvaluit", "arata", "aratat", "cere", "cerut", "vrea", "vor", "poate", "trebuie", "devine",
        "dupa", "pentru", "care", "intr", "intro", "intr-o", "intr-un", "dintr-o", "dintr-un", "printr-o", "printr-un",
        "intre", "despre", "catre", "langa", "contra", "impotriva", "privind", "potrivit", "conform", "inclusiv",
        "fara", "decat", "doar", "chiar", "foarte", "mult", "multi", "multe", "putin", "putine", "toti", "toate",
        "acesta", "aceasta", "acestia", "acestea", "acelasi", "aceeasi", "fiecare", "nimeni", "nimic", "ceva", "cineva",
        "unul", "una", "unei", "unui", "unor", "doua", "trei", "patru", "cinci", "sase", "sapte", "opt", "noua", "zece",
        "suta", "sute", "mie", "mii", "milion", "milioane", "miliard", "miliarde", "procent", "procente", "lei", "euro",
        "prima", "primul", "primii", "primele", "ultimul", "ultimii", "ultimele", "noul", "noua", "nou", "noi", "vechi",
        "mare", "mari", "marea", "marele", "mic", "mica", "bun", "buna", "important", "importanta", "grav", "grava",
        "anul", "anului", "ani", "luna", "lunii", "luni", "saptamana", "saptamanii", "ziua", "zilei", "zile", "ora",
        "orei", "ore", "minute", "secunde", "noaptea", "seara", "dimineata", "weekend", "weekendul", "perioada",
        "ianuarie", "februarie", "martie", "aprilie", "mai", "iunie", "iulie", "august", "septembrie", "octombrie",
        "noiembrie", "decembrie", "luni", "marti", "miercuri", "joi", "vineri", "sambata", "duminica",
        "oameni", "oamenii", "persoane", "persoana", "copii", "copiii", "lume", "lumea", "tara", "tarii", "tarile",
        "cazul", "cazuri", "urma", "cauza", "motiv", "motivul", "situatie", "situatia", "lucru", "lucruri", "momentul",
        "parte", "partea", "fel", "felul", "loc", "locul", "timp", "timpul", "viata", "lista", "detalii", "imagini",
        "afla", "aflat", "iata", "cum", "ce", "cine", "unde", "cand", "cat", "cate", "cati", "sunt", "este", "era",
        "fost", "fi", "fiind", "avea", "are", "au", "avut", "face", "facut", "fac", "da", "dat", "luat", "ajuns",
        "venit", "plecat", "ramas", "intrat", "iesit", "pus", "inceput", "incepe", "continua", "urmeaza",
        "the", "and", "for", "with", "from", "this", "that",
    ].map(fold))
}
