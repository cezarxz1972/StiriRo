import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Keeps NewsRo polite towards each site, for every request in the process.
///
/// - **Browser check:** when a site answers with a check meant for a person (Cloudflare's
///   `cf-mitigated: challenge`), NewsRo does not try to get past it. All requests to that site stop
///   for a cooldown that doubles with every further refusal, then a single one is let through to see
///   whether the site answers normally again. The person can open the site and pass the check there.
/// - **stirileprotv.ro** also refuses pages asked for too quickly, for a few minutes. Its kinds of
///   pages pause apart (`ProTVEndpointClass`): a search it holds back stops neither the news, nor the
///   month files, nor a story the person opens. The pause is short, at most 90 seconds, and has a
///   fixed end: nothing asked for or answered meanwhile moves it. Only a page sent after it, and
///   refused again, starts the next one. What keeps the site from refusing at all is the pace of its
///   pages (`protv`).
/// - **Crawl delay:** pages of sites whose robots.txt asks for a pause are requested that far apart.
/// - **No rush:** whoever asks for them, a site's pages never leave all at once.
///
/// Uses no timer: the clock is only read when a request is about to start.
public actor SiteGate {
    public static let shared = SiteGate()

    /// The pace of stirileprotv.ro's lists, month files and everything read ahead there.
    public nonisolated let protv: ProTVRequestPacer
    /// The pace of its stories, for what the person sees or opens (`pacer(for:as:)`).
    public nonisolated let stories: ProTVRequestPacer

    /// `Crawl-delay` in robots.txt (agerpres.ro: 1 s, checked Dec 2026).
    static let crawlDelays: [String: TimeInterval] = ["agerpres.ro": 1]

    /// digi24.ro drops every packet from a reader that asks for some 30 pages within two seconds, for
    /// more than ten minutes, and then "nu a răspuns" to anything (measured Dec 2026; 160 pages at
    /// four a second were all answered). Bylines read ahead, results and an edition together went
    /// faster than that. After this many pages at once, a site is asked for four a second.
    static let rushBurst = 8, rushInterval: TimeInterval = 0.25

    /// Pauses of one kind of ProTV pages after each refusal in a row. The last one is the longest.
    static let shortPauses: [TimeInterval] = [15, 30, 60, 90]
    /// A pause the site itself names (`Retry-After`) is kept, up to an hour.
    static let longestNamedPause: TimeInterval = 3600

    /// Whether the site asks crawlers to go slowly, so optional background reads skip it.
    public nonisolated static func asksForCrawlDelay(_ url: URL) -> Bool { crawlDelays[site(of: url)] != nil }

    private struct Block {
        var refusals: Int
        /// When the refusal came. An answer to a page sent before says nothing about the pause.
        var since: Date
        var until: Date
        var lastForced: Date?
        /// Start of the current trial: the feed and Latest ask together, so both belong to it.
        var trialStart: Date?
    }

    private let baseCooldown: TimeInterval
    private let maxCooldown: TimeInterval
    /// Requests this close together are one trial.
    private let trialBurst: TimeInterval = 3
    /// Per lane (`lane(of:)`).
    private var blocks: [String: Block] = [:]
    private var nextSlot: [String: Date] = [:]
    /// Per site: when its burst is whole again.
    private var calmAt: [String: Date] = [:]

    public init(baseCooldown: TimeInterval = 30 * 60, maxCooldown: TimeInterval = 6 * 3600, protv: ProTVRequestPacer = ProTVRequestPacer(),
                stories: ProTVRequestPacer = ProTVRequestPacer(pace: .stories)) {
        self.baseCooldown = baseCooldown
        self.maxCooldown = maxCooldown
        self.protv = protv
        self.stories = stories
    }

    /// "foto.agerpres.ro" → "agerpres.ro": a site's subdomains share one block.
    public nonisolated static func site(of url: URL) -> String {
        (url.host()?.lowercased() ?? "").split(separator: ".").suffix(2).joined(separator: ".")
    }

    // MARK: Lanes

    static let protvSite = "stirileprotv.ro"

    /// What pauses together: a whole site or, on stirileprotv.ro, one kind of its pages. Its RSS and
    /// its pictures, which the site answers apart, are lanes of their own.
    nonisolated static func lane(of url: URL) -> String {
        let site = site(of: url)
        guard site == protvSite else { return site }
        if ProTVEndpointClass.isFeedHost(url) { return "\(site)/rss" }
        return "\(site)/\(ProTVEndpointClass.classify(url)?.rawValue ?? "pictures")"
    }

    private nonisolated static func lane(of endpoint: ProTVEndpointClass) -> String { "\(protvSite)/\(endpoint.rawValue)" }

    private nonisolated static func isProTV(_ lane: String) -> Bool { lane.hasPrefix(protvSite) }

    /// How long one trial may take before another is allowed.
    private nonisolated static func trialWindow(_ lane: String) -> TimeInterval { isProTV(lane) ? 20 : 60 }

    /// How often the person may ask again during a pause.
    private nonisolated static func forcedEvery(_ lane: String) -> TimeInterval { isProTV(lane) ? 10 : 60 }

    // MARK: Refusals

    /// Whether the answer is a check for a person instead of the page.
    public static func isBrowserCheck(_ response: HTTPURLResponse) -> Bool {
        response.value(forHTTPHeaderField: "cf-mitigated")?.lowercased() == "challenge"
    }

    /// Whether a page request may start now. While a lane is blocked only a trial may start: one after
    /// the pause, or one now and then when the person asks for a refresh.
    /// - Parameter isHurried: a story the person has just opened. On stirileprotv.ro it always goes.
    func admits(_ url: URL, forced: Bool = false, isHurried: Bool = false, now: Date = .now) -> Bool {
        let lane = Self.lane(of: url)
        guard var block = blocks[lane] else { return true }
        if isHurried, Self.isProTV(lane) { return true }
        if let start = block.trialStart {
            let age = now.timeIntervalSince(start)
            if (0..<trialBurst).contains(age) { return true }
            if block.until <= now, (0..<Self.trialWindow(lane)).contains(age) { return false }
        }
        if block.until > now {
            guard forced, block.lastForced.map({ now.timeIntervalSince($0) >= Self.forcedEvery(lane) }) ?? true else { return false }
            block.lastForced = now
        }
        block.trialStart = now
        blocks[lane] = block
        return true
    }

    /// Pictures wait for the site's pages to work again; they are never the trial.
    public func isBlocked(_ url: URL) -> Bool { blocks[Self.lane(of: url)] != nil }

    /// Why this page is not asked for now, and until when, in words for the person; nil when it may be.
    public func refusal(for url: URL, now: Date = .now) -> String? {
        let lane = Self.lane(of: url)
        guard let block = blocks[lane] else { return nil }
        if Self.isProTV(lane) { return block.until > now ? ArchiveProgress.pausedPages(until: block.until, now: now) : nil }
        let check = HTTPClient.HTTPError.browserCheckReason
        return block.until > now ? "\(check); NewsRo revine după \(ArchiveProgress.time(block.until))" : check
    }

    /// - Parameter isRateLimit: the check came as "429 Too Many Requests", which passes sooner.
    func recordBrowserCheck(_ url: URL, isRateLimit: Bool = false, now: Date = .now) async {
        await recordRefusal(url, isRateLimit: isRateLimit, now: now)
    }

    /// The site refused a page: starts a pause, unless one is already running. Whatever is refused
    /// during a pause (pages already on their way, a story opened meanwhile) leaves its end where it is.
    /// - Parameters:
    ///   - retryAfter: seconds the site itself asked for.
    ///   - sentAt: when the page was asked for.
    /// - Returns: when the lane may be asked again.
    @discardableResult
    func recordRefusal(_ url: URL, isRateLimit: Bool = false, retryAfter: TimeInterval? = nil, sentAt: Date? = nil, now: Date = .now) async -> Date {
        let lane = Self.lane(of: url), previous = blocks[lane]
        if let previous, previous.until > now || sentAt.map({ $0 < previous.since }) == true { return max(previous.until, now) }
        let refusals = (previous?.refusals ?? 0) + 1
        let pause: TimeInterval = if Self.isProTV(lane) {
            retryAfter.map { min(max($0, 1), Self.longestNamedPause) } ?? Self.shortPauses[min(refusals, Self.shortPauses.count) - 1]
        } else {
            min(maxCooldown, (isRateLimit ? baseCooldown / 3 : baseCooldown) * pow(2, Double(min(refusals - 1, 10))))
        }
        let until = now.addingTimeInterval(pause)
        blocks[lane] = Block(refusals: refusals, since: now, until: until, lastForced: previous?.lastForced)
        if ProTVEndpointClass.isCounted(url) {
            await protv.refused(now: now)
            await stories.refused(now: now)
        }
        return until
    }

    /// - Parameter sentAt: when the page was asked for; a page sent before the refusal does not end the pause.
    func recordAnswer(_ url: URL, sentAt: Date? = nil) {
        let lane = Self.lane(of: url)
        if let sentAt, let block = blocks[lane], sentAt < block.since { return }
        blocks[lane] = nil
    }

    /// The Mac joined another network. Sites judge the connection, so what one network was refused
    /// says nothing about the next: every site may be asked again at once.
    public func networkChanged() async {
        blocks = [:]
        await protv.reset()
        await stories.reset()
    }

    // MARK: stirileprotv.ro

    /// The purse a page of stirileprotv.ro is paid from.
    ///
    /// The site counts its lists and its stories apart: 105 stories read in about a minute, three at a
    /// time, were all answered, and so were twelve lists asked for right after them (measured live, 29
    /// Dec 2026), while the 27th list in a minute is refused. So the cards on screen and the story the
    /// person opens have pages of their own, and neither takes a search's pages nor waits behind them.
    /// What is read ahead or in depth stays with the lists: nobody looks at it yet, and it could go on
    /// for hours. A refusal of any page slows down both.
    nonisolated func pacer(for url: URL, as urgency: ProTVRequestPacer.Urgency) -> ProTVRequestPacer {
        Self.isOnScreen(urgency) && ProTVEndpointClass.classify(url) == .articleReader ? stories : protv
    }

    private nonisolated static func isOnScreen(_ urgency: ProTVRequestPacer.Urgency) -> Bool { urgency == .now || urgency == .visible }

    /// Until when a kind of ProTV pages is left alone; nil when it may be asked for.
    public func pausedUntil(_ endpoint: ProTVEndpointClass, now: Date = .now) -> Date? {
        blocks[Self.lane(of: endpoint)].flatMap { $0.until > now ? $0.until : nil }
    }

    /// The same for one address of any site.
    func pausedUntil(_ url: URL, now: Date = .now) -> Date? {
        blocks[Self.lane(of: url)].flatMap { $0.until > now ? $0.until : nil }
    }

    /// "Reîncearcă acum": forgets the pause of one kind of ProTV pages, so that the next one is asked
    /// for at once and a new refusal starts from the shortest pause.
    public func resetCooldown(_ endpoint: ProTVEndpointClass) async {
        blocks[Self.lane(of: endpoint)] = nil
        await protv.grant()
        await stories.grant()
    }

    /// "Reîncearcă" on Știrile ProTV: every kind of page its archive is read from.
    public func resetArchiveCooldowns() async {
        blocks[Self.lane(of: .sitemaps)] = nil
        blocks[Self.lane(of: .articleReader)] = nil
        await resetCooldown(.htmlSearchAndArchive)
    }

    /// Sites that want no page for now from a reader this pressing, and until when (`.distantFuture`
    /// while a site asks for its browser check). While stirileprotv.ro holds back any kind of page,
    /// nothing is read ahead there: its count has to run down.
    public func resting(as urgency: ProTVRequestPacer.Urgency, now: Date = .now) async -> [String: Date] {
        var rests: [String: Date] = [:]
        for (lane, block) in blocks {
            if !Self.isProTV(lane) {
                rests[lane] = .distantFuture
            } else if block.until > now {
                rests[Self.protvSite] = max(rests[Self.protvSite] ?? now, block.until)
            }
        }
        let wait = await (Self.isOnScreen(urgency) ? stories : protv).rest(as: urgency, now: now)
        if wait > 0 { rests[Self.protvSite] = max(rests[Self.protvSite] ?? now, now.addingTimeInterval(wait)) }
        return rests
    }

    // MARK: Crawl delay and rush

    /// Reserves the next free moment for a page of this site; returns how long to wait for it.
    /// - Parameter isHurried: the story the person opens counts, but goes ahead of what is read for later.
    func reserveSlot(_ url: URL, isHurried: Bool = false, now: Date = .now) -> TimeInterval {
        let site = Self.site(of: url)
        if let delay = Self.crawlDelays[site] {
            let start = max(now, nextSlot[site] ?? now)
            nextSlot[site] = start.addingTimeInterval(delay)
            return start.timeIntervalSince(now)
        }
        let calm = max(now, calmAt[site] ?? now).addingTimeInterval(Self.rushInterval)
        calmAt[site] = calm
        return isHurried ? 0 : max(0, calm.timeIntervalSince(now) - Double(Self.rushBurst) * Self.rushInterval)
    }

    /// A page nobody waits for any more takes no one's turn. Where robots.txt asks for a pause its
    /// moment stays empty: the ones behind it keep theirs, and two must never fall together.
    func releaseSlot(_ url: URL) {
        let site = Self.site(of: url)
        guard Self.crawlDelays[site] == nil else { return }
        calmAt[site] = calmAt[site]?.addingTimeInterval(-Self.rushInterval)
    }
}
