import Foundation
import Testing
@testable import StiriCore

@Suite("Breaking acum and Subiectele zilei (local, deterministic)")
struct TrendAndSpikeTests {
    static let now = Date(timeIntervalSince1970: 1_797_400_000)
    static let outlets: [NewsSource] = [.digi24, .hotnews, .protv, .observator, .agerpres, .kanald]

    static func article(_ title: String, _ source: NewsSource, minutesAgo: Double, summary: String = "",
                        id: String? = nil, noise: Bool = false, precision: DatePrecision? = .second) -> Article {
        let url = URL(string: "https://\(source.rawValue).example/\(id ?? "\(abs(title.hashValue))-\(Int(minutesAgo))")")!
        return Article(id: url.absoluteString, source: source, title: title, summary: summary, url: url, imageURL: nil,
                       publishedAt: now.addingTimeInterval(-minutesAgo * 60), category: .actualitate, rawCategory: nil,
                       isNoise: noise, datePrecision: precision)
    }

    static func story(_ articles: [Article]) -> RankedStory {
        RankedStory(lead: articles[0], related: Array(articles.dropFirst()), breakdown: ScoreBreakdown(), homepageRank: nil)
    }

    /// One article per outlet at the given minutes-ago offsets.
    static func cluster(_ title: String, minutes: [Double]) -> RankedStory {
        story(zip(outlets, minutes).map { article(title, $0, minutesAgo: $1) })
    }

    // MARK: Breaking spikes

    @Test("4 outlets within 45 minutes and fresh: Breaking Spike")
    func fourOutletsTrigger() throws {
        let spike = try #require(TrendAndSpikeDetector.breakingSpikes(in: [Self.cluster("Cutremur", minutes: [50, 30, 20, 10])], now: Self.now).first)
        #expect(spike.outletCount == 4)
        #expect(spike.sources == [.digi24, .hotnews, .protv, .observator])
        #expect(spike.windowStart == Self.now.addingTimeInterval(-50 * 60))
        #expect(spike.windowEnd == Self.now.addingTimeInterval(-10 * 60))
        #expect(spike.articleIDs.count == 4)
    }

    @Test("3 outlets, a spread over 6 hours, a stale cluster or noise: no spike")
    func nonSpikes() {
        let detect = { (story: RankedStory) in TrendAndSpikeDetector.breakingSpikes(in: [story], now: Self.now) }
        #expect(detect(Self.cluster("Trei surse", minutes: [30, 20, 10])).isEmpty)
        #expect(detect(Self.cluster("Șase ore", minutes: [360, 270, 180, 90, 5])).isEmpty)
        // 46 minutes between the first and the fourth outlet.
        #expect(detect(Self.cluster("La limită", minutes: [56, 40, 30, 10])).isEmpty)
        // Tight window but the latest update is more than 3 hours old.
        #expect(detect(Self.cluster("Veche", minutes: [250, 240, 230, 220])).isEmpty)
        // Same outlet four times is one outlet.
        let one = Self.story((0..<5).map { Self.article("Repetat", .digi24, minutesAgo: Double($0) * 5, id: "r\($0)") })
        #expect(detect(one).isEmpty)
        // Advertorial clusters and dateless listing cards never count.
        let noisy = Self.story(zip(Self.outlets, [30.0, 20, 10, 5]).map { Self.article("Promo", $0, minutesAgo: $1, noise: true) })
        #expect(detect(noisy).isEmpty)
        let undated = Self.story(zip(Self.outlets, [30.0, 20, 10, 5]).enumerated().map { index, pair in
            Self.article("Fără dată", pair.0, minutesAgo: pair.1, precision: index == 0 ? .unknown : .second)
        })
        #expect(detect(undated).isEmpty)
    }

    @Test("Exactly 45 minutes is inside the window; the tightest window is found even after a slow start")
    func windowEdges() throws {
        #expect(TrendAndSpikeDetector.breakingSpikes(in: [Self.cluster("Exact", minutes: [55, 40, 25, 10])], now: Self.now).count == 1)
        // The first report came 5 hours earlier; four more outlets then piled in within 20 minutes.
        let story = Self.cluster("Târziu", minutes: [300, 40, 30, 25, 20])
        let spike = try #require(TrendAndSpikeDetector.breakingSpikes(in: [story], now: Self.now).first)
        #expect(spike.outletCount == 4)
        #expect(spike.sources == [.hotnews, .protv, .observator, .agerpres])
    }

    @Test("Ranked by outlet count, then recency; at most two")
    func ranking() {
        let five = Self.cluster("Cinci", minutes: [60, 50, 40, 30, 20])
        let fourRecent = Self.cluster("Patru recent", minutes: [20, 15, 10, 5])
        let fourOlder = Self.cluster("Patru vechi", minutes: [100, 90, 80, 70])
        let spikes = TrendAndSpikeDetector.breakingSpikes(in: [fourOlder, fourRecent, five], now: Self.now)
        #expect(spikes.map(\.id) == [five.id, fourRecent.id])
        #expect(spikes.map(\.outletCount) == [5, 4])
    }

    // MARK: Topics

    @Test("Romanian stopwords and filler never become topics")
    func stopwords() {
        let filler = ["România", "astăzi", "VIDEO", "FOTO", "Exclusiv", "știri", "anunță", "spune", "după", "pentru", "care", "într-o"]
        let articles = Self.outlets.enumerated().map { index, source in
            Self.article(filler.joined(separator: " ") + " | " + filler.reversed().joined(separator: ", "), source,
                         minutesAgo: Double(index) * 10)
        }
        #expect(TrendAndSpikeDetector.topics(in: articles, now: Self.now).isEmpty)
        for word in filler {
            #expect(TrendAndSpikeDetector.stopwords.contains(TrendAndSpikeDetector.fold(word)), "\(word)")
        }
    }

