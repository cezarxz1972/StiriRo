import Foundation

/// Spaces out the pages a long reading asks of one site.
///
/// Going through years of an archive takes hundreds of pages. Asked for all at once, sites answer
/// with a check meant for a person (seen on stirileprotv.ro in Dec 2026 after some 60 pages in half
/// a minute), and NewsRo then has to leave the whole site alone for a while (`SiteGate`). So after a
/// first handful, which a search needs at once, pages follow one per second (one every five on
/// stirileprotv.ro), and none goes over what the site allows in a few minutes (`SiteGate.allowances`,
/// counted over the whole app). An answer of "busy, later" (429, 503) is asked for once more after a
/// while. Articles the person opens do not go through here and never wait.
public actor PacedFetcher: HTTPFetching {
    /// Sites that want more time between pages.
    static let slowerSites: [String: TimeInterval] = ["stirileprotv.ro": 5]

    private let client: any HTTPFetching
    private let burst: Double
    private let interval: TimeInterval
    private let gate: SiteGate
    private let spare: Int
    private let retryAfter: TimeInterval
    /// Per site: when its allowance is full again.
    private var fullAt: [String: Date] = [:]

    /// Told when a page has to wait more than a moment for its turn, and until when, so that the
    /// page that waits can say why nothing moves.
    @TaskLocal public static var onWait: (@Sendable (URL, Date) async -> Void)?
    /// Waits shorter than this are part of the usual pace.
    static let noticeableWait: TimeInterval = 5

    /// Pages left for the archive the person waits for by readings that only complete a page.
    public static let courtesy = 20
    /// The same for what a card on screen lacks (byline, picture).
    public static let visibleCourtesy = 16
    /// Pages of a site's allowance a long reading leaves free, so that the person's next search
    /// there starts at once.
    public static let keptForSearches = 14
    /// Set around a long reading: how many pages it leaves free.
    @TaskLocal static var leftFree = 0

    /// - Parameter spare: pages of a site's allowance this reader leaves to others.
    public init(client: any HTTPFetching = HTTPClient(timeout: 10), burst: Int = 10, interval: TimeInterval = 1, gate: SiteGate = .shared,
                spare: Int = 0, retryAfter: TimeInterval = 5) {
        self.client = client
        self.burst = Double(max(1, burst))
        self.interval = interval
        self.gate = gate
        self.spare = spare
        self.retryAfter = retryAfter
    }

    /// Takes the next free moment for a page of this site; returns how long to wait for it.
    func reserve(_ url: URL, now: Date = .now) -> TimeInterval {
        let site = SiteGate.site(of: url), interval = max(interval, Self.slowerSites[site] ?? 0)
        let full = max(now, fullAt[site] ?? now).addingTimeInterval(interval)
        fullAt[site] = full
        return max(0, full.timeIntervalSince(now) - burst * interval)
    }

    private func release(_ url: URL) {
        let site = SiteGate.site(of: url)
        fullAt[site] = fullAt[site]?.addingTimeInterval(-max(interval, Self.slowerSites[site] ?? 0))
    }

    /// Returns when the next page of this site may be asked for; throws when the task is cancelled.
    /// - Parameters:
    ///   - spare: pages of the site's allowance to leave to others (at least this reader's own).
    ///   - patience: longest wait for the allowance; past it `Impatient` is thrown.
    public func waitForTurn(_ url: URL, spare: Int = 0, patience: TimeInterval = .infinity) async throws {
        let spare = max(spare, self.spare, Self.leftFree)
        guard await gate.pause(for: url, spare: spare) <= patience else { throw Impatient() }
        let pause = reserve(url)
        do {
            if pause > 0 { try await Task.sleep(for: .seconds(pause)) }
            while case let rest = await gate.pause(for: url, spare: spare), rest > 0 {
                if rest > Self.noticeableWait { await Self.onWait?(url, .now.addingTimeInterval(rest)) }
                try await Task.sleep(for: .seconds(rest))
            }
            try Task.checkCancellation()
        } catch {
            // A page nobody waits for any more takes no one's turn.
            release(url)
            throw error
        }
    }

    public struct Impatient: Error {}

    public nonisolated static func isSlow(_ url: URL) -> Bool { slowerSites[SiteGate.site(of: url)] != nil }

    /// "Busy" is not "no": such an answer is worth one more try, once.
    private func patiently<T: Sendable>(_ url: URL, _ request: @Sendable () async throws -> T) async throws -> T {
        try await waitForTurn(url)
        do {
            return try await request()
        } catch HTTPClient.HTTPError.status(let code) where [429, 502, 503, 504].contains(code) {
            try await Task.sleep(for: .seconds(retryAfter))
            try await waitForTurn(url)
            return try await request()
        }
    }

    public func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
        let client = client
        return try await patiently(url) { try await client.get(url, validators: validators, policy: policy) }
    }

    public func get(_ url: URL, within limit: Duration) async throws -> HTTPClient.Response {
        let client = client
        return try await patiently(url) { try await client.get(url, within: limit) }
    }

    public func expectedWait(for url: URL) async -> TimeInterval { await gate.pause(for: url, spare: max(spare, Self.leftFree)) }

    public func refusal(for url: URL) async -> String? { await gate.refusal(for: url) }

    public func prefix(_ url: URL, maxBytes: Int) async throws -> Data {
        let client = client
        return try await patiently(url) { try await client.prefix(url, maxBytes: maxBytes) }
    }
}
