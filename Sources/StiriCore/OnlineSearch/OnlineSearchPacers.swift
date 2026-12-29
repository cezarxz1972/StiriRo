import Foundation

/// The pace of every question to Google News' search feed: one at a time, with a short pause of
/// uneven length between them.
///
/// Measured 29 December 2026: at about one question a second Google refuses one in eight ("429"),
/// and mostly answers the next one. A refusal or a slow answer lengthens the pauses at once; good
/// answers bring them back little by little.
actor GoogleNewsPacer {
    /// Seconds between the end of an answer and the next question, when all goes well and after a refusal.
    static let calm = 0.45...0.75, strained = 1.2...2.0
    /// An answer slower than this is a sign of strain too (they usually take half a second).
    static let slowAnswer: Duration = .seconds(3)

    /// 0: all is well; 1: just refused.
    private(set) var strain = 0.0
    private let turns = SerialTurns()
    private let scale: Double
    private var lastEnd: ContinuousClock.Instant?

    /// - Parameter scale: 0 leaves out the pauses (tests).
    init(scale: Double = 1) { self.scale = scale }

    /// Runs one question when its turn comes.
    func run<Value: Sendable>(_ ask: @Sendable () async throws -> Value) async throws -> Value {
        try await turns.enter()
        defer { turns.leave() }
        try Task.checkCancellation()
        if let lastEnd {
            let wait = .seconds(Double.random(in: Self.pause(strain: strain)) * scale) - lastEnd.duration(to: .now)
            if wait > .zero { try await Task.sleep(for: wait) }
        }
        let start = ContinuousClock.now
        defer { lastEnd = .now }
        do {
            let answer = try await ask()
            strain = Self.strain(after: start.duration(to: .now), from: strain)
            return answer
        } catch {
            // Someone who changed their mind says nothing about Google.
            if !NewsSearchService.isCancellation(error) { strain = 1 }
            throw error
        }
    }

    static func pause(strain: Double) -> ClosedRange<Double> {
        let low = calm.lowerBound + (strained.lowerBound - calm.lowerBound) * strain
        let high = calm.upperBound + (strained.upperBound - calm.upperBound) * strain
        return low...high
    }

    static func strain(after answer: Duration, from strain: Double) -> Double {
        guard answer < slowAnswer else { return min(1, strain + 0.5) }
        return strain < 0.1 ? 0 : strain * 0.6
    }
}

/// The pace GDELT asks for: "one request every 5 seconds", never two at once.
actor GDELTPacer {
    static let spacing: Duration = .milliseconds(5200)

    private let turns = SerialTurns()
    private let spacing: Duration
    private var lastEnd: ContinuousClock.Instant?

    init(spacing: Duration = GDELTPacer.spacing) { self.spacing = spacing }

    /// Runs one question when its turn comes, counted from the end of the one before it: GDELT may
    /// take several seconds to answer.
    func run<Value: Sendable>(_ ask: @Sendable () async throws -> Value) async throws -> Value {
        try await turns.enter()
        defer { turns.leave() }
        try Task.checkCancellation()
        if let lastEnd {
            let wait = spacing - lastEnd.duration(to: .now)
            if wait > .zero { try await Task.sleep(for: wait) }
        }
        // A question given up on was asked all the same.
        defer { lastEnd = .now }
        return try await ask()
    }
}