    @Test("Multi-word names across ≥2 outlets keep their canonical Romanian form")
    func phrases() throws {
        let articles = [
            Self.article("Ministerul Sănătății lansează o campanie de vaccinare", .digi24, minutesAgo: 30),
            Self.article("Anunț de la Ministerul Sănătății despre gripă", .hotnews, minutesAgo: 60),
            Self.article("Ministerului Sanatatii i se cer explicatii", .protv, minutesAgo: 90),
            Self.article("Banca Națională păstrează dobânda cheie", .observator, minutesAgo: 20),
            Self.article("Ce a decis Banca Națională a României", .agerpres, minutesAgo: 40),
            Self.article("Consiliul European se reunește joi", .kanald, minutesAgo: 50),
        ]
        let topics = TrendAndSpikeDetector.topics(in: articles, now: Self.now)
        let health = try #require(topics.first)
        #expect(health.key == "minister sanatatii")
        #expect(health.display == "Ministerul Sănătății")
        #expect(health.outletCount == 3)
        #expect(health.isPhrase)
        let bank = try #require(topics.first { $0.key == "banca nationala" })
        #expect(bank.display == "Banca Națională")
        #expect(bank.outletCount == 2)
        // Their parts are the same topic, not separate pills.
        #expect(!topics.contains { ["minister", "sanatatii", "banca", "nationala"].contains($0.key) })
        // "Consiliul European" appears at one outlet only: not trending.
        #expect(!topics.contains { $0.key.contains("european") })
        // Newest first, and every article id points back into the input.
        #expect(health.articleIDs == [articles[0].id, articles[1].id, articles[2].id])
        #expect(TrendAndSpikeDetector.articles(of: health, in: articles).map(\.id) == health.articleIDs)
    }

    @Test("Weighted by distinct outlets: one outlet repeating a word cannot hijack the bar")
    func outletWeighting() {
        var articles = (0..<12).map { Self.article("Horoscop horoscop horoscop zodii \($0)", .kanald, minutesAgo: Double($0) * 10, id: "h\($0)") }
        articles += [
            Self.article("Inundații în Moldova, cod roșu", .digi24, minutesAgo: 30),
            Self.article("Inundațiile afectează zeci de sate", .hotnews, minutesAgo: 35),
            Self.article("Pompierii intervin după inundații", .protv, minutesAgo: 40),
        ]
        let topics = TrendAndSpikeDetector.topics(in: articles, now: Self.now)
        #expect(!topics.contains { $0.key.hasPrefix("horoscop") || $0.key == "zodii" })
        #expect(topics.first?.key == "inundatii")
        // „Inundații" and „Inundațiile" are one topic (definite article folded).
        #expect(topics.first?.outletCount == 3)
    }

    @Test("Everyday words every outlet uses are not topics; names and real subjects are")
    func everydayWords() {
        // Written the way the six outlets did on Dec 22, 2026.
        let articles = [
            Self.article("Într-un oraș din Ucraina, condițiile de sezon s-au schimbat", .digi24, minutesAgo: 10),
            Self.article("Un bărbat a murit într-un accident, în condiții de iarnă", .hotnews, minutesAgo: 20),
            Self.article("Consiliul General a votat, într-un final, bugetul Ucrainei", .protv, minutesAgo: 30),
            Self.article("Condițiile din plin sezon, în general, sunt bune la Cluj-Napoca", .observator, minutesAgo: 40),
            Self.article("Directorul general spune că sezonul e greu, iar bugetul e mic", .agerpres, minutesAgo: 50),
            Self.article("Ajutor pentru Ucraina într-un nou sezon la Cluj-Napoca", .kanald, minutesAgo: 60),
        ]
        let topics = TrendAndSpikeDetector.topics(in: articles, now: Self.now)
        #expect(Set(topics.map(\.display)) == ["Ucraina", "bugetul", "Cluj-Napoca"])
    }

    @Test("Last 24 hours only, noise excluded, at most six, deterministic")
    func windowAndDeterminism() {
        var articles: [Article] = []
        let subjects = ["Iohannis", "Bolojan", "Ciolacu", "Nicușor", "Simion", "Grindeanu", "Lasconi", "Orban"]
        for (index, subject) in subjects.enumerated() {
            for source in Self.outlets.prefix(2 + index % 3) {
                articles.append(Self.article("\(subject) a vorbit despre buget", source, minutesAgo: Double(index) * 7, id: "\(subject)-\(source.rawValue)"))
            }
        }
        articles.append(contentsOf: Self.outlets.map { Self.article("Ieri: Tsunami", $0, minutesAgo: 25 * 60) })
        articles.append(contentsOf: Self.outlets.map { Self.article("Advertorial Cazinou", $0, minutesAgo: 10, noise: true) })
        let first = TrendAndSpikeDetector.topics(in: articles, now: Self.now)
        let second = TrendAndSpikeDetector.topics(in: articles.reversed(), now: Self.now)
        #expect(first == second)
        #expect(first.count == 6)
        #expect(!first.contains { $0.key.contains("tsunami") || $0.key.contains("cazinou") })
        // "buget" is written by every outlet that wrote anything: it leads.
        #expect(first.first?.key == "buget")
    }
}
