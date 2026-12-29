import Foundation

/// Spaces out the pages a long reading asks of one site.
///
/// Going through years of an archive takes hundreds of pages. Asked for all at once, sites answer
/// with a check meant for a person, and NewsRo then has to leave them alone for a while
/// (`SiteGate`). So after a first handful, which a search needs at once, pages follow one per second,
/// and an answer of "busy, later" (429, 503) is asked for once more after a while.
///
/// stirileprotv.ro has a pace of its own, shared by the whole app (`ProTVRequestPacer`), and its
/// refusals are never answered with another request: the kind of page it refused rests for a moment,
/// and whoever wanted one is told until when (`HTTPError.paused`). Articles the person opens do not
/// go through here and never wait.
public actor PacedFetcher: HTTPFetching {
    private let client: any HTTPFetching
    private let burst: Double
    private let interval: TimeInterval
    private let gate: SiteGate
    private let urgency: ProTVRequestPacer.Urgency
    private let retryAfter: TimeInterval
    /// Per site: when its allowance is full again.
    private var fullAt: [String: Date] = [:]

    /// - Parameter urgency: how pressing this reader's pages of stirileprotv.ro are, at most; the task
    ///   around it says how pressing they are now (`ProTVRequestPacer.urgency`).
    public init(client: any HTTPFetching = HTTPClient(timeout: 10), burst: Int = 10, interval: TimeInterval = 1, gate: SiteGate = .shared,
                urgency: ProTVRequestPacer.Urgency = .first, retryAfter: TimeInterval = 5) {
        self.client = client
        self.burst = Double(max(1, burst))
        self.interval = interval
        self.gate = gate
        self.urgency = urgency
        self.retryAfter = retryAfter
    }

    /// The site rations its pages: none is read there for a detail that opening the story gives anyway.
    public nonisolated static func isSlow(_ url: URL) -> Bool { SiteGate.site(of: url) == SiteGate.protvSite }

    // MARK: Turns

    /// Takes the next free moment for a page of this site; returns how long to wait for it.
    func reserve(_ url: URL, now: Date = .now) -> TimeInterval {
        let site = SiteGate.site(of: url)
        let full = max(now, fullAt[site] ?? now).addingTimeInterval(interval)
        fullAt[site] = full
        return max(0, full.timeIntervalSince(now) - burst * interval)
    }

    private func release(_ url: URL) {
        let site = SiteGate.site(of: url)
        fullAt[site] = fullAt[site]?.addingTimeInterval(-interval)
    }

    private func waitForTurn(_ url: URL) async throws {
        let pause = reserve(url)
        do {
            if pause > 0 { try await Task.sleep(for: .seconds(pause)) }
            try Task.checkCancellation()
        } catch {
            // A page nobody waits for any more takes no one's turn.
            release(url)
            throw error
        }
    }

    /// Runs one request when its site may be asked for a page. The wait for that is not part of the
    /// time the request takes.
    /// - Parameters:
    ///   - urgency: this reader's own when nil; never more pressing than the task around it says.
    ///   - patience: longest wait for a page of stirileprotv.ro; past it `ProTVRequestPacer.Impatient` is thrown.
    ///   - isPaid: a page of stirileprotv.ro paid for with `ProTVRequestPacer.claim`.
    ///   - isForced: the person asked for a refresh (⌘R), which may go through during a pause.
    public nonisolated func inTurn<T: Sendable>(_ url: URL, as urgency: ProTVRequestPacer.Urgency? = nil, patience: TimeInterval = .infinity,
                                                isPaid: Bool = false, isForced: Bool = false, _ request: @Sendable () async throws -> T) async throws -> T {
        guard Self.isSlow(url) else {
            try await waitForTurn(url)
            do {
                return try await request()
            } catch HTTPClient.HTTPError.status(let code) where [429, 502, 503, 504].contains(code) {
                // "Busy" is not "no": such an answer is worth one more try, once.
                try await Task.sleep(for: .seconds(retryAfter))
                try await waitForTurn(url)
                return try await request()
            }
        }
        let urgency = max(urgency ?? self.urgency, ProTVRequestPacer.urgency), pacer = gate.pacer(for: url, as: urgency)
        if !isForced, let until = await gate.pausedUntil(url) {
            if isPaid { await pacer.refund() }
            throw HTTPClient.HTTPError.paused(until: until)
        }
        guard ProTVEndpointClass.isCounted(url) else { return try await ask(url, isForced: isForced, paidTo: nil, request) }
        return try await pacer.run(url, as: urgency, patience: patience, isPaid: isPaid) { try await ask(url, isForced: isForced, paidTo: pacer, request) }
    }

    /// One request to stirileprotv.ro, never repeated: a refusal starts the pause of its kind of page.
    private nonisolated func ask<T: Sendable>(_ url: URL, isForced: Bool, paidTo pacer: ProTVRequestPacer?, _ request: @Sendable () async throws -> T) async throws -> T {
        // The pause may have begun while the page waited for its turn.
        guard await gate.admits(url, forced: isForced) else {
            await pacer?.refund()
            throw HTTPClient.HTTPError.paused(until: await gate.pausedUntil(url) ?? .now.addingTimeInterval(5))
        }
        let sentAt = Date.now
        do {
            let answer = try await request()
            await gate.recordAnswer(url, sentAt: sentAt)
            return answer
        } catch HTTPClient.HTTPError.status(let code) where code == 429 || code == 503 {
            throw HTTPClient.HTTPError.paused(until: await gate.recordRefusal(url, sentAt: sentAt))
        } catch {
            if HTTPClient.isGone(error) { await gate.recordAnswer(url, sentAt: sentAt) }
            throw error
        }
    }

    // MARK: HTTPFetching

    public func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
        let client = client
        return try await inTurn(url, isForced: policy == .forceRefresh) { try await client.get(url, validators: validators, policy: policy) }
    }

    public func get(_ url: URL, within limit: Duration) async throws -> HTTPClient.Response {
        let client = client
        return try await inTurn(url) { try await client.get(url, within: limit) }
    }

    public func prefix(_ url: URL, maxBytes: Int) async throws -> Data {
        let client = client
        return try await inTurn(url) { try await client.prefix(url, maxBytes: maxBytes) }
    }

    public func expectedWait(for url: URL) async -> TimeInterval {
        guard Self.isSlow(url) else { return 0 }
        if let until = await gate.pausedUntil(url) { return max(0.1, until.timeIntervalSinceNow) }
        let urgency = max(urgency, ProTVRequestPacer.urgency)
        return ProTVEndpointClass.isCounted(url) ? await gate.pacer(for: url, as: urgency).wait(as: urgency) : 0
    }

    public func refusal(for url: URL) async -> String? { await gate.refusal(for: url) }
}
