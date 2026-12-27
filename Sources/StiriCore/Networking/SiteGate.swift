import Foundation

/// Keeps NewsRo polite towards each site, for every request in the process.
///
/// - **Browser check:** when a site answers with a check meant for a person (Cloudflare's
///   `cf-mitigated: challenge`), NewsRo does not try to get past it. All requests to that site stop
///   for a cooldown that doubles with every further refusal, then a single one is let through to see
///   whether the site answers normally again. The person can open the site and pass the check there.
/// - **Allowance:** stirileprotv.ro asks for its check after a few dozen pages in a few minutes,
///   however slowly they follow each other. Every page counts, but only unhurried readings
///   (archives, thumbnails and bylines read ahead) wait when it runs low; what the person opens never does.
/// - **Crawl delay:** pages of sites whose robots.txt asks for a pause are requested that far apart.
/// - **No rush:** whoever asks for them, a site's pages never leave all at once.
///
/// Uses no timer: the clock is only read when a request is about to start.
public actor SiteGate {
    public static let shared = SiteGate()

    /// `Crawl-delay` in robots.txt (agerpres.ro: 1 s, checked Dec 2026).
    static let crawlDelays: [String: TimeInterval] = ["agerpres.ro": 1]

    /// digi24.ro drops every packet from a reader that asks for some 30 pages within two seconds, for
    /// more than ten minutes, and then "nu a răspuns" to anything (measured Dec 2026; 160 pages at
    /// four a second were all answered). Bylines read ahead, results and an edition together went
    /// faster than that. After this many pages at once, a site is asked for four a second.
    static let rushBurst = 8, rushInterval: TimeInterval = 0.25

    /// Most pages asked of a site within a window (measured Dec 2026: 53 pages, 6 s apart, were too
    /// many, and once about 25 within a minute and a half; five minutes later it answered again).
    static let allowances: [String: (pages: Int, window: TimeInterval)] = ["stirileprotv.ro": (32, 300)]

    /// Whether the site asks crawlers to go slowly, so optional background reads skip it.
    public nonisolated static func asksForCrawlDelay(_ url: URL) -> Bool { crawlDelays[site(of: url)] != nil }

    private struct Block {
        var refusals: Int
        var until: Date
        var lastForced: Date?
        /// Start of the current trial: the feed and Latest ask together, so both belong to it.
        var trialStart: Date?
    }

    private let baseCooldown: TimeInterval
    private let maxCooldown: TimeInterval
    /// How long one trial request may take before another is allowed, and the pause between ⌘R trials.
    private let trialWindow: TimeInterval = 60
    private let trialBurst: TimeInterval = 3
    private var blocks: [String: Block] = [:]
    private var nextSlot: [String: Date] = [:]
    /// Per site: when its burst is whole again.
    private var calmAt: [String: Date] = [:]
    private var asked: [String: [Date]] = [:]

    public init(baseCooldown: TimeInterval = 30 * 60, maxCooldown: TimeInterval = 6 * 3600) {
        self.baseCooldown = baseCooldown
        self.maxCooldown = maxCooldown
    }

    /// "foto.agerpres.ro" → "agerpres.ro": a site's subdomains share one block.
    public nonisolated static func site(of url: URL) -> String {
        (url.host()?.lowercased() ?? "").split(separator: ".").suffix(2).joined(separator: ".")
    }

    /// Whether the answer is a check for a person instead of the page.
    public static func isBrowserCheck(_ response: HTTPURLResponse) -> Bool {
        response.value(forHTTPHeaderField: "cf-mitigated")?.lowercased() == "challenge"
    }

    /// Whether a page request may start now. While a site is blocked only a trial may start: one after
    /// the cooldown, or one per minute when the person asks for a refresh.
    func admits(_ url: URL, forced: Bool = false, now: Date = .now) -> Bool {
        let site = Self.site(of: url)
        guard var block = blocks[site] else { return true }
        if let start = block.trialStart, (0..<trialBurst).contains(now.timeIntervalSince(start)) { return true }
        if block.until <= now {
            block.until = now.addingTimeInterval(trialWindow)
        } else if forced, block.lastForced.map({ now.timeIntervalSince($0) >= trialWindow }) ?? true {
            block.lastForced = now
        } else {
            return false
        }
        block.trialStart = now
        blocks[site] = block
        return true
    }

    /// Pictures wait for the site's pages to work again; they are never the trial.
    public func isBlocked(_ url: URL) -> Bool { blocks[Self.site(of: url)] != nil }

    /// Why this site is not asked now, and until when, in words for the person; nil when it may be.
    public func refusal(for url: URL, now: Date = .now) -> String? {
        guard let block = blocks[Self.site(of: url)] else { return nil }
        let check = HTTPClient.HTTPError.browserCheckReason
        return block.until > now ? "\(check); NewsRo revine după \(ArchiveProgress.time(block.until))" : check
    }

    /// - Parameter isRateLimit: the check came as "429 Too Many Requests", which passes sooner.
    func recordBrowserCheck(_ url: URL, isRateLimit: Bool = false, now: Date = .now) {
        let site = Self.site(of: url)
        let previous = blocks[site]
        // Requests that were already on their way count as one refusal with the first.
        if let previous, previous.until.timeIntervalSince(now) > trialWindow { return }
        let refusals = (previous?.refusals ?? 0) + 1
        let cooldown = min(maxCooldown, (isRateLimit ? baseCooldown / 3 : baseCooldown) * pow(2, Double(min(refusals - 1, 10))))
        blocks[site] = Block(refusals: refusals, until: now.addingTimeInterval(cooldown), lastForced: previous?.lastForced,
                             trialStart: previous?.trialStart)
    }

    /// The Mac joined another network. Sites judge the connection, so what one network was refused
    /// says nothing about the next: every site may be asked again at once.
    public func networkChanged() { blocks = [:] }

    func recordAnswer(_ url: URL) { blocks[Self.site(of: url)] = nil }

    // MARK: Allowance

    func recordRequest(_ url: URL, now: Date = .now) {
        let site = Self.site(of: url)
        guard let allowance = Self.allowances[site] else { return }
        asked[site] = (asked[site] ?? []).filter { now.timeIntervalSince($0) < allowance.window } + [now]
    }

    /// How long an unhurried reading should wait before its next page of this site.
    /// - Parameter spare: pages left to more pressing readings.
    public func pause(for url: URL, spare: Int = 0, now: Date = .now) -> TimeInterval {
        let site = Self.site(of: url)
        guard let allowance = Self.allowances[site], let asked = asked[site] else { return 0 }
        let recent = asked.filter { now.timeIntervalSince($0) < allowance.window }
        let pages = max(1, allowance.pages - spare)
        guard recent.count >= pages else { return 0 }
        return max(0.1, recent[recent.count - pages].addingTimeInterval(allowance.window).timeIntervalSince(now))
    }

    /// Sites that want no more pages for now from a reader that leaves `spare` of them to others, and
    /// until when (`.distantFuture` while a site asks for its browser check).
    public func resting(spare: Int, now: Date = .now) -> [String: Date] {
        var rests: [String: Date] = [:]
        for site in Self.allowances.keys {
            guard let url = URL(string: "https://\(site)/"), case let rest = pause(for: url, spare: spare, now: now), rest > 0 else { continue }
            rests[site] = now.addingTimeInterval(rest)
        }
        for site in blocks.keys { rests[site] = .distantFuture }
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
