import Foundation

/// Spaces out the pages a long reading asks of one site.
///
/// Going through years of an archive takes hundreds of pages. Asked for all at once, sites answer
/// with a check meant for a person (seen on stirileprotv.ro in Dec 2026 after some 60 pages in half
/// a minute), and NewsRo then has to leave the whole site alone for a while (`SiteGate`). So after a
/// first handful, which a search needs at once, pages follow one per second (one every two on
/// stirileprotv.ro, which asked for its check again after two deep searches in a row). Articles the person
/// opens do not go through here and never wait.
public actor PacedFetcher: HTTPFetching {
    /// Sites that want more time between pages.
    static let slowerSites: [String: TimeInterval] = ["stirileprotv.ro": 2]

    private let client: any HTTPFetching
    private let burst: Double
    private let interval: TimeInterval
    /// Per site: when its allowance is full again.
    private var fullAt: [String: Date] = [:]

    public init(client: any HTTPFetching = HTTPClient(timeout: 10), burst: Int = 12, interval: TimeInterval = 1) {
        self.client = client
        self.burst = Double(max(1, burst))
        self.interval = interval
    }

    /// Takes the next free moment for a page of this site; returns how long to wait for it.
    func reserve(_ url: URL, now: Date = .now) -> TimeInterval {
        let site = SiteGate.site(of: url), interval = max(interval, Self.slowerSites[site] ?? 0)
        let full = max(now, fullAt[site] ?? now).addingTimeInterval(interval)
        fullAt[site] = full
        return max(0, full.timeIntervalSince(now) - burst * interval)
    }

    private func waitForTurn(_ url: URL) async throws {
        let pause = reserve(url)
        if pause > 0 { try await Task.sleep(for: .seconds(pause)) }
        try Task.checkCancellation()
    }

    public func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
        try await waitForTurn(url)
        return try await client.get(url, validators: validators, policy: policy)
    }

    public func prefix(_ url: URL, maxBytes: Int) async throws -> Data {
        try await waitForTurn(url)
        return try await client.prefix(url, maxBytes: maxBytes)
    }
}
